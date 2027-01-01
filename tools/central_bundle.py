#!/usr/bin/env python3
"""Verify or locally sign the staged Maven Central publication; never uploads."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import xml.etree.ElementTree as ET
from zipfile import ZIP_DEFLATED, ZipFile

from swiftpm_distribution import HOSTS, expect, file_digest

GROUP = "io.github.alexey-matjuk"
PLUGIN = "rive-assets-gradle-plugin"
MARKER_GROUP = GROUP + ".rive-assets"
MARKER = MARKER_GROUP + ".gradle.plugin"
CLI = "rive-catalog-cli"
CORE = "rive-asset-core"
CORE_JVM = CORE + "-jvm"
RUNTIME = "rive-asset-runtime"


def compiled_libraries(version):
    # 0.1.x releases are immutable legacy three-module kits. New 0.2+ kits
    # must contain the compiled core/Android publications, never an optional
    # auto-detection based on staged files (which could silently omit one).
    return tuple(map(int, version.split("-", 1)[0].split("."))) >= (0, 2, 0)


def expected_artifact_count(version, hosts=len(HOSTS)):
    return 7 + hosts + (16 if compiled_libraries(version) else 0)
NS = {"m": "http://maven.apache.org/POM/4.0.0"}
REPO_URL = "https://github.com/Alexey-Matjuk/TypeRive"


def publication(repository, release, complete):
    version = release["version"]
    expect(re.fullmatch(r"(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-[0-9A-Za-z.-]+)?", version),
           "Invalid version")
    # Immutable 0.1.x POMs retain their original branding. New kits must use TypeRive.
    project_name = "TypeRive" if compiled_libraries(version) else "RiveAssetGenerator"
    repo_url = REPO_URL if compiled_libraries(version) else "https://github.com/Alexey-Matjuk/RiveAssetGenerator"
    hosts = release["hosts"]
    expect(hosts and set(hosts) <= set(HOSTS), "Unknown or missing hosts")
    if complete:
        expect(set(hosts) == set(HOSTS) and "-" not in version, "Signing requires all hosts and a stable release")
    files = []

    def module(group, artifact, packaging, extensions):
        base = repository / group.replace(".", "/") / artifact / version
        stem = f"{artifact}-{version}"
        pom = base / (stem + ".pom")
        root = ET.parse(pom).getroot()
        def value(path):
            return root.findtext("m:" + path.replace("/", "/m:"), namespaces=NS)
        checks = {
            "groupId": group, "artifactId": artifact, "version": version,
            "packaging": packaging, "name": project_name, "url": repo_url,
            "developers/developer/name": "Alexey Matjuk", "scm/url": repo_url,
            "scm/tag": f"source/{version}", "licenses/license/name": "MIT",
            "properties/rive.sourceCommit": release["sourceCommit"],
            "properties/rive.sourceTree": release["sourceTree"],
        }
        for path, wanted in checks.items():
            actual = value(path)
            if path == "packaging" and actual is None:
                actual = "jar"  # Maven default
            expect(actual == wanted, f"Incorrect {path}: {pom}")
        expect(value("description") and value("scm/connection") and value("scm/developerConnection"),
               f"Incomplete project metadata: {pom}")
        expected = [pom] + [base / (stem + suffix) for suffix in extensions]
        expect(all(p.is_file() and not p.is_symlink() and p.stat().st_size > 0 for p in expected),
               f"Missing publication files: {base}")
        # Only version-specific publication artifacts go into the Central bundle.
        # Checksums are rebuilt; repository-level maven-metadata.xml is not uploaded.
        expected_names = {p.name for p in expected}
        actual_names = {p.name for p in base.iterdir() if p.is_file() and
                        not p.name.endswith((".md5", ".sha1", ".sha256", ".sha512"))}
        expect(actual_names == expected_names, f"Unexpected publication files: {actual_names - expected_names}")
        files.extend(expected)
        return root, base, stem

    module(GROUP, PLUGIN, "jar", [".jar", "-sources.jar", "-javadoc.jar", ".module"])
    marker, _, _ = module(MARKER_GROUP, MARKER, "pom", [])
    dependencies = marker.findall("m:dependencies/m:dependency", NS)
    expect(len(dependencies) == 1 and
           [dependencies[0].findtext("m:" + key, namespaces=NS) for key in ("groupId", "artifactId", "version")]
           == [GROUP, PLUGIN, version], "Plugin marker must depend on the exact implementation")
    if compiled_libraries(version):
        core, core_base, core_stem = module(GROUP, CORE, "jar", [".jar", "-sources.jar", "-javadoc.jar", ".module", "-kotlin-tooling-metadata.json"])
        jvm, _, _ = module(GROUP, CORE_JVM, "jar", [".jar", "-sources.jar", "-javadoc.jar", ".module"])
        runtime, _, _ = module(GROUP, RUNTIME, "aar", [".aar", "-sources.jar", "-javadoc.jar", ".module"])
        def coordinates(pom):
            return {(item.findtext("m:groupId", namespaces=NS), item.findtext("m:artifactId", namespaces=NS),
                     item.findtext("m:version", namespaces=NS)) for item in pom.findall("m:dependencies/m:dependency", NS)}
        for pure in (core, jvm):
            expect(all(group == "org.jetbrains.kotlin" for group, _, _ in coordinates(pure)),
                   "Core publication must not depend on Android, Compose, or the Rive SDK")
        expect({item for item in coordinates(runtime) if item[:2] == (GROUP, CORE)} == {(GROUP, CORE, version)},
               "Android runtime must depend on matching core release")
        metadata = json.loads((core_base / (core_stem + ".module")).read_text())
        redirects = [v["available-at"] for v in metadata["variants"] if "available-at" in v]
        expect(redirects and all((item.get("group"), item.get("module"), item.get("version")) == (GROUP, CORE_JVM, version)
                                 for item in redirects), "Core Gradle metadata must resolve the matching JVM variant")
        expect(all(item.get("url") == f"../../{CORE_JVM}/{version}/{CORE_JVM}-{version}.module" for item in redirects),
               "Core Gradle metadata has an invalid JVM variant URL")
    _, base, stem = module(GROUP, CLI, "pom", ["-" + host + ".zip" for host in hosts])
    for host, record in hosts.items():
        expect(file_digest(base / (stem + "-" + host + ".zip")) == record["archiveSHA256"],
               f"CLI ZIP does not match release: {host}")
    expect(len(files) == expected_artifact_count(version, len(hosts)), "Incorrect number of Maven artifacts")
    return files


def artifact_manifest(repository, files):
    return "".join(f"{file_digest(path)}  {path.relative_to(repository).as_posix()}\n"
                   for path in sorted(files)).encode()


def sign_bundle(repository, files, manifest, key, output):
    # Key fingerprint is explicit; GPG uses the caller's ordinary local keyring.
    # Passwords/private keys are never passed into this script or saved.
    expect(re.fullmatch(r"[0-9A-Fa-f]{40,64}", key), "Use the full GPG key fingerprint")
    expect(not output.exists(), "Refusing to overwrite bundle")
    checksums = {name: sha for sha, name in
                 (line.split("  ", 1) for line in manifest.decode().splitlines())}
    with tempfile.TemporaryDirectory(prefix="rive-central-", dir=output.parent) as temp:
        staged = Path(temp) / "central.zip"
        with ZipFile(staged, "x", ZIP_DEFLATED) as bundle:
            for artifact in files:
                name = artifact.relative_to(repository).as_posix()
                data = artifact.read_bytes()
                expect(hashlib.sha256(data).hexdigest() == checksums[name],
                       f"Maven artifact changed while preparing bundle: {name}")
                copy = Path(temp) / "artifact"
                copy.write_bytes(data)
                signature = Path(temp) / "artifact.asc"
                subprocess.run(["gpg", "--local-user", key, "--armor", "--detach-sign",
                                "--output", str(signature), str(copy)], check=True)
                subprocess.run(["gpg", "--verify", str(signature), str(copy)], check=True)
                bundle.writestr(name, data)
                bundle.writestr(name + ".asc", signature.read_bytes())
                signature.unlink()
                for algorithm in ("md5", "sha1"):  # Required Maven Central repository checksums.
                    bundle.writestr(name + "." + algorithm, hashlib.new(algorithm, data).hexdigest())
        # Publish the completed local ZIP atomically without overwriting a path.
        os.link(staged, output)
    print(output)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repository", required=True, type=Path)
    parser.add_argument("--release", required=True, type=Path)
    manifests = parser.add_mutually_exclusive_group()
    manifests.add_argument("--write-manifest", type=Path, help="Record the verified Maven artifact SHA-256 hashes")
    manifests.add_argument("--manifest", type=Path, help="Verify the release kit's artifact SHA-256 hashes")
    parser.add_argument("--key", help="Full local GPG signing-key fingerprint")
    parser.add_argument("--output", type=Path, help="Signed Central Portal upload ZIP")
    args = parser.parse_args()
    expect((args.key is None) == (args.output is None), "--key and --output must be supplied together")
    release = json.loads(args.release.read_text())
    expect(all(re.fullmatch(r"[0-9a-f]{40}", release[field]) for field in
               ("sourceCommit", "sourceTree", "runtimeCommit")), "Invalid source identity")
    files = publication(args.repository, release, args.key is not None)
    manifest = artifact_manifest(args.repository, files)
    if args.write_manifest:
        with args.write_manifest.open("xb") as out:
            out.write(manifest)
    if args.manifest:
        expect(args.manifest.read_bytes() == manifest, "Maven artifact SHA-256 manifest mismatch")
    print(f"Verified {len(files)} artifacts for {release['sourceCommit']}")
    if args.key:
        expect(args.manifest is not None, "Signing requires the verified release kit SHA-256 manifest")
        sign_bundle(args.repository, files, manifest, args.key, args.output)


if __name__ == "__main__":
    main()
