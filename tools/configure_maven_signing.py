#!/usr/bin/env python3
"""Owner-dispatched initialization or rotation of the dedicated Maven signing key."""
import json
import os
from pathlib import Path
import re
import secrets
import subprocess
import tempfile
import time

import publish_release as github
from verify_release_kit import expect

ENVIRONMENT = "maven-central"
SECRET = "MAVEN_SIGNING_CREDENTIALS"
SETUP = "MAVEN_SETUP_TOKEN"
IDENTITY = "Alexey Matjuk <bokkusunotegami@gmail.com>"
KEYSERVER = "hkps://keyserver.ubuntu.com"
WORKFLOW = ".github/workflows/configure-maven-signing.yml"


def check_operation(operation, existing):
    expect(operation in ("initialize", "rotate"), "Select initialize or rotate")
    expect((SECRET in existing) == (operation == "rotate"),
           "Signing credentials already exist or are missing: review environment before retrying")
    expect(SETUP in existing, "Missing temporary setup token")


def command(args, env, *, data=None, capture=False):
    return subprocess.run(args, env=env, input=data, check=True,
                          stdout=subprocess.PIPE if capture else None)


def generate(env):
    # Generation occurs on the ephemeral runner, not the maintainer's computer.
    # The random passphrase exists only in memory; never print or upload a key artifact.
    passphrase = secrets.token_urlsafe(48)
    gpg = ["gpg", "--batch", "--pinentry-mode", "loopback", "--passphrase-fd", "0"]
    password = passphrase.encode() + b"\n"
    command(gpg + ["--quick-generate-key", IDENTITY, "rsa3072", "sign,cert", "2y"], env, data=password)
    listing = command(["gpg", "--batch", "--with-colons", "--list-keys"], env, capture=True).stdout.decode()
    fingerprints = [line.split(":")[9] for line in listing.splitlines() if line.startswith("fpr:")]
    expect(len(fingerprints) == 1 and re.fullmatch(r"[A-F0-9]{40}", fingerprints[0]), "Unexpected key identity")
    fingerprint = fingerprints[0]
    key = command(gpg + ["--armor", "--export-secret-keys", fingerprint], env, data=password, capture=True).stdout.decode()
    expect(key.startswith("-----BEGIN PGP PRIVATE KEY BLOCK-----"), "Missing exported signing key")
    command(["gpg", "--batch", "--keyserver", KEYSERVER, "--send-keys", fingerprint], env)
    # Verify retrieval in a separate, public-only keyring before writing credentials.
    with tempfile.TemporaryDirectory(prefix="rive-public-", dir="/tmp") as public_home:
        public_env = {**env, "GNUPGHOME": public_home}
        try:
            for _ in range(3):
                result = subprocess.run(["gpg", "--batch", "--keyserver", KEYSERVER, "--recv-keys", fingerprint],
                                        env=public_env, check=False)
                if result.returncode == 0:
                    break
                time.sleep(10)
            else:
                raise ValueError("Public key not retrievable; previous signing credentials unchanged")
            listed = command(["gpg", "--batch", "--with-colons", "--list-keys", fingerprint],
                             public_env, capture=True).stdout.decode()
            expect([line.split(":")[9] for line in listed.splitlines() if line.startswith("fpr:")] == [fingerprint],
                   "Keyserver fingerprint mismatch")
        finally:
            subprocess.run(["gpgconf", "--kill", "all"], env=public_env, check=False)
    return {"key": key, "passphrase": passphrase, "fingerprint": fingerprint}


def main():
    token = os.environ.pop("MAVEN_SETUP_TOKEN", "")
    head = github.context(os.environ)
    expect(os.environ.get("GITHUB_WORKFLOW_SHA") == head and
           os.environ.get("GITHUB_WORKFLOW_REF") == f"{github.REPOSITORY}/{WORKFLOW}@refs/heads/main" and
           github.git("rev-parse", "HEAD^{commit}") == head, "Untrusted setup workflow")
    expect(token, "Missing temporary environment-write token")
    gh_env = {**os.environ, "GH_TOKEN": token}
    args = ["--repo", github.REPOSITORY, "--env", ENVIRONMENT]
    names = command(["gh", "secret", "list", *args, "--json", "name", "--jq", ".[].name"],
                    gh_env, capture=True).stdout.decode().splitlines()
    check_operation(os.environ.get("OPERATION", ""), names)
    with tempfile.TemporaryDirectory(prefix="rive-key-", dir="/tmp") as home:
        env = {**os.environ, "GNUPGHOME": home}
        try:
            credentials = generate(env)
            # One sealed secret gives atomic replacement; no private material in logs or artifacts.
            command(["gh", "secret", "set", SECRET, *args], gh_env,
                    data=json.dumps(credentials, separators=(",", ":")).encode())
            print("Saved signing key fingerprint:", credentials["fingerprint"], flush=True)
        finally:
            subprocess.run(["gpgconf", "--kill", "all"], env=env, check=False)
    # Remove the one-time token from the environment after success. The owner
    # must also revoke the PAT itself under GitHub personal access tokens.
    command(["gh", "secret", "delete", SETUP, *args], gh_env)
    print("Setup secret removed. Revoke the temporary fine-grained token in GitHub settings.")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError, TypeError, OSError, subprocess.CalledProcessError) as error:
        raise SystemExit(f"Signing key configuration stopped: {error}") from None
