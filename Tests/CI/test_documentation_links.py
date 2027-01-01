"""Independent link-target regressions: no HTTP requests or native build."""
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
from check_docs import anchors, check, check_release_readme, links
from swiftpm_distribution import NOTICES, PUBLIC_REPOSITORY, package_readme


class MarkdownLinkTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.repo = Path(temp.name)
        subprocess.run(["git", "init", "-q", str(self.repo)], check=True)
        (self.repo / "docs").mkdir()
        (self.repo / "README.md").write_text("# Quick Start\n")
        (self.repo / "docs/guide.md").write_text("# Guide\n")
        subprocess.run(["git", "-C", str(self.repo), "add", "."], check=True)

    def write(self, path, text):
        (self.repo / path).write_text(text, encoding="utf-8")

    def test_existing_file_with_missing_heading_is_an_error(self):
        self.write("README.md", "# Quick Start\n[good](#quick-start)\n[bad](#setup)\n"
                   "[guide](docs/guide.md#guide)\n[bad guide](docs/guide.md#missing)\n")
        errors = check(self.repo)
        self.assertEqual(len(errors), 2)
        self.assertIn("README.md:3: missing Markdown anchor: #setup", errors)
        self.assertIn("README.md:5: missing Markdown anchor: docs/guide.md#missing", errors)

    def test_headings_support_duplicate_suffix_unicode_and_explicit_anchors(self):
        markdown = """## This'll be a _Helpful_ Section About Θ!
## Mixed  Spaces
## Model_ID
## Repeat
## Repeat
## Repeat-1
## Repeat
Setext title
------------
<a name="manual-link"></a>

"""
        self.assertEqual(anchors(markdown), {
            "thisll-be-a-helpful-section-about-θ", "mixed--spaces", "model_id",
            "repeat", "repeat-1", "repeat-1-1", "repeat-2", "setext-title", "manual-link",
        })
        self.write("docs/guide.md", markdown)
        self.write("README.md", "[Unicode](docs/guide.md#thisll-be-a-helpful-section-about-%CE%B8)\n"
                   "[Second](docs/guide.md#repeat-1)\n[Explicit](docs/guide.md#manual-link)\n")
        self.assertEqual(check(self.repo), [])

    def test_fenced_inline_and_commented_examples_are_not_links_or_anchors(self):
        markdown = """# Actual
````markdown
## Not a heading
```
[Not a link](missing.md)
````
<!-- ## Fake
<a name="invisible"></a>
[Invisible](missing.md) -->
`[Literal](missing.md)`
[Actual](#actual)
"""
        self.assertEqual(anchors(markdown), {"actual"})
        self.assertEqual(list(links(markdown)), [(11, "#actual")])
        self.write("README.md", markdown)
        self.assertEqual(check(self.repo), [])

    def test_relative_document_symlink_is_not_a_valid_fragment_target(self):
        (self.repo / "docs/link.md").symlink_to("guide.md")
        subprocess.run(["git", "-C", str(self.repo), "add", "docs/link.md"], check=True)
        self.write("README.md", "[Link](docs/link.md#guide)\n")
        self.assertTrue(check(self.repo))


class GeneratedReleaseReadmeTests(unittest.TestCase):
    def setUp(self):
        self.source = subprocess.check_output(["git", "-C", str(ROOT), "rev-parse", "HEAD"], text=True).strip()
        self.readme = package_readme("0.2.0", self.source)
        self.package_files = {"README.md", "Package.swift", "RELEASE.json", *NOTICES}

    def read_source(self, path):
        return subprocess.check_output(["git", "-C", str(ROOT), "show", f"{self.source}:{path}"],
                                       stderr=subprocess.DEVNULL)

    def check(self, text=None, source_reader=None, package_files=None):
        return check_release_readme(self.readme if text is None else text, PUBLIC_REPOSITORY, self.source,
                                    self.package_files if package_files is None else package_files,
                                    self.read_source if source_reader is None else source_reader)

    def test_generated_template_resolves_against_exact_source_commit(self):
        self.assertIn(f"/blob/{self.source}/README.md#", self.readme)
        self.assertIn(f"/blob/{self.source}/docs/development.md", self.readme)
        self.assertEqual(self.check(), [])

    def test_original_quick_start_bug_fails_even_if_packager_and_verifier_use_same_template(self):
        old = self.readme.replace("/README.md#quick-start", "/README.md#setup")
        errors = self.check(old)
        self.assertEqual(len(errors), 1)
        self.assertIn("missing Markdown anchor", errors[0])
        self.assertIn("#setup", errors[0])

    def test_renaming_heading_without_updating_template_is_rejected(self):
        def renamed(name):
            data = self.read_source(name)
            return data.replace(b"## Quick Start", b"## Renamed") if name == "README.md" else data
        errors = self.check(source_reader=renamed)
        self.assertEqual(len(errors), 1)
        self.assertIn("missing Markdown anchor", errors[0])

    def test_wrong_commit_missing_document_and_missing_package_file_are_rejected(self):
        bad = self.readme.replace(f"/blob/{self.source}/README.md", "/blob/main/README.md")
        self.assertIn("not pinned to the reviewed commit", self.check(bad)[0])
        bad = self.readme.replace("docs/development.md", "docs/absent.md")
        self.assertIn("missing or invalid pinned source link target", self.check(bad)[0])
        self.assertIn("missing package link target", self.check(package_files=self.package_files - {"LICENSE"})[0])

    def test_generated_readme_internal_anchor_is_validated(self):
        self.assertEqual(self.check(self.readme + "\n[Heading](#riveassetgenerator)\n"), [])
        self.assertIn("missing Markdown anchor", self.check(self.readme + "\n[Missing](#unknown)\n")[0])


if __name__ == "__main__":
    unittest.main()
