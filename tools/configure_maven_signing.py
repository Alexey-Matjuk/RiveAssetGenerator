#!/usr/bin/env python3
"""Owner-dispatched initialization or rotation of the dedicated Maven signing key."""
import json
import os
import secrets
import subprocess
import tempfile
import time

import publish_release as github
from verify_release_kit import expect
from check_maven_signing_key import METADATA, public_metadata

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
    metadata = public_metadata(listing)
    expect(metadata["expires_at"] > time.time(), "Signing key expiration must be in the future")
    fingerprint = metadata["fingerprint"]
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
            expect(public_metadata(listed) == metadata, "Keyserver fingerprint or expiration mismatch")
        finally:
            subprocess.run(["gpgconf", "--kill", "all"], env=public_env, check=False)
    return {"key": key, "passphrase": passphrase, "fingerprint": fingerprint}, metadata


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
            credentials, metadata = generate(env)
            # One sealed secret gives atomic replacement; no private material in logs or artifacts.
            command(["gh", "secret", "set", SECRET, *args], gh_env,
                    data=json.dumps(credentials, separators=(",", ":")).encode())
            # Only public identity and expiration are exposed to the reminder workflow.
            public_json = json.dumps(metadata, separators=(",", ":"))
            print("Saved signing key metadata:", public_json, flush=True)
            try:
                command(["gh", "variable", "set", METADATA, *args], gh_env, data=public_json.encode())
            except subprocess.CalledProcessError:
                raise ValueError("Signing credentials saved, but reminder metadata was not saved. "
                                 f"Set environment variable {METADATA} to the public JSON above, "
                                 "remove the setup secret and revoke the token; do not regenerate the key.") from None
            print("Saved public signing key metadata for expiration reminders.", flush=True)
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
