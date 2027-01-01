#!/usr/bin/env python3
"""Prepare verified host ZIPs, a thin SwiftPM package with direct host ZIPs.

No network, ref mutation or publication. SwiftPM and Gradle use the identical
host executable bytes. Single-host prereleases are only for local smoke.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import struct
import subprocess
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo

REPO = Path(__file__).resolve().parents[1]
HOSTS = {
    "macos-aarch64": ["arm64-apple-macosx"],
    "linux-x86_64": ["x86_64-unknown-linux-gnu", "x86_64-unknown-linux-musl"],
}
HOST_CONDITIONS = {
    "macos-aarch64": "os(macOS) && arch(arm64)",
    "linux-x86_64": "os(Linux) && arch(x86_64)",
}
NOTICES = {"LICENSE": 64 * 1024, "LICENSE.Rive": 64 * 1024,
           "LICENSE.StaticSDK": 256 * 1024}
MAX_BINARY = 128 * 1024 * 1024
PUBLIC_REPOSITORY = "https://github.com/Alexey-Matjuk/RiveAssetGenerator"
ROOT = "RiveCatalog.artifactbundle/"
PLUGIN = "Plugins/RiveCatalogPlugin/plugin.swift"
LIBRARY_SOURCES = (
    "Sources/RiveAssetCore/RiveCatalogMetadata.swift",
    "Sources/RiveAssetCore/RiveSelection.swift",
    "Sources/RiveAssetRuntime/NativeRive.swift",
    "Sources/RiveAssetRuntime/RiveAssetUIView.swift",
    "Sources/RiveAssetRuntime/RiveAssetView.swift",
    "Sources/RiveAssetRuntime/RiveBinding.swift",
    "Sources/RiveAssetRuntime/RiveWorkerSource.swift",
)
def package_manifest(version, records):
    # The manifest runs on the host, even when the app targets iOS. Select the
    # exact host ZIP here instead of the artifact index's version-sensitive
    # triple equality check (which rejects versioned Xcode host triples).
    branches = []
    for host, record in records.items():
        directive = "#if" if not branches else "#elseif"
        url = f"{PUBLIC_REPOSITORY}/releases/download/{version}/{record['swiftPMArchive']}"
        branches.append(f'{directive} {HOST_CONDITIONS[host]}\n'
                        f'let binary = Target.binaryTarget(name: "RiveCatalogBinary", url: "{url}", '
                        f'checksum: "{record["swiftPMArchiveSHA256"]}")')
    selection = "\n".join(branches)
    return f'''// swift-tools-version: 6.2
import PackageDescription

{selection}
#else
#error("RiveAssetGenerator has no prebuilt tool for this build host.")
#endif

// The app-side SDK is available on Apple build hosts only. The Linux host
// CLI and neutral generated resource product never link the Apple runtime.
#if os(macOS)
let appProducts: [Product] = [.library(name: "RiveAssetRuntime", targets: ["RiveAssetRuntime"])]
let appDependencies: [Package.Dependency] = [.package(url: "https://github.com/rive-app/rive-ios.git", exact: "6.32.1")]
let appTargets: [Target] = [.target(name: "RiveAssetRuntime", dependencies: [
    "RiveAssetCore", .product(name: "RiveRuntime", package: "rive-ios")
])]
#else
let appProducts: [Product] = []
let appDependencies: [Package.Dependency] = []
let appTargets: [Target] = []
#endif

let package = Package(name: "RiveAssetGenerator", platforms: [.iOS(.v14), .macOS("13.1"), .tvOS(.v16), .visionOS(.v1), .macCatalyst(.v14)], products: [
    .library(name: "RiveAssetCore", targets: ["RiveAssetCore"]),
    .plugin(name: "RiveCatalogPlugin", targets: ["RiveCatalogPlugin"]),
] + appProducts, dependencies: appDependencies, targets: [
    .target(name: "RiveAssetCore"),
    binary,
    .plugin(name: "RiveCatalogPlugin", capability: .buildTool(), dependencies: ["RiveCatalogBinary"]),
] + appTargets)
'''.encode()


def package_readme(version, source_sha):
    return ("# RiveAssetGenerator\n\n"
        f"SwiftPM binary distribution `{version}`. [Source]({PUBLIC_REPOSITORY}/tree/{source_sha}).\n\n"
        "Attach `RiveCatalogPlugin` to the consuming target and link `RiveAssetCore` "
        "(metadata only) or `RiveAssetRuntime` (Apple playback and data binding). The host tool is downloaded "
        "from the release and is not linked into the app.\n\n"
        f"[Quick start]({PUBLIC_REPOSITORY}/blob/{source_sha}/README.md#quick-start) · "
        f"[Development & releases]({PUBLIC_REPOSITORY}/blob/{source_sha}/docs/development.md)\n\n"
        "[MIT](LICENSE) · [Rive/Skia notices](LICENSE.Rive) · [Linux static SDK notices](LICENSE.StaticSDK)\n")


def expect(condition, message):
    if not condition:
        raise ValueError(message)


def git(repo, *args):
    return subprocess.check_output(["git", "-C", str(repo), *args])


def digest(data):
    return hashlib.sha256(data).hexdigest()


def file_digest(path):
    checksum = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            checksum.update(chunk)
    return checksum.hexdigest()


def json_bytes(data):
    return (json.dumps(data, indent=2, sort_keys=True) + "\n").encode()


def source_identity(repo):
    source = git(repo, "rev-parse", "HEAD^{commit}").decode().strip()
    tree = git(repo, "rev-parse", "HEAD^{tree}").decode().strip()
    entry = git(repo, "ls-tree", "HEAD", "Sources/RiveRuntimeC/Runtime").decode().split()
    expect(len(entry) == 4 and entry[:2] == ["160000", "commit"], "Missing official Runtime gitlink")
    runtime = entry[2]
    expect(all(re.fullmatch(r"[0-9a-f]{40}", x) for x in (source, tree, runtime)), "Invalid source identity")
    # Refuse modified/untracked source files and an uninitialized/moved submodule.
    expect(not git(repo, "status", "--porcelain", "--untracked-files=all"), "Source checkout has changes")
    checkout = repo / "Sources/RiveRuntimeC/Runtime"
    expect((checkout / ".git").exists() and
           git(checkout, "rev-parse", "HEAD").decode().strip() == runtime and
           not git(checkout, "status", "--porcelain", "--untracked-files=all"),
           "Initialize the exact unmodified Runtime gitlink")
    return {"sourceCommit": source, "sourceTree": tree, "runtimeCommit": runtime}


def source_file(repo, name):
    content = git(repo, "show", "HEAD:" + name)
    expect(content == (repo / name).read_bytes(), f"Source file does not match committed bytes: {name}")
    return content


def notice_names(host):
    return ["LICENSE", "LICENSE.Rive"] + (["LICENSE.StaticSDK"] if host == "linux-x86_64" else [])


def verify_binary(host, data):
    expect(host in HOSTS, f"Unsupported host: {host}")
    expect(0 < len(data) <= MAX_BINARY, f"Invalid executable size: {host}")
    if host == "macos-aarch64":
        cpu = 0x0100000C
        expect(len(data) >= 8 and data[:4] == b"\xcf\xfa\xed\xfe" and
               struct.unpack_from("<I", data, 4)[0] == cpu, f"Incorrect Mach-O host: {host}")
    else:
        expect(len(data) >= 20 and data[:6] == b"\x7fELF\x02\x01" and
               struct.unpack_from("<H", data, 18)[0] == 62, "Incorrect Linux x86_64 ELF")


def put(archive, name, data, mode=0o100644):
    info = ZipInfo(name, (1980, 1, 1, 0, 0, 0))
    info.create_system = 3
    info.external_attr = mode << 16
    archive.writestr(info, data, compress_type=ZIP_DEFLATED, compresslevel=9)


def read_entry(archive, info, limit, mode):
    expect(not info.is_dir() and 0 < info.file_size <= limit and
           (info.external_attr >> 16) == mode, f"Invalid archive entry: {info.filename}")
    with archive.open(info) as stream:
        data = stream.read(limit + 1)
    expect(len(data) == info.file_size and len(data) <= limit, f"Incorrect entry size: {info.filename}")
    return data


def host_paths(directory, host):
    name = f"rive-catalog-{host}.zip"
    return directory / name, directory / (name + ".sha256"), directory / (name + ".provenance.json")


def package_host(repo, host, binary, output):
    source = source_identity(repo)
    expect(binary.is_file() and 0 < binary.stat().st_size <= MAX_BINARY, "Invalid host executable")
    data = binary.read_bytes()
    verify_binary(host, data)
    notices = {name: source_file(repo, name) for name in notice_names(host)}
    expect(all(0 < len(value) <= NOTICES[name] for name, value in notices.items()), "Invalid license notice")
    output.mkdir(parents=True, exist_ok=True)
    archive, checksum, provenance = host_paths(output, host)
    expect(not any(path.exists() for path in (archive, checksum, provenance)), f"Refusing to overwrite {host}")
    with ZipFile(archive, "x", ZIP_DEFLATED, compresslevel=9) as zipped:
        put(zipped, "rive-catalog", data, 0o100755)
        for name, value in notices.items():
            put(zipped, name, value)
    sha = file_digest(archive)
    checksum.write_text(f"{sha}  {archive.name}\n")
    provenance.write_bytes(json_bytes({**source, "host": host, "archiveSHA256": sha,
                                       "executableSHA256": digest(data)}))
    print(host, len(data), sha)


def read_host(repo, directory, host, source):
    archive, checksum, provenance = host_paths(directory, host)
    expect(0 < archive.stat().st_size <= MAX_BINARY + 1024 * 1024, f"Invalid ZIP size: {host}")
    sha = file_digest(archive)
    expect(checksum.read_text() == f"{sha}  {archive.name}\n", f"Archive checksum mismatch: {host}")
    names = notice_names(host)
    with ZipFile(archive) as zipped:
        entries = zipped.infolist()
        expect(len(entries) == len(names) + 1 and {e.filename for e in entries} == {"rive-catalog", *names},
               f"Unexpected archive entries: {host}")
        data = read_entry(zipped, zipped.getinfo("rive-catalog"), MAX_BINARY, 0o100755)
        verify_binary(host, data)
        for name in names:
            expect(read_entry(zipped, zipped.getinfo(name), NOTICES[name], 0o100644) == source_file(repo, name),
                   f"License mismatch: {host}/{name}")
    expected = {**source, "host": host, "archiveSHA256": sha, "executableSHA256": digest(data)}
    expect(provenance.read_bytes() == json_bytes(expected), f"Unmatched source provenance: {host}")
    return data, expected


def write_checksum(path):
    value = file_digest(path)
    with path.with_name(path.name + ".sha256").open("x") as out:
        out.write(f"{value}  {path.name}\n")
    return value


def build_distribution(repo, archives, output, version, test_host=None):
    stable_version = re.fullmatch(r"(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)", version)
    if test_host:
        expect(re.fullmatch(r"\d+\.\d+\.\d+-[0-9A-Za-z.-]+", version),
               "Single-host smoke requires a prerelease version")
    else:
        expect(stable_version, "A complete release requires a stable SemVer version")
    hosts = [test_host] if test_host else list(HOSTS)
    source = source_identity(repo)
    payloads = {host: read_host(repo, archives, host, source) for host in hosts}
    plugin = source_file(repo, PLUGIN)
    notices = {name: source_file(repo, name) for name in NOTICES}
    libraries = {name: source_file(repo, name) for name in LIBRARY_SOURCES}
    expect(all(0 < len(value) <= 256 * 1024 for value in libraries.values()), "Invalid app library source")
    expect(all(0 < len(value) <= NOTICES[name] for name, value in notices.items()), "Invalid license notice")

    # Keep archives out of the thin Git tree; consumers download one host ZIP.
    output.mkdir(parents=True, exist_ok=False)
    assets = output / "assets"
    package = output / "package"
    assets.mkdir()
    package.mkdir()
    records = {}
    stem = f"rive-catalog-swiftpm-{version}"
    for host, (data, record) in payloads.items():
        triples = HOSTS[host]
        manifest = {"schemaVersion": "1.0", "artifacts": {"rive-catalog": {
            "type": "executable", "version": version,
            "variants": [{"path": f"{host}/bin/rive-catalog", "supportedTriples": triples}]}}}
        name = f"{stem}-{host}.zip"
        archive = assets / name
        with ZipFile(archive, "x", ZIP_DEFLATED, compresslevel=9) as zipped:
            put(zipped, ROOT + "info.json", json_bytes(manifest))
            put(zipped, ROOT + "BUILD-INFO.json", json_bytes({**record, "version": version}))
            for notice in notice_names(host):
                put(zipped, ROOT + notice, notices[notice])
            put(zipped, ROOT + f"{host}/bin/rive-catalog", data, 0o100755)
        archive_digest = write_checksum(archive)
        records[host] = {**record, "swiftPMArchive": name,
                         "swiftPMArchiveSHA256": archive_digest, "supportedTriples": triples}

    manifest = package_manifest(version, records)
    (package / "Package.swift").write_bytes(manifest)
    (package / PLUGIN).parent.mkdir(parents=True)
    (package / PLUGIN).write_bytes(plugin)
    for name, data in notices.items():
        (package / name).write_bytes(data)
    for name, data in libraries.items():
        (package / name).parent.mkdir(parents=True, exist_ok=True)
        (package / name).write_bytes(data)
    record = {**source, "version": version, "hosts": records,
              "pluginSHA256": digest(plugin), "packageManifestSHA256": digest(manifest),
              "librarySourceSHA256": {name: digest(data) for name, data in libraries.items()}}
    for directory in (package, assets):
        (directory / "RELEASE.json").write_bytes(json_bytes(record))
    write_checksum(assets / "RELEASE.json")
    (package / "README.md").write_text(package_readme(version, source["sourceCommit"]), encoding="utf-8")
    for host, record in records.items():
        print(host, record["swiftPMArchive"], record["swiftPMArchiveSHA256"])
    print("Source", source["sourceCommit"], "runtime", source["runtimeCommit"])
    print("Release record SHA256:", file_digest(package / "RELEASE.json"))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    host = sub.add_parser("host")
    host.add_argument("--host", choices=HOSTS, required=True)
    host.add_argument("--binary", type=Path, required=True)
    host.add_argument("--output", type=Path, required=True)
    build = sub.add_parser("build")
    build.add_argument("--archives", type=Path, required=True)
    build.add_argument("--output", type=Path, required=True)
    build.add_argument("--version", required=True)
    build.add_argument("--test-host", choices=HOSTS, help="single-host non-stable smoke only")
    args = parser.parse_args()
    if args.command == "host":
        package_host(REPO, args.host, args.binary, args.output)
    else:
        build_distribution(REPO, args.archives, args.output, args.version, args.test_host)


if __name__ == "__main__":
    main()
