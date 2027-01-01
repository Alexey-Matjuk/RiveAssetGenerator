import hashlib
import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
import central_bundle as central


class CompiledMavenArtifacts(unittest.TestCase):
    def fixture(self, root, version):
        release = {"version": version, "sourceCommit": "a" * 40, "sourceTree": "b" * 40,
                   "hosts": {host: {"archiveSHA256": hashlib.sha256(host.encode()).hexdigest()}
                             for host in central.HOSTS}}
        project_name = "RiveAssetGenerator" if version == "0.1.1" else "TypeRive"
        repo_url = f"https://github.com/Alexey-Matjuk/{project_name}"
        def module(artifact, packaging, extensions, group=central.GROUP, dependencies=()):
            base = root / group.replace(".", "/") / artifact / version
            base.mkdir(parents=True, exist_ok=True)
            stem = base / f"{artifact}-{version}"
            deps = "".join(f"<dependency><groupId>{g}</groupId><artifactId>{a}</artifactId><version>{v}</version></dependency>" for g,a,v in dependencies)
            Path(str(stem) + ".pom").write_text(f'''<project xmlns="http://maven.apache.org/POM/4.0.0"><groupId>{group}</groupId><artifactId>{artifact}</artifactId><version>{version}</version><packaging>{packaging}</packaging><name>{project_name}</name><description>Fixture</description><url>{repo_url}</url><developers><developer><name>Alexey Matjuk</name></developer></developers><scm><url>{repo_url}</url><tag>source/{version}</tag><connection>scm:git:url</connection><developerConnection>scm:git:url</developerConnection></scm><licenses><license><name>MIT</name></license></licenses><properties><rive.sourceCommit>{release['sourceCommit']}</rive.sourceCommit><rive.sourceTree>{release['sourceTree']}</rive.sourceTree></properties><dependencies>{deps}</dependencies></project>''')
            for extension in extensions:
                Path(str(stem) + extension).write_bytes(b"fixture")
            return stem
        module(central.PLUGIN, "jar", [".jar", "-sources.jar", "-javadoc.jar", ".module"])
        module(central.MARKER, "pom", [], group=central.MARKER_GROUP, dependencies=[(central.GROUP, central.PLUGIN, version)])
        stem = module(central.CLI, "pom", [])
        for host in central.HOSTS:
            Path(str(stem) + f"-{host}.zip").write_bytes(host.encode())
        return release, module

    def test_plugin_and_cli_only_kit_requires_nine_artifacts(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            record, _ = self.fixture(root, "0.1.1")
            self.assertEqual(len(central.publication(root, record, complete=True)), 9)
            pom = next(root.rglob("*.pom"))
            original = pom.read_text()
            pom.write_text(original.replace("<name>RiveAssetGenerator</name>", "<name>TypeRive</name>"))
            with self.assertRaisesRegex(ValueError, "Incorrect name"):
                central.publication(root, record, complete=True)

    def test_retired_host_is_rejected_before_maven_staging(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            record, _ = self.fixture(root, "0.2.0")
            record["hosts"]["macos-x86_64"] = {"archiveSHA256": "a" * 64}
            with self.assertRaisesRegex(ValueError, "Unknown or missing hosts"):
                central.publication(root, record, complete=True)

    def test_new_kit_requires_all_compiled_libraries_and_matching_versions(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            record, module = self.fixture(root, "0.2.0")
            with self.assertRaises(FileNotFoundError):
                central.publication(root, record, complete=True)
            core = module(central.CORE, "jar", [".jar", "-sources.jar", "-javadoc.jar", ".module", "-kotlin-tooling-metadata.json"])
            module(central.CORE_JVM, "jar", [".jar", "-sources.jar", "-javadoc.jar", ".module"])
            runtime = module(central.RUNTIME, "aar", [".aar", "-sources.jar", "-javadoc.jar", ".module"], dependencies=[(central.GROUP, central.CORE, "0.2.0")])
            metadata_file = Path(str(core) + ".module")
            metadata = {"variants":[{"available-at":{"group":central.GROUP,"module":central.CORE_JVM,"version":"0.2.0","url":f"../../{central.CORE_JVM}/0.2.0/{central.CORE_JVM}-0.2.0.module"}}]}
            metadata_file.write_text(json.dumps(metadata))
            files = central.publication(root, record, complete=True)
            self.assertEqual(len(files), 25)
            pom = next(root.rglob("*.pom"))
            original = pom.read_text()
            for old, new, field in (
                ("<name>TypeRive</name>", "<name>RiveAssetGenerator</name>", "name"),
                ("https://github.com/Alexey-Matjuk/TypeRive", "https://github.com/Alexey-Matjuk/RiveAssetGenerator", "url"),
            ):
                with self.subTest(field=field):
                    pom.write_text(original.replace(old, new))
                    with self.assertRaisesRegex(ValueError, f"Incorrect {field}"):
                        central.publication(root, record, complete=True)
                    pom.write_text(original)
            manifest = central.artifact_manifest(root, files)
            self.assertIn(b"rive-asset-runtime-0.2.0.aar", manifest)
            self.assertIn(b"rive-asset-core-jvm-0.2.0.jar", manifest)
            metadata["variants"][0]["available-at"]["version"] = "0.1.1"
            metadata_file.write_text(json.dumps(metadata))
            with self.assertRaisesRegex(ValueError, "matching JVM variant"):
                central.publication(root, record, complete=True)
            metadata["variants"][0]["available-at"]["version"] = "0.2.0"
            metadata_file.write_text(json.dumps(metadata))
            Path(str(runtime) + ".pom").write_text(Path(str(runtime) + ".pom").read_text().replace("<artifactId>rive-asset-core</artifactId><version>0.2.0</version>", "<artifactId>rive-asset-core</artifactId><version>0.1.1</version>"))
            with self.assertRaisesRegex(ValueError, "matching core release"):
                central.publication(root, record, complete=True)


if __name__ == "__main__":
    unittest.main()
