#!/usr/bin/env python3
"""One-time owner-approved removal of the aborted, unpublished 0.1.1 release."""
import os
import sys

from publish_release import (
    GitHub, COMBINED_WORKFLOW, context, trusted_caller, validate_run_identity,
    check_protection, expect, require_absent, verify_ref, unused,
)

VERSION = "0.1.1"
RELEASE_ID = 501063498
RELEASE_PATH = f"/releases/{RELEASE_ID}"
BRANCH = "heads/release/0.1.1"
DISTRIBUTION = "a9e657af31b87460020a16c9000c1be2f7294870"
ASSETS = {
    (959235673, "RELEASE.json", 2480, "sha256:329cf8a5aefc5813475d135d5ec418a8d21a80ab8536b0244d0276c2a3d3694b", "uploaded"),
    (959235733, "RELEASE.json.sha256", 79, "sha256:50fe475dac788b93bd7a229e3c46f75303373b56ca0d3a0408fab601a5e1cb96", "uploaded"),
    (959235824, "rive-catalog-swiftpm-0.1.1-linux-x86_64.zip", 22737650, "sha256:383c10fd27fa5836aa5faacba8e18d58824b02c05998c08f662b60e834d2f913", "uploaded"),
    (959235963, "rive-catalog-swiftpm-0.1.1-linux-x86_64.zip.sha256", 110, "sha256:944cbc7f92896a1b02919c0bec1f23325142b8d977b38b1883c3026119d22b5b", "uploaded"),
    (959236009, "rive-catalog-swiftpm-0.1.1-macos-aarch64.zip", 1073483, "sha256:c74aa3d33d5333bee8694c8c969d57d1b384f52fa7c52bb69aaf47dbb836501d", "uploaded"),
    (959236141, "rive-catalog-swiftpm-0.1.1-macos-aarch64.zip.sha256", 111, "sha256:33fef497c6b2704153feda0a3e598dd3a1674491feadda752a4d33bcb8292035", "uploaded"),
    (959236242, "rive-catalog-swiftpm-0.1.1-macos-x86_64.zip", 1112575, "sha256:8cad03c01d3d50f7965217c29f9ca7178130b6589f4523a773b24366ee8c8ae2", "uploaded"),
    (959236325, "rive-catalog-swiftpm-0.1.1-macos-x86_64.zip.sha256", 110, "sha256:b6beebb9a09e45b7c1e2f944882c167a08b3158a2ff3f28bc595538fa27985cc", "uploaded"),
}


def verify_draft(api):
    draft = api.json(RELEASE_PATH, missing=True)
    if draft is not None:
        expect(draft["id"] == RELEASE_ID and draft["tag_name"] == VERSION and
               draft["draft"] is True and draft["prerelease"] is False and
               draft["immutable"] is False and draft["author"]["login"] == "github-actions[bot]" and
               draft["target_commitish"] == DISTRIBUTION, "Failed draft differs from verified state")
        assets = draft["assets"]
        expect(len(assets) == len(ASSETS) and
               {(a["id"], a["name"], a["size"], a["digest"], a["state"]) for a in assets} == ASSETS,
               "Failed draft assets differ from verified state")
    expected_ids = [] if draft is None else [RELEASE_ID]
    matches = []
    for page in range(1, 101):
        releases = api.json(f"/releases?per_page=100&page={page}")
        matches.extend(r["id"] for r in releases if r["tag_name"] == VERSION)
        if len(releases) < 100:
            break
    else:
        raise ValueError("Too many releases to prove exact draft identity")
    expect(matches == expected_ids, "Unexpected release or draft for 0.1.1")
    return draft is not None


def discard(api, version, source):
    expect(version == VERSION, "This one-time cleanup applies only to 0.1.1")
    check_protection(api)
    require_absent(api, "tags/" + VERSION)
    require_absent(api, "tags/source/" + VERSION)
    # Validate both objects before the first write. Missing objects permit a
    # retry after an already-completed cleanup or a partial deletion.
    branch_exists = verify_ref(api, BRANCH, DISTRIBUTION, missing=True)
    draft_exists = verify_draft(api)
    if draft_exists:
        # Re-read immediately before deletion; never delete a published release.
        expect(verify_draft(api), "Draft disappeared during validation")
        require_absent(api, "tags/" + VERSION)
        require_absent(api, "tags/source/" + VERSION)
        api.json(RELEASE_PATH, "DELETE")
        expect(not verify_draft(api), "Failed draft was not removed")
    if branch_exists:
        expect(not verify_draft(api), "Unexpected draft before branch deletion")
        require_absent(api, "tags/" + VERSION)
        require_absent(api, "tags/source/" + VERSION)
        expect(verify_ref(api, BRANCH, DISTRIBUTION, missing=True),
               "Temporary branch disappeared during validation")
        api.json("/git/refs/" + BRANCH, "DELETE")
        require_absent(api, BRANCH)
    require_absent(api, "tags/source/" + VERSION)
    expect(not unused(api, VERSION, source), "Unexpected source tag after cleanup")
    print("Exact unpublished 0.1.1 draft and temporary branch are absent")


def main():
    expect(len(sys.argv) == 2 and sys.argv[1] == VERSION, "Expected version 0.1.1")
    source = context(os.environ)
    expect(trusted_caller(os.environ, source) == COMBINED_WORKFLOW, "Unexpected cleanup caller")
    api = GitHub(os.environ.get("GITHUB_TOKEN", ""))
    validate_run_identity(api, int(os.environ["GITHUB_RUN_ID"]), source,
                          COMBINED_WORKFLOW, "in_progress", None)
    discard(api, sys.argv[1], source)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError, TypeError) as error:
        # API adapter already bounds and sanitizes error responses.
        print(f"Cleanup refused: {error}", file=sys.stderr)
        sys.exit(1)
