#!/usr/bin/env python3
"""Publish the Maven half of an immutable GitHub release from its reviewed kit."""
import base64
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time
from urllib.error import HTTPError, URLError
from urllib.parse import quote, urlencode
from urllib.request import Request, build_opener
from uuid import UUID, uuid4

import central_bundle as central
import publish_release as github
from verify_release_kit import expect, materialize, verify

PORTAL = "https://central.sonatype.com/api/v1/publisher"
MAVEN = "https://repo.maven.apache.org/maven2/"
WORKFLOW = ".github/workflows/publish-maven.yml"


def checked_artifact(api, env, version, run_id, source, head):
    caller = env.get("GITHUB_WORKFLOW_REF")
    expect(env.get("GITHUB_WORKFLOW_SHA") == head, "Workflow SHA differs from checkout")
    if caller == f"{github.REPOSITORY}/{github.COMBINED_WORKFLOW}@refs/heads/main":
        expect(env.get("GITHUB_RUN_ID") == str(run_id) and source == head,
               "Combined publication requires this exact run and source")
        identifier, digest = env.get("ARTIFACT_ID", ""), env.get("ARTIFACT_DIGEST", "")
        expect(re.fullmatch(r"[1-9][0-9]{0,18}", identifier) and github.SHA.fullmatch(digest),
               "Missing exact assembly artifact identity")
        return github.validate_combined_run(api, run_id, source, version, int(identifier), "sha256:" + digest)
    expect(caller == f"{github.REPOSITORY}/{WORKFLOW}@refs/heads/main" and
           not env.get("ARTIFACT_ID") and not env.get("ARTIFACT_DIGEST"), "Unexpected Maven workflow caller")
    run = api.json(f"/actions/runs/{run_id}")
    path = run.get("path")
    if path == github.COMBINED_WORKFLOW and run.get("conclusion") == "failure":
        expect(env.get("CONFIRM_NO_PENDING_DEPLOYMENT") == "true",
               "Confirm no pending Central deployment before Maven recovery")
        return checked_failed_maven_run(api, run, run_id, source, version)
    return github.validate_run(api, run_id, source, version, workflow_path=path)


def checked_failed_maven_run(api, run, run_id, source, version):
    # Only standalone Maven recovery may use a failed combined run.
    # The entire build and GitHub publication, including attestation verify,
    # must have succeeded. Keep generic GitHub release recovery success-only.
    repo = github.validate_run_identity(api, run_id, source, github.COMBINED_WORKFLOW, "completed", "failure")
    expect(run.get("run_attempt") == 1, "Recover only an original combined run")
    expected = {
        "build / validate": "success",
        "build / host-cli (ubuntu-24.04, linux-x86_64)": "success",
        "build / host-cli (macos-26, macos-aarch64)": "success",
        "build / assemble": "success",
        "publish / publish": "success",
        "publish / verify": "success",
        "maven / publish": "failure",
        "maven / verify": "skipped",
    }
    result = api.json(f"/actions/runs/{run_id}/jobs?per_page=100")
    jobs = result["jobs"]
    expect(result["total_count"] == len(jobs) == len(expected) and
           len({job["id"] for job in jobs}) == len(expected) and
           len({job["name"] for job in jobs}) == len(expected) and
           all(job["run_id"] == run_id and job["run_attempt"] == 1 and
               job["head_sha"] == source and job["status"] == "completed" for job in jobs) and
           {job["name"]: job["conclusion"] for job in jobs} == expected,
           "Only an exact Maven-only failure after verified GitHub publication is recoverable")
    return github.validated_run_artifact(api, repo, run_id, source, version)


def checked_release(api, root, version, source):
    github.check_protection(api)
    github.verify_ref(api, "tags/source/" + version, source)
    release = api.json("/releases/tags/" + quote(version, safe=""))
    distribution = release["target_commitish"]
    expect(github.GIT_SHA.fullmatch(distribution), "Expected exact published distribution commit")
    github.verify_ref(api, "tags/" + version, distribution)
    github.verify_release(api, release["id"], version, distribution, draft=False)
    github.verify_assets(api, release["id"], github.asset_facts(root / "assets", version))


class Portal:
    def __init__(self, username, password):
        expect(username and password, "Missing Central Portal user token")
        self.authorization = "Bearer " + base64.b64encode(f"{username}:{password}".encode()).decode()
        self.opener = build_opener(github.NoRedirect())

    def request(self, endpoint, params, data=None, content_type=None):
        headers = {"Authorization": self.authorization, "User-Agent": "TypeRive-release"}
        if content_type:
            headers["Content-Type"] = content_type
        request = Request(f"{PORTAL}/{endpoint}?{urlencode(params)}", data=data, headers=headers, method="POST")
        try:
            with self.opener.open(request, timeout=120) as response:
                expect(200 <= response.code < 300, "Central request failed")
                content = response.read(1024 * 1024 + 1)
                expect(len(content) <= 1024 * 1024, "Oversized Central response")
                return content
        except HTTPError as error:
            # Never print arbitrary service responses or authorization headers.
            raise ValueError(f"Central {endpoint}: HTTP {error.code}; inspect Central Portal") from None
        except URLError:
            raise ValueError(f"Central {endpoint} request failed; inspect Central Portal before retrying") from None

    def upload(self, bundle, version):
        boundary = uuid4().hex
        data = (f'--{boundary}\r\nContent-Disposition: form-data; name="bundle"; filename="{bundle.name}"\r\n'
                'Content-Type: application/octet-stream\r\n\r\n').encode() + bundle.read_bytes() + f"\r\n--{boundary}--\r\n".encode()
        result = self.request("upload", {"name": f"TypeRive {version}", "publishingType": "AUTOMATIC"},
                              data, "multipart/form-data; boundary=" + boundary)
        return str(UUID(result.decode().strip()))

    def wait(self, deployment):
        # Read-only status polling; never retry an upload or delete a deployment.
        for _ in range(100):
            status = json.loads(self.request("status", {"id": deployment}))
            expect(status.get("deploymentId") == deployment, "Wrong Central deployment")
            state = status.get("deploymentState")
            expect(state in {"PENDING", "VALIDATING", "VALIDATED", "PUBLISHING", "PUBLISHED", "FAILED"},
                   "Unknown Central deployment state")
            print(f"Central deployment {deployment}: {state}", flush=True)
            if state == "PUBLISHED":
                return
            expect(state != "FAILED", "Central validation failed; inspect deployment in Central Portal")
            time.sleep(20)
        raise ValueError(f"Central deployment {deployment} still pending; inspect status without re-uploading")


def public_artifacts(repository, files, *, allow_partial=False):
    """An exact already-published release is success; incomplete/different is not."""
    found = 0
    opener = build_opener(github.NoRedirect())
    for file in files:
        name = file.relative_to(repository).as_posix()
        request = Request(MAVEN + quote(name, safe="/"), headers={"User-Agent": "TypeRive-release"})
        try:
            with opener.open(request, timeout=90) as response:
                expected = file.stat().st_size
                data = response.read(expected + 1)
                expect(len(data) == expected and hashlib.sha256(data).hexdigest() == central.file_digest(file),
                       f"Different artifact already exists on Central: {name}")
                found += 1
        except HTTPError as error:
            if error.code != 404:
                raise ValueError(f"Maven repository HTTP {error.code}; inspect Central Portal") from None
        except URLError:
            raise ValueError("Maven repository unavailable; no upload attempted") from None
    expect(allow_partial or found in (0, len(files)),
           "Only some Maven artifacts are public; inspect Central Portal before retrying")
    return found == len(files)


@contextmanager
def signing_key(key, passphrase, fingerprint):
    expect(key and passphrase and re.fullmatch(r"[A-F0-9]{40,64}", fingerprint), "Missing signing key, passphrase or fingerprint")
    with tempfile.TemporaryDirectory(prefix="rive-gpg-", dir="/tmp") as temp:
        home = Path(temp)
        (home / "gpg-agent.conf").write_text("allow-preset-passphrase\nno-allow-external-cache\n")
        old_home = os.environ.get("GNUPGHOME")
        os.environ["GNUPGHOME"] = temp
        try:
            subprocess.run(["gpg", "--batch", "--import"], input=key.encode(), check=True)
            listing = subprocess.check_output(["gpg", "--batch", "--with-colons", "--with-keygrip", "--list-secret-keys"]).decode().splitlines()
            records = [line.split(":") for line in listing]
            expect(sum(r[0] == "sec" for r in records) == 1 and not any(r[0] == "ssb" for r in records),
                   "Import only the dedicated primary signing key")
            expect([r[9] for r in records if r[0] == "fpr"] == [fingerprint], "Signing key fingerprint mismatch")
            grips = [r[9] for r in records if r[0] == "grp"]
            expect(len(grips) == 1 and re.fullmatch(r"[A-F0-9]{40}", grips[0]), "Invalid signing key grip")
            subprocess.run(["gpgconf", "--launch", "gpg-agent"], check=True)
            libexec = subprocess.check_output(["gpgconf", "--list-dirs", "libexecdir"]).decode().strip()
            subprocess.run([str(Path(libexec) / "gpg-preset-passphrase"), "--preset", grips[0]],
                           input=passphrase.encode() + b"\n", check=True, stdout=subprocess.DEVNULL)
            yield
        finally:
            subprocess.run(["gpgconf", "--kill", "gpg-agent"], check=False)
            if old_home is None:
                os.environ.pop("GNUPGHOME", None)
            else:
                os.environ["GNUPGHOME"] = old_home


def main():
    # Strip secrets from the environment inherited by Git/GPG and other tools.
    credentials = {name: os.environ.pop(name, "") for name in
                   ("MAVEN_SIGNING_CREDENTIALS", "MAVEN_CENTRAL_USERNAME", "MAVEN_CENTRAL_PASSWORD")}
    env = os.environ
    head = github.context(env)
    version, source = env.get("VERSION", ""), env.get("SOURCE_SHA", "")
    run_id = github.validate_inputs(version, env.get("RUN_ID", ""), source)
    expect(github.git("rev-parse", "HEAD^{commit}") == head, "Wrong trusted checkout")
    github.git("merge-base", "--is-ancestor", source, head)
    api = github.GitHub(env.get("GITHUB_TOKEN"))
    artifact = checked_artifact(api, env, version, run_id, source, head)
    with tempfile.TemporaryDirectory(prefix="rive-maven-release-") as temp:
        archive = Path(temp) / "kit.zip"
        api.download(artifact, archive)
        with materialize(archive, artifact["digest"]) as root:
            record = verify(root, github.REPO, source, version)
            checked_release(api, root, version, source)
            repository = root / "maven"
            files = central.publication(repository, record, complete=True)
            if public_artifacts(repository, files):
                print("Exact Maven artifacts are already published; no upload needed.")
                return
            expect(env.get("GITHUB_RUN_ATTEMPT") == "1", "Inspect Central Portal; start a new manual run only if no deployment exists")
            bundle = Path(temp) / "central-upload.zip"
            expect(all(credentials.values()), "Missing Maven credentials from maven-central environment")
            signing = json.loads(credentials["MAVEN_SIGNING_CREDENTIALS"])
            expect(set(signing) == {"key", "passphrase", "fingerprint"}, "Invalid signing credentials")
            fingerprint = signing["fingerprint"]
            portal = Portal(credentials["MAVEN_CENTRAL_USERNAME"], credentials["MAVEN_CENTRAL_PASSWORD"])
            with signing_key(signing["key"], signing["passphrase"], fingerprint):
                central.sign_bundle(repository, files, (root / "MAVEN-SHA256SUMS").read_bytes(), fingerprint, bundle)
            deployment = portal.upload(bundle, version)
            print(f"Central deployment ID: {deployment}", flush=True)
            portal.wait(deployment)
            # Wait for public propagation; never rerun the upload.
            for _ in range(30):
                if public_artifacts(repository, files, allow_partial=True):
                    print(f"All {len(files)} Maven artifacts are public and byte-identical to the verified kit.")
                    return
                time.sleep(20)
            raise ValueError("Central published, but artifacts are still propagating; inspect deployment")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError, TypeError, OSError, subprocess.CalledProcessError) as error:
        raise SystemExit(f"Maven publication stopped: {error}") from None
