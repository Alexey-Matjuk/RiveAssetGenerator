#!/usr/bin/env python3
"""Check tracked Markdown paths and headings, plus generated release README links."""
from functools import lru_cache
from html import unescape
from pathlib import Path, PurePosixPath
import re
import subprocess
import unicodedata
from urllib.parse import unquote, urlsplit

from ci_change_scope import doc_path

LINK = re.compile(r"\]\(\s*(?:<([^>\n]+)>|([^\s)]+))")
FENCE = re.compile(r"^ {0,3}(`{3,}|~{3,})")
ATX = re.compile(r"^ {0,3}#{1,6}[ \t]+(.+?)\s*$")
SETEXT = re.compile(r"^ {0,3}(?:=+|-+)\s*$")
ANCHOR = re.compile(r'<a\b[^>]*\b(?:id|name)\s*=\s*["\']([^"\']+)["\']', re.I)
CODE_SPAN = re.compile(r"(`+).*?\1")


def prose_lines(markdown):
    fence = None
    # Comments can contain HTML anchors or commented-out links, not visible targets.
    markdown = re.sub(r"<!--.*?-->", lambda m: "\n" * m[0].count("\n"), markdown, flags=re.S)
    for number, line in enumerate(markdown.splitlines(), 1):
        marker = FENCE.match(line)
        if marker:
            text = marker.group(1)
            if fence is None:
                fence = text
            elif text[0] == fence[0] and len(text) >= len(fence) and not line[marker.end():].strip():
                fence = None
            continue
        if fence is None:
            yield number, line


def links(markdown):
    for number, line in prose_lines(markdown):
        for match in LINK.finditer(CODE_SPAN.sub("", line)):
            yield number, next(value for value in match.groups() if value is not None)


def heading_slug(title):
    # GitHub's ordinary Markdown heading rules: strip formatting/punctuation,
    # lowercase and hyphenate spaces. Preserve literal underscores in identifiers.
    title = re.sub(r"\[([^]]+)\]\([^)]*\)", r"\1", title)
    title = re.sub(r"<[^>]+>", "", title)
    title = re.sub(r"(?<!\w)(_+)(?=\S)(.+?)(?<=\S)\1(?!\w)", r"\2", title)
    title = unescape(title).strip().lower()
    return "".join("-" if char == " " else char for char in title
                   if char in " _-" or unicodedata.category(char)[0] in "LMN")


def anchors(markdown):
    headings, explicit = set(), set()
    previous, previous_number = "", 0
    for number, line in prose_lines(markdown):
        explicit.update(ANCHOR.findall(CODE_SPAN.sub("", line)))
        title = None
        if match := ATX.match(line):
            title = re.sub(r"[ \t]+#+\s*$", "", match[1])
        elif (SETEXT.fullmatch(line) and previous.strip() and number == previous_number + 1
              and not previous.startswith(("    ", "\t"))
              and not re.match(r"^\s*(?:[#>|]|[-*+]\s|\d+\.\s)", previous)):
            title = previous
        if title is not None:
            base = heading_slug(title)
            slug, suffix = base, 1
            while slug in headings:
                slug = f"{base}-{suffix}"
                suffix += 1
            if slug:
                headings.add(slug)
            previous = ""
        else:
            previous = line
        previous_number = number
    return headings | explicit


def check(repo):
    repo = repo.resolve()
    tracked = set(subprocess.check_output(
        ["git", "-C", str(repo), "ls-files", "-z"]).decode().split("\0")) - {""}
    errors = []

    @lru_cache(maxsize=None)
    def read_markdown(name):
        path = repo / name
        if path.is_symlink() or not path.is_file() or not path.resolve().is_relative_to(repo):
            raise ValueError(f"{name}: expected a regular Markdown file")
        return path.read_text(encoding="utf-8")

    for name in sorted(filter(doc_path, tracked)):
        try:
            markdown = read_markdown(name)
        except (ValueError, OSError) as error:
            errors.append(str(error))
            continue
        doc = repo / name
        for line_number, link in links(markdown):
            url = urlsplit(link)
            if url.scheme or url.netloc or not (url.path or url.fragment):
                continue
            raw_target = doc.parent / unquote(url.path) if url.path else doc
            target = raw_target.resolve()
            location = f"{name}:{line_number}"
            if not target.is_relative_to(repo):
                errors.append(f"{location}: link escapes repository: {link}")
                continue
            relative = target.relative_to(repo).as_posix()
            if relative not in tracked and not any(
                    item.startswith(relative + "/") for item in tracked):
                errors.append(f"{location}: missing tracked link target: {link}")
            elif url.fragment and target.suffix.lower() == ".md":
                try:
                    if relative not in tracked or raw_target.is_symlink() or unquote(url.fragment) not in anchors(read_markdown(relative)):
                        errors.append(f"{location}: missing Markdown anchor: {link}")
                except (ValueError, OSError):
                    errors.append(f"{location}: invalid Markdown anchor target: {link}")
    return errors


def check_release_readme(markdown, repo_url, source_sha, package_files, read_source):
    """Validate local package files and this repository's immutable source links.

    read_source(path) reads the exact approved Git source commit, not the working
    tree or a network URL. Unrelated external links are outside this offline check.
    """
    source_root = urlsplit(repo_url)
    errors = []
    for number, link in links(markdown):
        url = urlsplit(link)
        location = f"Generated README.md:{number}"
        if not url.scheme and not url.netloc:
            if not url.path and not url.fragment:
                continue
            path = PurePosixPath(unquote(url.path) or "README.md")
            if path.is_absolute() or ".." in path.parts or path.as_posix() not in package_files:
                errors.append(f"{location}: missing package link target: {link}")
            elif url.fragment and path == PurePosixPath("README.md") and unquote(url.fragment) not in anchors(markdown):
                errors.append(f"{location}: missing Markdown anchor: {link}")
            continue
        root = source_root.path.rstrip("/") + "/"
        if url.netloc != source_root.netloc or not url.path.startswith(root):
            continue
        parts = unquote(url.path[len(root):]).split("/")
        if url.scheme != source_root.scheme or len(parts) < 2 or parts[1] != source_sha:
            errors.append(f"{location}: source link is not pinned to the reviewed commit: {link}")
            continue
        if parts == ["tree", source_sha] and not url.fragment:
            continue
        if len(parts) < 3 or parts[0] != "blob" or any(part in ("", ".", "..") for part in parts[2:]):
            errors.append(f"{location}: invalid pinned source link: {link}")
            continue
        relative = "/".join(parts[2:])
        try:
            content = read_source(relative)
            if url.fragment and relative.lower().endswith(".md") and unquote(url.fragment) not in anchors(content.decode("utf-8")):
                errors.append(f"{location}: missing Markdown anchor: {link}")
        except (KeyError, ValueError, OSError, subprocess.SubprocessError):
            errors.append(f"{location}: missing or invalid pinned source link target: {link}")
    return errors


if __name__ == "__main__":
    errors = check(Path(__file__).resolve().parents[1])
    if errors:
        raise SystemExit("\n".join(errors))
    print("Tracked README/docs relative links and Markdown anchors: PASS")
