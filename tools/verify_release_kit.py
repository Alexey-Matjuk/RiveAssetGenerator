#!/usr/bin/env python3
"""Read-only verification of RiveAssetGenerator direct-host release kit, Python 3.10+."""
import argparse
import contextlib
import hashlib
import io
import json
from pathlib import Path, PurePosixPath
import re
import stat
import subprocess
import sys
import tempfile
from zipfile import BadZipFile, ZipFile

import swiftpm_distribution as distribution
import central_bundle as central

MAX_KIT = 1024 * 1024 * 1024
MAX_FILES = 4096
SHA = re.compile(r"[0-9a-f]{64}")
GIT_SHA = re.compile(r"[0-9a-f]{40}")


def expect(ok, message):
    if not ok:
        raise ValueError(message)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def file_digest(path, algorithm="sha256"):
    result = hashlib.new(algorithm)
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            result.update(chunk)
    return result.hexdigest()


def safe_name(name, directory=False):
    trimmed = name[:-1] if directory else name
    expect(trimmed and not trimmed.startswith("/") and "\\" not in name and
           ":" not in name and all(p not in ("", ".", "..") for p in trimmed.split("/")),
           f"Unsafe ZIP entry: {name!r}")
    return trimmed


def zip_entries(archive, limit=MAX_KIT):
    result = {}
    folded = set()
    total = 0
    for item in archive.infolist():
        name = safe_name(item.filename, item.is_dir())
        expect(item.orig_filename == item.filename, "NUL in ZIP name")
        expect(name.casefold() not in folded, f"Duplicate/case-colliding ZIP entry: {name}")
        folded.add(name.casefold())
        kind = stat.S_IFMT(item.external_attr >> 16)
        expect(kind in (0, stat.S_IFDIR if item.is_dir() else stat.S_IFREG),
               f"Non-regular ZIP entry: {name}")
        expect(not item.flag_bits & 1, f"Encrypted ZIP entry: {name}")
        expect(not item.is_dir() or item.file_size == 0, f"Nonempty ZIP directory: {name}")
        total += item.file_size
        expect(total <= limit and len(result) < MAX_FILES, "ZIP exceeds verification bounds")
        result[name] = item
    files = {name for name, item in result.items() if not item.is_dir()}
    for name in result:
        expect(not any(str(parent) in files for parent in PurePosixPath(name).parents),
               f"File/directory collision: {name}")
    return result


def tree(directory):
    expect(directory.is_dir() and not directory.is_symlink(), f"Not a regular directory: {directory}")
    files, dirs = set(), set()
    for path in directory.rglob("*"):
        relative = path.relative_to(directory).as_posix()
        mode = path.lstat().st_mode
        expect(stat.S_ISREG(mode) or stat.S_ISDIR(mode), f"Symlink/special file: {relative}")
        (dirs if stat.S_ISDIR(mode) else files).add(relative)
    expect(len(files) + len(dirs) <= MAX_FILES, "Too many kit entries")
    expect(sum((directory / file).stat().st_size for file in files) <= MAX_KIT, "Kit too large")
    expected_dirs = {str(parent) for file in files for parent in PurePosixPath(file).parents} - {"."}
    expect(dirs == expected_dirs, f"Unexpected empty directories: {dirs - expected_dirs}")
    return files


@contextlib.contextmanager
def materialize(kit, checksum):
    expect(not kit.is_symlink(), "Kit must not be a symlink")
    if kit.is_dir():
        expect(checksum is None, "Outer ZIP checksum requires a ZIP input")
        yield kit
        return
    expect(kit.is_file() and 0 < kit.stat().st_size <= MAX_KIT, "Invalid kit ZIP")
    actual = file_digest(kit)
    if checksum:
        expected = checksum.removeprefix("sha256:")
        expect(SHA.fullmatch(expected) and actual == expected, "Outer artifact checksum mismatch")
    print("Outer artifact SHA-256:", actual, "(matched)" if checksum else "(not independently supplied)")
    with tempfile.TemporaryDirectory(prefix="rive-kit-verify-") as temp, ZipFile(kit) as archive:
        root = Path(temp)
        entries = zip_entries(archive)
        for name, item in entries.items():
            path = root / name
            if item.is_dir():
                path.mkdir(parents=True, exist_ok=True)
            else:
                path.parent.mkdir(parents=True, exist_ok=True)
                with archive.open(item) as src, path.open("xb") as dst:
                    remaining = item.file_size
                    while remaining:
                        data = src.read(min(remaining, 1024 * 1024))
                        expect(data, f"Truncated ZIP entry: {name}")
                        dst.write(data)
                        remaining -= len(data)
                    expect(not src.read(1), f"ZIP size mismatch: {name}")
        yield root


def verify(root, checkout, source_sha, version):
    def git(*args):
        return subprocess.check_output(["git", "-C", str(checkout), *args])

    expect(GIT_SHA.fullmatch(source_sha), "Supply an exact 40-character source commit SHA")
    expect(re.fullmatch(r"(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)", version), "Stable SemVer required")
    expect(git("rev-parse", f"{source_sha}^{{commit}}").decode().strip() == source_sha, "Invalid source commit")
    git("merge-base", "--is-ancestor", source_sha, "HEAD")
    source_tree = git("rev-parse", f"{source_sha}^{{tree}}").decode().strip()
    gitlink = git("ls-tree", source_sha, "Sources/RiveRuntimeC/Runtime").decode().strip().split()
    expect(len(gitlink) == 4 and gitlink[:2] == ["160000", "commit"] and
           GIT_SHA.fullmatch(gitlink[2]), "Missing/invalid Runtime gitlink")
    identity = {"sourceCommit": source_sha, "sourceTree": source_tree, "runtimeCommit": gitlink[2]}

    def source_bytes(name):
        return git("show", f"{source_sha}:{name}")

    # Use only modules from the trusted publishing workflow checkout. The
    # staged kit may be from an earlier reviewed main commit, but the release
    # packager and Maven verifier must be byte-identical; never execute code
    # from the artifact or dynamically load the selected historical source.
    for module in (distribution, central):
        relative = f"tools/{module.__name__}.py"
        path = Path(module.__file__).resolve()
        expect(path == (checkout / relative).resolve() and path.read_bytes() == source_bytes(relative),
               f"Release verification code differs from staged source: {relative}")

    all_files = tree(root)
    package, assets, repository = (root / name for name in ("package", "assets", "maven"))
    record_bytes = (package / "RELEASE.json").read_bytes()
    expect((assets / "RELEASE.json").read_bytes() == record_bytes, "Release record copies differ")
    record = json.loads(record_bytes)
    expect(record_bytes == distribution.json_bytes(record), "Noncanonical release record")
    expect(set(record) == {*identity, "version", "hosts", "pluginSHA256", "packageManifestSHA256", "librarySourceSHA256"},
           "Unexpected release record fields")
    expect(all(record[k] == v for k, v in identity.items()) and record["version"] == version,
           "Release source/tree/runtime/version mismatch")
    expect(set(record["hosts"]) == set(distribution.HOSTS), "All supported hosts required")
    expected_package = {"Package.swift", "README.md", "RELEASE.json", distribution.PLUGIN, *distribution.NOTICES, *distribution.LIBRARY_SOURCES}
    expect(tree(package) == expected_package, "Unexpected thin package files")
    notices = {name: source_bytes(name) for name in distribution.NOTICES}
    for name, content in notices.items():
        expect(0 < len(content) <= distribution.NOTICES[name] and (package / name).read_bytes() == content,
               f"Thin package notice mismatch: {name}")
    plugin = source_bytes(distribution.PLUGIN)
    expect((package / distribution.PLUGIN).read_bytes() == plugin and digest(plugin) == record["pluginSHA256"],
           "Plugin mismatch")
    expect(set(record["librarySourceSHA256"]) == set(distribution.LIBRARY_SOURCES), "Unexpected app library source inventory")
    for name in distribution.LIBRARY_SOURCES:
        content = source_bytes(name)
        expect(0 < len(content) <= 256 * 1024 and (package / name).read_bytes() == content and
               digest(content) == record["librarySourceSHA256"][name], f"App library source mismatch: {name}")
    records = {host: record["hosts"][host] for host in distribution.HOSTS}
    manifest = distribution.package_manifest(version, records)
    expect((package / "Package.swift").read_bytes() == manifest and digest(manifest) == record["packageManifestSHA256"],
           "Host-conditional manifest differs from reviewed packager output")
    expect(b"artifactbundleindex" not in manifest, "Unexpected artifact index")
    readme = (package / "README.md").read_text()
    repo_url = distribution.PUBLIC_REPOSITORY
    expect(readme == "# RiveAssetGenerator\n\n"
           f"SwiftPM binary distribution `{version}`. [Source]({repo_url}/tree/{source_sha}).\n\n"
           "Attach `RiveCatalogPlugin` to the consuming target and link `RiveAssetCore` "
           "(metadata only) or `RiveAssetRuntime` (Apple playback and data binding). The host tool is downloaded "
           "from the release and is not linked into the app.\n\n"
           f"[Quick start]({repo_url}/blob/{source_sha}/README.md#setup) · "
           f"[Development & releases]({repo_url}/blob/{source_sha}/docs/development.md)\n\n"
           "[MIT](LICENSE) · [Rive/Skia notices](LICENSE.Rive) · [Linux static SDK notices](LICENSE.StaticSDK)\n",
           "Thin README differs from reviewed packager output")

    def checked_sidecar(path, checksum):
        expect(SHA.fullmatch(checksum) and file_digest(path) == checksum, f"SHA-256 mismatch: {path.name}")
        expect(path.with_name(path.name + ".sha256").read_text() == f"{checksum}  {path.name}\n",
               f"Checksum sidecar mismatch: {path.name}")

    expected_assets = {"RELEASE.json", "RELEASE.json.sha256"}
    checked_sidecar(assets / "RELEASE.json", digest(record_bytes))
    for host, triples in distribution.HOSTS.items():
        entry = records[host]
        name = f"rive-catalog-swiftpm-{version}-{host}.zip"
        expect(set(entry) == {*identity, "host", "archiveSHA256", "executableSHA256",
                              "swiftPMArchive", "swiftPMArchiveSHA256", "supportedTriples"} and
               all(entry[k] == v for k, v in identity.items()) and entry["host"] == host and
               entry["swiftPMArchive"] == name and entry["supportedTriples"] == triples,
               f"Invalid host record: {host}")
        expect(all(SHA.fullmatch(entry[k]) for k in ("archiveSHA256", "executableSHA256", "swiftPMArchiveSHA256")),
               f"Invalid host digests: {host}")
        expected_assets.update((name, name + ".sha256"))
        archive = assets / name
        checked_sidecar(archive, entry["swiftPMArchiveSHA256"])
        prefix = distribution.ROOT
        binary_name = f"{host}/bin/rive-catalog"
        notice_names = distribution.notice_names(host)
        with ZipFile(archive) as zipped:
            entries = zip_entries(zipped, distribution.MAX_BINARY + 1024 * 1024)
            expected = {prefix + n for n in ("info.json", "BUILD-INFO.json", binary_name, *notice_names)}
            expect(set(entries) == expected, f"Unexpected SwiftPM archive entries: {host}")
            def read(name, limit, mode=0o100644):
                return distribution.read_entry(zipped, entries[prefix + name], limit, mode)
            info = {"schemaVersion": "1.0", "artifacts": {"rive-catalog": {
                "type": "executable", "version": version,
                "variants": [{"path": binary_name, "supportedTriples": triples}]}}}
            expect(read("info.json", 64 * 1024) == distribution.json_bytes(info), f"Invalid artifact manifest: {host}")
            build_info = {**identity, "host": host, "archiveSHA256": entry["archiveSHA256"],
                          "executableSHA256": entry["executableSHA256"], "version": version}
            expect(read("BUILD-INFO.json", 64 * 1024) == distribution.json_bytes(build_info),
                   f"Invalid artifact provenance: {host}")
            executable = read(binary_name, distribution.MAX_BINARY, 0o100755)
            distribution.verify_binary(host, executable)
            expect(digest(executable) == entry["executableSHA256"], f"Executable mismatch: {host}")
            for notice in notice_names:
                expect(read(notice, distribution.NOTICES[notice]) == notices[notice],
                       f"SwiftPM notice mismatch: {host}/{notice}")

        maven_zip = repository / central.GROUP.replace(".", "/") / central.CLI / version / f"{central.CLI}-{version}-{host}.zip"
        expect(file_digest(maven_zip) == entry["archiveSHA256"], f"Maven host ZIP mismatch: {host}")
        with ZipFile(maven_zip) as zipped:
            entries = zip_entries(zipped, distribution.MAX_BINARY + 1024 * 1024)
            expect(set(entries) == {"rive-catalog", *notice_names}, f"Unexpected Maven host ZIP entries: {host}")
            expect(distribution.read_entry(zipped, entries["rive-catalog"], distribution.MAX_BINARY, 0o100755) == executable,
                   f"SwiftPM/Maven binary mismatch: {host}")
            for notice in notice_names:
                expect(distribution.read_entry(zipped, entries[notice], distribution.NOTICES[notice], 0o100644) == notices[notice],
                       f"Maven license mismatch: {host}/{notice}")
        print("Verified host:", host, entry["swiftPMArchiveSHA256"], f"({len(executable)} executable bytes)")
    expect(tree(assets) == expected_assets and len(expected_assets) == 2 + 2 * len(distribution.HOSTS), "Unexpected release asset files")

    maven_files = central.publication(repository, record, complete=True)
    expect(len(maven_files) == central.expected_artifact_count(version), "Incorrect number of Maven publication artifacts")
    expect((root / "MAVEN-SHA256SUMS").read_bytes() == central.artifact_manifest(repository, maven_files),
           "Maven artifact SHA-256 manifest mismatch")
    # Gradle may emit repository-level metadata and standard checksum sidecars.
    # These are not release publication payloads. Accept no arbitrary extras.
    artifact_paths = {file.relative_to(repository).as_posix() for file in maven_files}
    metadata_paths = {(file.parent.parent / "maven-metadata.xml").relative_to(repository).as_posix()
                      for file in maven_files}
    maven_tree = tree(repository)
    potential = artifact_paths | metadata_paths
    for rel in maven_tree:
        if rel in potential:
            continue
        stem, _, algorithm = rel.rpartition(".")
        expect(stem in potential and stem in maven_tree and algorithm in ("md5", "sha1", "sha256", "sha512"),
               f"Unexpected Maven file: {rel}")
        expect((repository / rel).read_text().strip() == file_digest(repository / stem, algorithm),
               f"Incorrect Maven checksum: {rel}")
    for jar in (file for file in maven_files if file.suffix == ".jar"):
        with ZipFile(jar) as zipped:
            entries = zip_entries(zipped)
            for notice in ("LICENSE", "LICENSE.Rive"):
                name = f"META-INF/{notice}"
                expect(name in entries and entries[name].file_size <= distribution.NOTICES[notice] and
                       zipped.read(entries[name]) == notices[notice], f"JAR notice mismatch: {jar.name}/{notice}")
    if central.compiled_libraries(version):
        aar = next(file for file in maven_files if file.suffix == ".aar")
        with ZipFile(aar) as archive:
            entries = zip_entries(archive)
            expect("classes.jar" in entries, "Android runtime AAR is missing its compiled classes")
            for notice in ("LICENSE", "LICENSE.Rive"):
                name = f"META-INF/{notice}"
                expect(name in entries and entries[name].file_size <= distribution.NOTICES[notice] and
                       archive.read(entries[name]) == notices[notice], f"Android runtime notice mismatch: {notice}")
            with ZipFile(io.BytesIO(archive.read(entries["classes.jar"]))) as classes:
                expect("io/github/alexeymatjuk/riveassets/runtime/RiveAssetViewKt.class" in classes.namelist(),
                       "Android runtime AAR must contain the shared compiled view implementation")
    expected_all = {"MAVEN-SHA256SUMS"} | {"package/" + p for p in expected_package} | {
        "assets/" + p for p in expected_assets} | {"maven/" + p for p in maven_tree}
    expect(all_files == expected_all, f"Unexpected kit files: {all_files - expected_all}")
    print(f"PASS: source {source_sha} / tree {source_tree} / runtime {gitlink[2]}")
    print(f"{len(expected_assets)} release assets, {len(expected_package)} thin package files, {len(maven_files)} Maven artifacts; all host digests, app library digests and notices match.")
    print("Static structure/integrity check only; not a native runtime, signature or release authenticity test.")
    return record


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--kit", type=Path, required=True, help="Downloaded artifact ZIP or extracted release-kit root")
    parser.add_argument("--outer-sha256", help="Trusted GitHub artifact digest, optionally prefixed sha256:")
    parser.add_argument("--checkout", type=Path, required=True, help="Trusted publishing checkout containing the reviewed source ancestor")
    parser.add_argument("--source", required=True, help="Exact reviewed release source commit")
    parser.add_argument("--version", required=True)
    args = parser.parse_args()
    with materialize(args.kit, args.outer_sha256) as root:
        verify(root, args.checkout.resolve(), args.source, args.version)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, KeyError, TypeError, BadZipFile, subprocess.CalledProcessError) as error:
        sys.exit(f"FAIL: {error}")

