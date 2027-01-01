#!/usr/bin/env python3
"""Reuse only the complete CI result of the exact merged release PR."""
import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import re
import subprocess
import zipfile

REPOSITORY = "Alexey-Matjuk/RiveAssetGenerator"
WORKFLOW = ".github/workflows/native-metadata.yml"
PROOF_FILE = "release-ci-proof.json"
SCHEMA = 1
LIMIT = 64 * 1024
SHA = re.compile(r"[0-9a-f]{40}")
ID = re.compile(r"[1-9][0-9]*", re.ASCII)
JOBS = frozenset({
    "Change scope and documentation",
    "01 Apple · Swift and iOS UI / Validate",
    "02 Apple · Release host and Gradle / Validate",
    "03 Linux · Swift and SwiftPM / Validate",
    "04 Linux · Release host and Android / Validate",
    "CI",
})


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def valid_sha(value):
    return isinstance(value, str) and SHA.fullmatch(value) is not None and value != "0" * 40


def positive_id(value):
    return type(value) is int and value > 0


def release_ref(value):
    return isinstance(value, str) and value.startswith("release/") and len(value) > len("release/")


def git(repo, *args):
    return subprocess.check_output(["git", "-C", str(repo), *args],
                                   stderr=subprocess.DEVNULL, timeout=10, text=True).strip()


def tree(repo, commit):
    require(valid_sha(commit), "invalid commit")
    result = git(repo, "rev-parse", f"{commit}^{{tree}}")
    require(valid_sha(result), "invalid Git tree")
    return result


def artifact_name(run_id, attempt):
    return f"release-ci-proof-{run_id}-{attempt}"


def record(repo, event, env):
    """Called only after the independent full CI gate has succeeded."""
    pr = event["pull_request"]
    head, base = pr["head"], pr["base"]
    require(env["GITHUB_REPOSITORY"] == REPOSITORY and
            env["GITHUB_EVENT_NAME"] == "pull_request" and
            pr["number"] == event["number"] and positive_id(pr["number"]) and
            base["ref"] == "main" and release_ref(head["ref"]) and
            base["repo"]["full_name"] == head["repo"]["full_name"] == REPOSITORY,
            "not a same-repository release PR into main")
    merge = git(repo, "rev-parse", "HEAD")
    require(merge == env["GITHUB_SHA"] and valid_sha(merge) and
            valid_sha(base["sha"]) and valid_sha(head["sha"]) and
            git(repo, "rev-list", "--parents", "-n", "1", merge).split()
            == [merge, base["sha"], head["sha"]],
            "checkout is not the exact prospective release merge")
    require(ID.fullmatch(env["GITHUB_RUN_ID"]) and ID.fullmatch(env["GITHUB_RUN_ATTEMPT"]),
            "invalid Actions run identity")
    return {
        "schema": SCHEMA, "repository": REPOSITORY, "workflow": WORKFLOW,
        "pull_request": pr["number"], "head_ref": head["ref"], "base_ref": "main",
        "base_sha": base["sha"], "head_sha": head["sha"], "merge_sha": merge,
        "tree": tree(repo, merge), "run_id": int(env["GITHUB_RUN_ID"]),
        "run_attempt": int(env["GITHUB_RUN_ATTEMPT"]), "scope": "full",
    }


class GitHub:
    """Read-only GitHub CLI calls with bounded waits, no logged response bodies."""
    def raw(self, path):
        return subprocess.check_output(
            ["gh", "api", "--hostname", "github.com", "--method", "GET",
             "-H", "X-GitHub-Api-Version: 2022-11-28", f"repos/{REPOSITORY}{path}"],
            stderr=subprocess.DEVNULL, timeout=15,
        )

    def json(self, path):
        return json.loads(self.raw(path))

    def proof(self, artifact):
        data = self.raw(f"/actions/artifacts/{artifact['id']}/zip")
        require(0 < len(data) <= LIMIT and
                "sha256:" + hashlib.sha256(data).hexdigest() == artifact["digest"],
                "proof archive digest or size mismatch")
        return decode_proof(data)


def decode_proof(data):
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        info = archive.infolist()
        require(len(info) == 1 and info[0].filename == PROOF_FILE and
                0 < info[0].file_size <= LIMIT, "unexpected proof archive contents")
        return json.loads(archive.read(info[0]))


def is_release_merge(pr, after):
    return (pr["merged"] is True and pr["merge_commit_sha"] == after and
            positive_id(pr["number"]) and pr["base"]["ref"] == "main" and
            release_ref(pr["head"]["ref"]) and valid_sha(pr["head"]["sha"]) and
            pr["head"]["repo"]["full_name"] == pr["base"]["repo"]["full_name"] == REPOSITORY)


def run_matches(run, pr, workflow_id):
    return (positive_id(run["id"]) and positive_id(run["run_attempt"]) and
            run["workflow_id"] == workflow_id and run["path"] == WORKFLOW and
            run["event"] == "pull_request" and run["status"] == "completed" and
            run["conclusion"] == "success" and run["head_sha"] == pr["head"]["sha"] and
            run["head_branch"] == pr["head"]["ref"] and
            run["repository"]["full_name"] == run["head_repository"]["full_name"] == REPOSITORY)


def artifact_matches(artifact, run):
    source = artifact["workflow_run"]
    return (artifact["name"] == artifact_name(run["id"], run["run_attempt"]) and
            artifact["expired"] is False and positive_id(artifact["id"]) and
            type(artifact["size_in_bytes"]) is int and 0 < artifact["size_in_bytes"] <= LIMIT and
            re.fullmatch(r"sha256:[0-9a-f]{64}", artifact["digest"]) is not None and
            source["id"] == run["id"] and source["head_sha"] == run["head_sha"] and
            source["head_branch"] == run["head_branch"] and
            source["repository_id"] == run["repository"]["id"] and
            source["head_repository_id"] == run["head_repository"]["id"])


def jobs_passed(jobs, run):
    return (isinstance(jobs, list) and len(jobs) == len(JOBS) and
            {job["name"] for job in jobs} == JOBS and
            all(job["status"] == "completed" and job["conclusion"] == "success" and
                job["head_sha"] == run["head_sha"] for job in jobs))


def proof_matches(proof, run, pr, before, expected_tree):
    # The actual tested merge commit can have a different SHA from the final
    # commit (merge/squash/rebase). Its complete Git tree must be identical,
    # including CI code, submodule pointers, file modes and every source file.
    expected = {
        "schema": SCHEMA, "repository": REPOSITORY, "workflow": WORKFLOW,
        "pull_request": pr["number"], "head_ref": pr["head"]["ref"], "base_ref": "main",
        "base_sha": before, "head_sha": pr["head"]["sha"],
        "tree": expected_tree, "run_id": run["id"], "run_attempt": run["run_attempt"],
        "scope": "full",
    }
    return (isinstance(proof, dict) and valid_sha(proof.get("merge_sha")) and
            {key: value for key, value in proof.items() if key != "merge_sha"} == expected)


def verify(repo, event, env, api):
    """Return a prior run ID only if all independent evidence matches."""
    before, after = event["before"], event["after"]
    require(env["GITHUB_REPOSITORY"] == REPOSITORY and env["GITHUB_EVENT_NAME"] == "push" and
            env["GITHUB_REF"] == event["ref"] == "refs/heads/main" and event["forced"] is False and
            valid_sha(before) and valid_sha(after) and git(repo, "rev-parse", "HEAD") == after == env["GITHUB_SHA"],
            "not an exact non-forced push to main")
    # A shallow checkout suffices for the tree; require proven ancestry too.
    git(repo, "merge-base", "--is-ancestor", before, after)
    expected_tree = tree(repo, after)
    associated = api.json(f"/commits/{after}/pulls?per_page=20")
    require(isinstance(associated, list) and len(associated) == 1 and positive_id(associated[0]["number"]),
            "no unique associated merged PR")
    pr = api.json(f"/pulls/{associated[0]['number']}")
    require(is_release_merge(pr, after), "push is not a merged same-repository release PR")
    workflow = api.json(f"/actions/workflows/{Path(WORKFLOW).name}")
    require(workflow["path"] == WORKFLOW and positive_id(workflow["id"]), "unexpected CI workflow")
    runs = api.json(f"/actions/workflows/{workflow['id']}/runs?event=pull_request"
                    f"&status=success&head_sha={pr['head']['sha']}&per_page=10")["workflow_runs"]
    for run in runs:
        if not run_matches(run, pr, workflow["id"]):
            continue
        run_id = run["id"]
        artifacts = api.json(f"/actions/runs/{run_id}/artifacts?per_page=100")["artifacts"]
        matches = [a for a in artifacts if a["name"] == artifact_name(run_id, run["run_attempt"])]
        if len(matches) != 1 or not artifact_matches(matches[0], run):
            continue
        if not proof_matches(api.proof(matches[0]), run, pr, before, expected_tree):
            continue
        jobs = api.json(f"/actions/runs/{run_id}/jobs?filter=latest&per_page=100")["jobs"]
        if jobs_passed(jobs, run):
            return run_id
    raise ValueError("no successful full release CI proof for this tree and base")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("record", "verify"))
    parser.add_argument("--repo", default=".")
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    # Fail closed without failing CI for an unavailable proof. No API response,
    # exception detail or token is printed to a GitHub workflow command.
    try:
        event = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text())
        if args.mode == "record":
            require(args.output is not None, "missing proof output")
            args.output.write_text(json.dumps(record(args.repo, event, os.environ), sort_keys=True) + "\n",
                                   encoding="utf-8")
        else:
            run_id = verify(args.repo, event, os.environ, GitHub())
            with Path(os.environ["GITHUB_OUTPUT"]).open("a", encoding="utf-8") as out:
                out.write(f"run_id={run_id}\n")
            print(f"Exact full release CI verified: https://github.com/{REPOSITORY}/actions/runs/{run_id}")
    except (ValueError, KeyError, TypeError, AttributeError, IndexError, OSError,
            subprocess.SubprocessError, zipfile.BadZipFile, RuntimeError):
        if args.mode == "record":
            # A missing proof is safe; main will run full CI. Do not publish an
            # invalid artifact or turn a passed test run into a failed check.
            print("No release CI proof recorded; main will run full CI if needed.")
        else:
            print("No matching full release CI proof; run all validation.")


if __name__ == "__main__":
    main()
