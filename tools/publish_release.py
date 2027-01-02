#!/usr/bin/env python3
"""Owner-dispatched GitHub publication of a verified Actions release kit."""
import argparse
import base64
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import subprocess
import tempfile
import time
from urllib.error import HTTPError, URLError
from urllib.parse import quote, urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener

from swiftpm_distribution import HOSTS
from verify_release_kit import MAX_KIT, GIT_SHA, SHA, expect, file_digest, materialize, tree, verify

REPO = Path(__file__).resolve().parents[1]
REPOSITORY = "Alexey-Matjuk/TypeRive"
OWNER = REPOSITORY.split("/", 1)[0]
SOURCE_WORKFLOW = ".github/workflows/release-artifacts.yml"
PUBLISH_WORKFLOW = ".github/workflows/publish-release.yml"
COMBINED_WORKFLOW = ".github/workflows/build-and-publish-release.yml"
API = f"https://api.github.com/repos/{REPOSITORY}"
UPLOADS = f"https://uploads.github.com/repos/{REPOSITORY}"
VERSION = re.compile(r"(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)", re.ASCII)
BOT = {"name": "github-actions[bot]", "email": "41898282+github-actions[bot]@users.noreply.github.com"}


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        # Authorization must never follow an artifact-storage redirect.
        return None


class GitHub:
    def __init__(self, token):
        expect(token, "Missing job GITHUB_TOKEN")
        self.token = token
        self.opener = build_opener(NoRedirect())

    def request(self, url, method="GET", data=None, content_type="application/json", authenticated=True):
        headers = {"Accept": "application/vnd.github+json", "User-Agent": "TypeRive-release"}
        if authenticated:
            expect(urlsplit(url).scheme == "https" and urlsplit(url).netloc in ("api.github.com", "uploads.github.com"), "Invalid API host")
            headers.update({"Authorization": "Bearer " + self.token, "X-GitHub-Api-Version": "2022-11-28"})
        if data is not None:
            headers["Content-Type"] = content_type
        request = Request(url, headers=headers, data=data, method=method)
        try:
            return self.opener.open(request, timeout=120)
        except HTTPError as response:
            return response
        except URLError:
            # Do not print a signed storage URL or HTTP request headers.
            raise ValueError("GitHub request failed") from None

    @staticmethod
    def error_detail(response):
        # Only report bounded, recognized API messages. Never echo arbitrary
        # response bodies, request headers, signed URLs, or credentials.
        content = response.read(4097)
        if len(content) > 4096:
            return ""
        try:
            message = json.loads(content).get("message", "")
        except (ValueError, AttributeError):
            return ""
        if not isinstance(message, str):
            return ""
        if "workflow" in message.casefold() and "permission" in message.casefold():
            return " (GitHub requires Workflows permission)"
        if message in ("Resource not accessible by integration", "Reference already exists",
                       "Validation Failed", "Not Found"):
            return f" ({message})"
        return ""

    def json(self, path, method="GET", payload=None, *, missing=False, upload=None):
        url = (UPLOADS if upload is not None else API) + path
        data = upload.read_bytes() if upload is not None else (json.dumps(payload).encode() if payload is not None else None)
        content_type = "application/octet-stream" if upload is not None else "application/json"
        with self.request(url, method, data, content_type) as response:
            if missing and response.code == 404:
                return None
            if not 200 <= response.code < 300:
                raise ValueError(f"GitHub API {method} {path}: HTTP {response.code}" + self.error_detail(response))
            content = response.read(16 * 1024 * 1024 + 1)
            expect(len(content) <= 16 * 1024 * 1024, "Oversized GitHub response")
            if response.code == 204:
                expect(not content, "Unexpected body for HTTP 204")
                return None
            return json.loads(content)

    def download(self, artifact, destination):
        path = f"/actions/artifacts/{artifact['id']}/zip"
        with self.request(API + path) as response:
            expect(response.code == 302, f"Artifact download: HTTP {response.code}")
            url = response.headers.get("Location", "")
        for _ in range(4):
            parsed = urlsplit(url)
            expect(parsed.scheme == "https" and parsed.hostname and not parsed.username and not parsed.password,
                   "Unsafe artifact storage URL")
            with self.request(url, authenticated=False) as response:
                if response.code in (301, 302, 303, 307, 308):
                    url = response.headers.get("Location", "")
                    continue
                expect(response.code == 200, f"Artifact storage download: HTTP {response.code}")
                actual = hashlib.sha256()
                total = 0
                with destination.open("xb") as stream:
                    for chunk in iter(lambda: response.read(1024 * 1024), b""):
                        total += len(chunk)
                        expect(total <= MAX_KIT, "Downloaded release kit exceeds size limit")
                        actual.update(chunk)
                        stream.write(chunk)
                expect(total > 0 and "sha256:" + actual.hexdigest() == artifact["digest"],
                       "Downloaded artifact digest mismatch")
                return
        raise ValueError("Too many artifact redirects")


def validate_inputs(version, run_id, source):
    expect(VERSION.fullmatch(version), "Use a stable semantic version, e.g. 0.1.1")
    expect(re.fullmatch(r"[1-9][0-9]{0,18}", run_id), "Use an exact successful release-artifacts run ID")
    expect(GIT_SHA.fullmatch(source), "Use the exact 40-character source SHA")
    return int(run_id)


def context(env):
    expect(env.get("GITHUB_ACTIONS") == "true" and env.get("GITHUB_EVENT_NAME") == "workflow_dispatch" and
           env.get("GITHUB_REPOSITORY") == REPOSITORY and env.get("GITHUB_REF") == "refs/heads/main" and
           env.get("GITHUB_REF_PROTECTED") == "true" and
           env.get("GITHUB_ACTOR", "").casefold() == OWNER.casefold() and
           env.get("GITHUB_TRIGGERING_ACTOR", "").casefold() == OWNER.casefold(),
           "Only the repository owner may dispatch this workflow from protected main")
    head = env.get("GITHUB_SHA", "")
    expect(GIT_SHA.fullmatch(head), "Missing trusted workflow checkout SHA")
    return head


def trusted_caller(env, head):
    # For workflow_call, GitHub's context belongs to the top-level caller.
    # Local reusable workflows are selected from that same reviewed commit.
    expect(env.get("GITHUB_WORKFLOW_SHA") == head, "Workflow SHA differs from reviewed checkout")
    for path in (PUBLISH_WORKFLOW, COMBINED_WORKFLOW):
        if env.get("GITHUB_WORKFLOW_REF") == f"{REPOSITORY}/{path}@refs/heads/main":
            return path
    raise ValueError("Unexpected release workflow caller")


def same_run_artifact(env, caller, head, run_id, source, artifact_id, artifact_digest):
    if caller == PUBLISH_WORKFLOW:
        expect(not artifact_id and not artifact_digest, "Same-run artifact inputs are private to the combined workflow")
        return None
    expect(caller == COMBINED_WORKFLOW and env.get("GITHUB_RUN_ID") == str(run_id) and source == head,
           "Combined publication requires this exact run and source SHA")
    expect(re.fullmatch(r"[1-9][0-9]{0,18}", artifact_id) and SHA.fullmatch(artifact_digest),
           "Combined publication requires the assembly artifact ID and SHA-256 output")
    return int(artifact_id), "sha256:" + artifact_digest


def git(*args):
    return subprocess.check_output(["git", "-C", str(REPO), *args]).decode().strip()


def validate_run_identity(api, run_id, source, workflow_path, status, conclusion):
    repo = api.json("")
    expect(repo["full_name"] == REPOSITORY and repo["default_branch"] == "main" and repo["private"] is False,
           "Wrong public repository")
    workflow = api.json(f"/actions/workflows/{Path(workflow_path).name}")
    expect(workflow["path"] == workflow_path, "Wrong release workflow")
    run = api.json(f"/actions/runs/{run_id}")
    expect(run["id"] == run_id and run["workflow_id"] == workflow["id"] and run["path"] == workflow_path and
           run["event"] == "workflow_dispatch" and run["head_branch"] == "main" and
           run["head_sha"] == source and run["status"] == status and run["conclusion"] == conclusion and
           all(run[key]["id"] == repo["id"] and run[key]["full_name"] == REPOSITORY
               for key in ("repository", "head_repository")), "Run does not match the approved release workflow and source")
    if workflow_path == COMBINED_WORKFLOW:
        expect(all(run[key]["login"].casefold() == OWNER.casefold() for key in ("actor", "triggering_actor")),
               "Combined run must have been dispatched by the repository owner")
    return repo


def validate_artifact(artifact, repo, run_id, source, version):
    expect(artifact["name"] == f"release-kit-{version}" and type(artifact["id"]) is int and artifact["id"] > 0,
           "Invalid release kit identity")
    expect(artifact["expired"] is False and
           datetime.fromisoformat(artifact["expires_at"].replace("Z", "+00:00")) > datetime.now(timezone.utc) and
           0 < artifact["size_in_bytes"] <= MAX_KIT and
           re.fullmatch(r"sha256:[0-9a-f]{64}", artifact["digest"]), "Expired, oversized or invalid artifact digest")
    origin = artifact["workflow_run"]
    expect(origin["id"] == run_id and origin["repository_id"] == repo["id"] and
           origin["head_repository_id"] == repo["id"] and origin["head_branch"] == "main" and
           origin["head_sha"] == source, "Artifact does not belong to the approved run")


def validate_run(api, run_id, source, version, *, workflow_path=SOURCE_WORKFLOW):
    # GitHub recovery defaults to Build only; Maven also accepts a completed combined run.
    expect(workflow_path in (SOURCE_WORKFLOW, COMBINED_WORKFLOW), "Not a release build run")
    repo = validate_run_identity(api, run_id, source, workflow_path, "completed", "success")
    return validated_run_artifact(api, repo, run_id, source, version)


def validated_run_artifact(api, repo, run_id, source, version):
    artifacts = api.json(f"/actions/runs/{run_id}/artifacts?per_page=100")
    expect(artifacts["total_count"] == len(artifacts["artifacts"]), "Unexpected paginated release artifacts")
    matches = [a for a in artifacts["artifacts"] if a["name"] == f"release-kit-{version}"]
    expect(len(matches) == 1, "Expected exactly one matching release kit")
    artifact = matches[0]
    validate_artifact(artifact, repo, run_id, source, version)
    exact = api.json(f"/actions/artifacts/{artifact['id']}")
    expect(all(exact[key] == artifact[key] for key in ("id", "name", "digest", "size_in_bytes", "expired", "workflow_run")),
           "Artifact metadata changed")
    return artifact


def validate_combined_run(api, run_id, source, version, artifact_id, artifact_digest):
    # This run cannot be completed yet: its successful Build dependency has
    # already uploaded the immutable v4 artifact, and Publish is its next job.
    repo = validate_run_identity(api, run_id, source, COMBINED_WORKFLOW, "in_progress", None)
    artifact = api.json(f"/actions/artifacts/{artifact_id}")
    validate_artifact(artifact, repo, run_id, source, version)
    expect(artifact["id"] == artifact_id and artifact["digest"] == artifact_digest,
           "Artifact ID or digest differs from successful Build output")
    return artifact


def check_protection(api):
    expect(api.json("/branches/main")["protected"] is True, "main is not protected")
    for rule in api.json("/rulesets?per_page=100"):
        if rule.get("target") != "tag" or rule.get("enforcement") != "active":
            continue
        full = api.json(f"/rulesets/{rule['id']}")
        names = full.get("conditions", {}).get("ref_name", {})
        if (full.get("target") == "tag" and full.get("enforcement") == "active" and
                names.get("include") == ["refs/tags/source/*"] and not names.get("exclude") and
                {"update", "deletion"} <= {r["type"] for r in full.get("rules", [])}):
            return
    raise ValueError("Source release tags must be protected against updates and deletions")


def ref_path(ref):
    return "/git/ref/" + quote(ref, safe="/")


def verify_ref(api, ref, sha, *, missing=False):
    current = api.json(ref_path(ref), missing=missing)
    if current is None and missing:
        return False
    expect(current["ref"] == "refs/" + ref and current["object"]["type"] == "commit" and
           current["object"]["sha"] == sha, f"Wrong ref target: {ref}")
    return True


def require_absent(api, ref):
    expect(api.json(ref_path(ref), missing=True) is None, f"Ref already exists: {ref}")


def unused(api, version, source):
    # A protected source tag alone is safe to reuse only for the exact
    # verified source. Never replace it or accept an annotated tag.
    source_exists = verify_ref(api, "tags/source/" + version, source, missing=True)
    for ref in ("tags/" + version, "heads/release/" + version):
        require_absent(api, ref)
    # Unlike the by-tag endpoint, the authenticated list also catches drafts.
    for page in range(1, 101):
        releases = api.json(f"/releases?per_page=100&page={page}")
        expect(not any(r["tag_name"] == version for r in releases), f"Release/draft already exists: {version}")
        if len(releases) < 100:
            return source_exists
    raise ValueError("Too many releases to prove version is unused")


def gh_preflight():
    # GHSA-8xvp-7hj6-mcj9 fixed authorization leakage in these commands.
    env = {k: v for k, v in os.environ.items() if k not in ("GH_TOKEN", "GITHUB_TOKEN", "GH_ENTERPRISE_TOKEN", "GITHUB_ENTERPRISE_TOKEN")}
    output = subprocess.check_output(["gh", "--version"], text=True, env=env, timeout=20)
    match = re.search(r"^gh version (\d+)\.(\d+)\.(\d+)(?:\s|$)", output)
    expect(match and tuple(map(int, match.groups())) >= (2, 93, 0), "GitHub CLI 2.93.0 or newer is required")
    for command in ("verify", "verify-asset"):
        subprocess.run(["gh", "release", command, "--help"], check=True, stdout=subprocess.DEVNULL, env=env, timeout=20)


def create_distribution_commit(api, package, version):
    entries = []
    for name in sorted(tree(package)):
        content = (package / name).read_bytes()
        expected = hashlib.sha1(f"blob {len(content)}\0".encode() + content).hexdigest()
        blob = api.json("/git/blobs", "POST", {"encoding": "base64", "content": base64.b64encode(content).decode()})
        expect(blob["sha"] == expected, f"Git blob mismatch: {name}")
        entries.append({"path": name, "mode": "100644", "type": "blob", "sha": expected})
    result = api.json("/git/trees", "POST", {"tree": entries})
    tree_sha = result["sha"]
    expect(GIT_SHA.fullmatch(tree_sha), "Invalid Git distribution tree")
    actual = api.json(f"/git/trees/{tree_sha}?recursive=1")
    directories = {str(parent) for entry in entries for parent in PurePosixPath(entry["path"]).parents} - {"."}
    expect(actual["sha"] == tree_sha and actual["truncated"] is False and
           len(actual["tree"]) == len(entries) + len(directories) and
           {e["path"] for e in actual["tree"] if e["type"] == "tree" and e["mode"] == "040000"} == directories and
           all(e["type"] in ("tree", "blob") for e in actual["tree"]) and
           [{k: e[k] for k in ("path", "mode", "type", "sha")} for e in sorted(actual["tree"], key=lambda x: x["path"]) if e["type"] == "blob"] == entries,
           "Git distribution tree does not match verified package")
    commit = api.json("/git/commits", "POST", {"message": f"SwiftPM binary distribution {version}",
                      "tree": tree_sha, "parents": [], "author": BOT, "committer": BOT})
    sha = commit["sha"]
    expect(GIT_SHA.fullmatch(sha), "Invalid Git distribution commit")
    current = api.json(f"/git/commits/{sha}")
    expect(current["sha"] == sha and current["tree"]["sha"] == tree_sha and current["parents"] == [],
           "Distribution commit must be the exact parentless package tree")
    return sha


def asset_names(version):
    names = {"RELEASE.json", "RELEASE.json.sha256"}
    for host in HOSTS:
        name = f"rive-catalog-swiftpm-{version}-{host}.zip"
        names.update((name, name + ".sha256"))
    return names


def asset_facts(directory, version):
    expect(tree(directory) == asset_names(version), "Unexpected release assets")
    return {name: ("sha256:" + file_digest(directory / name), (directory / name).stat().st_size)
            for name in sorted(asset_names(version))}


def verify_assets(api, release_id, expected):
    found = api.json(f"/releases/{release_id}/assets?per_page=100")
    expect(len(found) == len(expected) and {x["name"] for x in found} == set(expected), "Unexpected release asset inventory")
    for item in found:
        expect(item["state"] == "uploaded" and (item["digest"], item["size"]) == expected[item["name"]],
               f"Uploaded asset digest differs: {item['name']}")


def verify_release(api, release_id, version, distribution, *, draft):
    release = api.json(f"/releases/{release_id}")
    expect(release["id"] == release_id and release["tag_name"] == version and
           release["target_commitish"] == distribution and release["prerelease"] is False and
           release["draft"] is draft, "Wrong release target or state")
    if not draft:
        expect(release["immutable"] is True, "Release is published but not immutable; inspect it, do not overwrite")
    return release


def publish(api, root, version, source, run_id):
    expected = asset_facts(root / "assets", version)
    branch, source_tag, stable_tag = "heads/release/" + version, "tags/source/" + version, "tags/" + version
    # The caller has verified the entire kit and approved source. Protect
    # that source as the first mutation, before any draft or release branch.
    if not unused(api, version, source):
        try:
            api.json("/git/refs", "POST", {"ref": "refs/" + source_tag, "sha": source})
        except ValueError as error:
            raise ValueError(f"Cannot create {source_tag} at {source}: {error}. "
                             "No release branch or draft was created by this run. "
                             "For an older source with changed workflows, the owner must create "
                             "this exact lightweight tag with Workflows-capable authorization.") from None
    verify_ref(api, source_tag, source)
    print(f"Verified source/{version} tag at {source}", flush=True)
    distribution = create_distribution_commit(api, root / "package", version)
    # The temporary branch makes the parentless commit reachable without
    # exposing a stable SemVer tag before every release asset is public.
    expect(unused(api, version, source), "Source tag disappeared before release branch creation")
    api.json("/git/refs", "POST", {"ref": "refs/" + branch, "sha": distribution})
    verify_ref(api, branch, distribution)
    print(f"Temporary release/{version} branch at {distribution}", flush=True)
    release = api.json("/releases", "POST", {"tag_name": version, "target_commitish": distribution,
                       "name": version, "draft": True, "prerelease": False,
                       "body": f"Verified SwiftPM binary distribution.\n\nSource: `{source}`\nBuild: https://github.com/{REPOSITORY}/actions/runs/{run_id}\n"})
    release_id = release["id"]
    expect(type(release_id) is int and release_id > 0, "Invalid draft release identifier")
    verify_release(api, release_id, version, distribution, draft=True)
    require_absent(api, stable_tag)
    print(f"Draft release {release_id}; uploading {len(expected)} verified assets", flush=True)
    for name, (digest, size) in expected.items():
        uploaded = api.json(f"/releases/{release_id}/assets?name={quote(name, safe='')}", "POST", upload=root / "assets" / name)
        expect(uploaded["name"] == name and uploaded["state"] == "uploaded" and
               (uploaded["digest"], uploaded["size"]) == (digest, size), f"Uploaded asset mismatch: {name}")
    verify_assets(api, release_id, expected)
    verify_release(api, release_id, version, distribution, draft=True)
    verify_ref(api, branch, distribution)
    require_absent(api, stable_tag)
    verify_ref(api, source_tag, source)
    print("All assets and source ref verified; publishing once (GitHub creates stable tag)", flush=True)
    api.json(f"/releases/{release_id}", "PATCH", {"draft": False})
    verify_release(api, release_id, version, distribution, draft=False)
    verify_assets(api, release_id, expected)
    verify_ref(api, source_tag, source)
    verify_ref(api, stable_tag, distribution)
    print(f"Immutable release published: https://github.com/{REPOSITORY}/releases/tag/{version}", flush=True)
    # Never remove another branch or an existing commit's reference. The
    # published immutable tag now keeps the exact thin commit reachable.
    verify_ref(api, branch, distribution)
    api.json("/git/refs/" + quote(branch, safe="/"), "DELETE")
    require_absent(api, branch)
    print(f"Removed temporary release/{version} branch", flush=True)
    return distribution, release_id


def verify_attestation(api, version, source, distribution, release_id):
    verify_release(api, release_id, version, distribution, draft=False)
    verify_ref(api, "tags/source/" + version, source)
    verify_ref(api, "tags/" + version, distribution)
    with tempfile.TemporaryDirectory(prefix="rive-release-attestation-") as temp:
        directory = Path(temp)
        # A separate read-only job downloads the already immutable public
        # assets. The publishing write token never runs these commands.
        def gh(*args, **kwargs):
            return subprocess.run(["gh", "release", *args, "--repo", REPOSITORY], timeout=120, **kwargs)
        gh("download", version, "--dir", str(directory), check=True)
        verify_assets(api, release_id, asset_facts(directory, version))
        record = json.loads((directory / "RELEASE.json").read_bytes())
        expect(record["sourceCommit"] == source and record["version"] == version, "Published release provenance differs")
        # Attestations can arrive shortly after the release becomes immutable.
        for attempt in range(3):
            if gh("verify", version).returncode == 0:
                break
            if attempt == 2:
                raise ValueError("Published immutable release attestation not verified; inspect release")
            time.sleep(10)
        for name in sorted(asset_names(version)):
            gh("verify-asset", version, str(directory / name), check=True)
    print("Signed release and all asset attestations verified")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    create = sub.add_parser("publish")
    create.add_argument("--run-id", required=True)
    create.add_argument("--artifact-id", default="")
    create.add_argument("--artifact-digest", default="")
    attest = sub.add_parser("verify-attestation")
    attest.add_argument("--distribution", required=True)
    attest.add_argument("--release-id", required=True)
    for p in (create, attest):
        p.add_argument("--version", required=True)
        p.add_argument("--source", required=True)
    args = parser.parse_args()
    head = context(os.environ)
    caller = trusted_caller(os.environ, head)
    expect(git("rev-parse", "HEAD^{commit}") == head, "Wrong trusted workflow checkout")
    expect(VERSION.fullmatch(args.version) and GIT_SHA.fullmatch(args.source), "Invalid version or source SHA")
    if caller == COMBINED_WORKFLOW:
        expect(args.source == head, "Combined publication requires the exact workflow source SHA")
    git("merge-base", "--is-ancestor", args.source, head)
    gh_preflight()
    api = GitHub(os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN"))
    if args.command == "verify-attestation":
        expect(GIT_SHA.fullmatch(args.distribution) and re.fullmatch(r"[1-9][0-9]{0,18}", args.release_id), "Invalid published release identity")
        verify_attestation(api, args.version, args.source, args.distribution, int(args.release_id))
        return
    run_id = validate_inputs(args.version, args.run_id, args.source)
    same_run = same_run_artifact(os.environ, caller, head, run_id, args.source, args.artifact_id, args.artifact_digest)
    check_protection(api)
    expect(api.json("/releases/latest")["immutable"] is True, "Previous release is not immutable; check repository settings")
    unused(api, args.version, args.source)
    artifact = (validate_combined_run(api, run_id, args.source, args.version, *same_run) if same_run else
                validate_run(api, run_id, args.source, args.version))
    with tempfile.TemporaryDirectory(prefix="rive-release-publish-") as temp:
        archive = Path(temp) / "release-kit.zip"
        api.download(artifact, archive)
        with materialize(archive, artifact["digest"]) as root:
            verify(root, REPO, args.source, args.version)
            distribution, release_id = publish(api, root, args.version, args.source, run_id)
    with Path(os.environ["GITHUB_OUTPUT"]).open("a") as summary:
        summary.write(f"distribution={distribution}\nrelease_id={release_id}\n")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError, TypeError, OSError, subprocess.CalledProcessError) as error:
        # No mutation is retried or rolled back. A partial draft/tag must be
        # inspected by the owner before any further release action.
        raise SystemExit(f"Publication stopped: {error}") from None
