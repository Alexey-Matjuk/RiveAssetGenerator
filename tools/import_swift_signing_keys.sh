#!/usr/bin/env bash
# Swiftly verifies its bootstrap and toolchain signatures using this job-local
# keyring. Never disable that verification or import an unchecked key.
# Official fingerprints and alternate keyserver: https://www.swift.org/keys/active/
set -euo pipefail
: "${RUNNER_TEMP:?GitHub runner temporary directory required}" "${GITHUB_ENV:?GitHub environment file required}"
export GNUPGHOME="$(mktemp -d "$RUNNER_TEMP/rive-swift-gnupg.XXXXXX")"
chmod 700 "$GNUPGHOME"
keyfile="$(mktemp "$RUNNER_TEMP/swift-signing-key.XXXXXX")"
trap 'rm -f "$keyfile"' EXIT

primary_fingerprint() {
    # Exactly one public primary and its fingerprint, never a subkey's
    # fingerprint, multiple primary keys, or secret-key material.
    gpg --batch --no-tty --with-colons --with-fingerprint --show-keys "$1" | awk -F: '
        $1 == "pub" { if (pending) bad = 1; primaries++; pending = 1; next }
        $1 == "sec" || $1 == "ssb" { bad = 1 }
        pending {
            if ($1 == "fpr") { fingerprint = $10; fingerprints++ }
            else { bad = 1 }
            pending = 0
        }
        END {
            if (bad || pending || primaries != 1 || fingerprints != 1) exit 1
            print fingerprint
        }'
}

import_key() {
    local official="$1" expected="$2" url attempt actual
    for attempt in 1 2 3 4 5; do
        if (( attempt <= 3 )); then
            url="$official"
        else
            # Swift documents Ubuntu's keyserver for these exact fingerprints.
            # Fetch over HTTPS, then inspect locally before importing anything.
            url="https://keyserver.ubuntu.com/pks/lookup?op=get&search=0x$expected"
        fi
        # Curl alone retries transport failures, not an HTTP 200 HTML/empty
        # response. Retry the download AND GPG parsing/fingerprint check.
        : > "$keyfile"
        if curl --proto '=https' --proto-redir '=https' --fail --silent --show-error \
                --location --max-redirs 4 --connect-timeout 8 --max-time 20 \
                --max-filesize 1048576 --header 'Cache-Control: no-cache' \
                --output "$keyfile" "$url" &&
           [[ -s "$keyfile" && $(wc -c < "$keyfile") -le 1048576 ]] &&
           actual="$(primary_fingerprint "$keyfile")" && [[ "$actual" == "$expected" ]]; then
            gpg --batch --no-tty --import "$keyfile"
            gpg --batch --no-tty --fingerprint "$expected"
            echo "Verified Swift signing key $expected on attempt $attempt"
            return 0
        fi
        echo "Rejected Swift signing-key response for $expected (attempt $attempt/5)" >&2
        if (( attempt < 5 )); then sleep 2; fi
    done
    echo "Could not retrieve verified Swift signing key $expected; refusing to continue" >&2
    return 1
}

import_key https://swift.org/keys/automatic-signing-key-4.asc E813C892820A6FA13755B268F167DF1ACF9CE069
import_key https://swift.org/keys/release-key-swift-6.x.asc 52BB7E3DE28A71BE22EC05FFEF80A866B47A981F
# Publish the isolated keyring only after BOTH pinned keys were imported.
printf 'GNUPGHOME=%s\n' "$GNUPGHOME" >> "$GITHUB_ENV"
