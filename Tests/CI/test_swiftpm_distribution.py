"""Host-specific SwiftPM archives work without an OS-version-sensitive index."""
import hashlib
import json
from pathlib import Path
import platform
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
from zipfile import ZipFile

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
from check_docs import check_release_readme
from swiftpm_distribution import PUBLIC_REPOSITORY

REPO = Path(__file__).resolve().parents[2]
HOSTS = {
    "macos-aarch64": ("os(macOS) && arch(arm64)", ["arm64-apple-macosx"]),
    "linux-x86_64": ("os(Linux) && arch(x86_64)", ["x86_64-unknown-linux-gnu", "x86_64-unknown-linux-musl"]),
}
PLUGIN = "Plugins/RiveCatalogPlugin/plugin.swift"
LIBRARY_SOURCES = ('Sources/RiveAssetCore/RiveCatalogMetadata.swift', 'Sources/RiveAssetCore/RiveSelection.swift', 'Sources/RiveAssetRuntime/NativeRive.swift', 'Sources/RiveAssetRuntime/RiveAssetUIView.swift', 'Sources/RiveAssetRuntime/RiveAssetView.swift', 'Sources/RiveAssetRuntime/RiveBinding.swift', 'Sources/RiveAssetRuntime/RiveWorkerSource.swift')
ROOT = "RiveCatalog.artifactbundle/"
URL = "https://github.com/Alexey-Matjuk/TypeRive/releases/download"


def sha(data):
    return hashlib.sha256(data).hexdigest()


def git(repo, *args):
    return subprocess.check_output(["git", "-C", str(repo), "-c", "user.name=Regression Test",
                                    "-c", "user.email=test@example.invalid", *args], stderr=subprocess.STDOUT).decode().strip()


def binary(host):
    # Only file headers are needed to exercise the packaging verifier. No
    # synthetic executable is run; release CI smoke tests actual host tools.
    data = bytearray(40)
    if host.startswith("macos"):
        data[:4] = b"\xcf\xfa\xed\xfe"
        struct.pack_into("<I", data, 4, 0x0100000C)
    else:
        data[:6] = b"\x7fELF\x02\x01"
        struct.pack_into("<H", data, 18, 62)
    return bytes(data)


class SwiftPMDistributionTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="rive-swiftpm-host-test-")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.repo = self.root / "source"
        runtime = self.root / "runtime"
        for path in (self.repo, runtime):
            path.mkdir()
            git(path, "init", "-q")
        (runtime / "fixture.txt").write_text("runtime fixture\n")
        git(runtime, "add", ".")
        git(runtime, "commit", "-qm", "Fixture Runtime")
        self.runtime_commit = git(runtime, "rev-parse", "HEAD")
        git(self.repo, "-c", "protocol.file.allow=always", "submodule", "add", str(runtime), "Sources/RiveRuntimeC/Runtime")
        (self.repo / "tools").mkdir()
        self.packager = self.repo / "tools/swiftpm_distribution.py"
        shutil.copyfile(REPO / "tools/swiftpm_distribution.py", self.packager)
        (self.repo / PLUGIN).parent.mkdir(parents=True)
        shutil.copyfile(REPO / PLUGIN, self.repo / PLUGIN)
        for name in LIBRARY_SOURCES:
            (self.repo / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(REPO / name, self.repo / name)
        for notice in ("LICENSE", "LICENSE.Rive", "LICENSE.StaticSDK"):
            shutil.copyfile(REPO / notice, self.repo / notice)
        for document in ("README.md", "docs/development.md"):
            (self.repo / document).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(REPO / document, self.repo / document)
        git(self.repo, "add", ".")
        git(self.repo, "commit", "-qm", "Packaging fixture")
        self.archives = self.root / "host-artifacts"
        for host in HOSTS:
            executable = self.root / host
            executable.write_bytes(binary(host))
            self.pack("host", "--host", host, "--binary", executable, "--output", self.archives)

    def pack(self, *args, success=True):
        result = subprocess.run([sys.executable, str(self.packager), *map(str, args)],
                                text=True, capture_output=True, timeout=30)
        if success:
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        else:
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        return result

    def build(self, name, version, *args):
        output = self.root / name
        self.pack("build", "--archives", self.archives, "--output", output, "--version", version, *args)
        return output

    def assert_kit(self, kit, version, hosts):
        package, assets = kit / "package", kit / "assets"
        record_bytes = (package / "RELEASE.json").read_bytes()
        self.assertEqual(record_bytes, (assets / "RELEASE.json").read_bytes())
        record = json.loads(record_bytes)
        self.assertEqual(record["sourceCommit"], git(self.repo, "rev-parse", "HEAD"))
        self.assertEqual(record["sourceTree"], git(self.repo, "rev-parse", "HEAD^{tree}"))
        self.assertEqual(record["runtimeCommit"], self.runtime_commit)
        self.assertEqual(record["version"], version)
        readme = (package / "README.md").read_text()
        source = record["sourceCommit"]
        self.assertTrue(readme.startswith("# TypeRive\n\n"))
        self.assertIn(f"/blob/{source}/README.md#", readme)
        self.assertEqual(check_release_readme(readme, PUBLIC_REPOSITORY, source,
            {str(path.relative_to(package)) for path in package.rglob("*") if path.is_file()},
            lambda name: subprocess.check_output(["git", "-C", str(self.repo), "show", f"{source}:{name}"])), [])
        self.assertEqual(set(record["hosts"]), set(hosts))
        self.assertEqual(set(record), {"sourceCommit", "sourceTree", "runtimeCommit", "version", "hosts",
                                      "pluginSHA256", "packageManifestSHA256", "librarySourceSHA256"})
        self.assertEqual(record["librarySourceSHA256"], {name: sha((package / name).read_bytes()) for name in LIBRARY_SOURCES})
        self.assertEqual(record["pluginSHA256"], sha((package / PLUGIN).read_bytes()))
        manifest = (package / "Package.swift").read_text()
        self.assertIn('Package(name: "TypeRive"', manifest)
        self.assertIn('.macOS("13.1")', manifest)
        self.assertEqual(record["packageManifestSHA256"], sha(manifest.encode()))
        self.assertIn('    binary,\n    .plugin(name: "RiveCatalogPlugin",', manifest)
        self.assertIn('#else\n#error("TypeRive has no prebuilt tool for this build host.")\n#endif', manifest)
        self.assertNotIn("artifactbundleindex", manifest)
        self.assertEqual(len(re.findall(r"^#(?:if|elseif) ", manifest, re.M)), len(hosts) + 1)
        self.assertEqual(manifest.count("Target.binaryTarget("), len(hosts))
        expected_assets = {"RELEASE.json", "RELEASE.json.sha256"}
        for i, host in enumerate(hosts):
            entry = record["hosts"][host]
            name = f"rive-catalog-swiftpm-{version}-{host}.zip"
            expected_assets.update((name, name + ".sha256"))
            archive = assets / name
            archive_bytes = archive.read_bytes()
            checksum = sha(archive_bytes)
            self.assertEqual(entry["swiftPMArchive"], name)
            self.assertEqual(entry["swiftPMArchiveSHA256"], checksum)
            self.assertEqual((assets / (name + ".sha256")).read_text(), f"{checksum}  {name}\n")
            condition, triples = HOSTS[host]
            self.assertEqual(entry["supportedTriples"], triples)
            directive = "#if" if i == 0 else "#elseif"
            self.assertIn(f'{directive} {condition}\nlet binary = Target.binaryTarget(name: "RiveCatalogBinary", '
                          f'url: "{URL}/{version}/{name}", checksum: "{checksum}")', manifest)
            with ZipFile(archive) as zipped:
                info = json.loads(zipped.read(ROOT + "info.json"))
                self.assertEqual(info["artifacts"]["rive-catalog"]["variants"],
                                 [{"path": f"{host}/bin/rive-catalog", "supportedTriples": triples}])
                executable = zipped.read(ROOT + f"{host}/bin/rive-catalog")
                self.assertEqual(executable, binary(host))
                self.assertEqual(entry["executableSHA256"], sha(executable))
                self.assertEqual(zipped.getinfo(ROOT + f"{host}/bin/rive-catalog").external_attr >> 16, 0o100755)
                build = json.loads(zipped.read(ROOT + "BUILD-INFO.json"))
                self.assertEqual(build["sourceCommit"], record["sourceCommit"])
                self.assertEqual(build["archiveSHA256"], entry["archiveSHA256"])
                self.assertEqual(build["version"], version)
                notices = ["LICENSE", "LICENSE.Rive"] + (["LICENSE.StaticSDK"] if host.startswith("linux") else [])
                self.assertEqual(len(zipped.namelist()), len(notices) + 3)
                for notice in notices:
                    self.assertEqual(zipped.read(ROOT + notice), (self.repo / notice).read_bytes())
        self.assertEqual({p.name for p in assets.iterdir()}, expected_assets)
        self.assertFalse(any(package.rglob("*.zip")))
        self.assertEqual({str(f.relative_to(package)) for f in (package / "Sources").rglob("*.swift")}, set(LIBRARY_SOURCES))
        self.assertFalse((package / "Sources/RiveRuntimeC").exists())
        self.assertFalse((package / "Sources/RiveCatalogCLI").exists())
        self.assertFalse((package / ".gitmodules").exists())
        return record

    def assert_manifest_selection(self, kit, record):
        # Generic Python-only CI still verifies all generated branches and ZIPs.
        # The native jobs invoke these tests again with their pinned SwiftPM,
        # including the explicit unsupported-host error for a different host.
        swift = shutil.which("swift")
        if not swift:
            return
        output = subprocess.check_output([swift, "--version"], text=True)
        match = re.search(r"Swift version (\d+)\.(\d+)", output)
        if not match or tuple(map(int, match.groups())) < (6, 2):
            return
        host = {("Darwin", "arm64"): "macos-aarch64",
                ("Linux", "x86_64"): "linux-x86_64"}.get((platform.system(), platform.machine()))
        args = [swift, "package", "--package-path", str(kit / "package"), "--cache-path", str(self.root / "cache"),
                "--disable-dependency-cache", "--disable-netrc"]
        if platform.system() == "Darwin":
            args.append("--disable-keychain")
        result = subprocess.run([*args, "dump-package"], text=True, capture_output=True, timeout=60)
        if host in record["hosts"]:
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            dumped = json.loads(result.stdout)
            platforms = {p["platformName"]: p["version"] for p in dumped["platforms"]}
            self.assertEqual(platforms["macos"], "13.1")
            target = next(t for t in dumped["targets"] if t["name"] == "RiveCatalogBinary")
            entry = record["hosts"][host]
            self.assertEqual(target["type"], "binary")
            self.assertEqual(target["url"], f"{URL}/{record['version']}/{entry['swiftPMArchive']}")
            self.assertEqual(target["checksum"], entry["swiftPMArchiveSHA256"])
        else:
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("no prebuilt tool for this build host", result.stderr)

    def test_stable_distribution_both_host_branches(self):
        version = "0.2.0"
        kit = self.build("release", version)
        record = self.assert_kit(kit, version, list(HOSTS))
        self.assert_manifest_selection(kit, record)

    def test_single_host_prerelease_has_no_other_archives(self):
        for host in HOSTS:
            with self.subTest(host=host):
                version = "0.0.0-local"
                kit = self.build("kit-" + host, version, "--test-host", host)
                record = self.assert_kit(kit, version, [host])
                self.assert_manifest_selection(kit, record)
        self.assertIn("Single-host smoke requires a prerelease version", self.pack("build", "--archives", self.archives,
                      "--output", self.root / "bad-version", "--version", "0.1.1", "--test-host", "macos-aarch64",
                      success=False).stderr)

    def test_retired_macos_host_and_wrong_macho_architecture_are_rejected(self):
        path = self.root / "intel"
        executable = bytearray(binary("macos-aarch64"))
        struct.pack_into("<I", executable, 4, 0x01000007)
        path.write_bytes(executable)
        output = self.root / "rejected-host"
        failure = self.pack("host", "--host", "macos-x86_64", "--binary", path,
                            "--output", output, success=False)
        self.assertIn("invalid choice", failure.stderr)
        failure = self.pack("host", "--host", "macos-aarch64", "--binary", path,
                            "--output", output, success=False)
        self.assertIn("Incorrect Mach-O host", failure.stderr)
        self.assertFalse(output.exists())

    def test_tampered_host_archive_cannot_be_repackaged(self):
        path = self.archives / "rive-catalog-macos-aarch64.zip"
        with path.open("ab") as stream:
            stream.write(b"tampered")
        failure = self.pack("build", "--archives", self.archives, "--output", self.root / "bad", "--version", "0.1.1", success=False)
        self.assertIn("Archive checksum mismatch", failure.stderr)
        self.assertFalse((self.root / "bad").exists())


if __name__ == "__main__":
    unittest.main()
