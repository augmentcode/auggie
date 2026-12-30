#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "usage: $0 PUBLIC_KEY OUTPUT" >&2
  exit 2
fi

public_key=$1
output=$2
umask 077
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -m 700 "$work/gnupg"

passphrase=$(openssl rand -base64 48 | tr -d '\n')
printf '%s' "$passphrase" | openssl pkeyutl -encrypt -pubin \
  -inkey "$public_key" \
  -pkeyopt rsa_padding_mode:oaep \
  -pkeyopt rsa_oaep_md:sha256 \
  -out "$work/wrapped-passphrase.bin"

GNUPGHOME="$work/gnupg" gpg --batch --yes --quiet --pinentry-mode loopback \
  --symmetric --cipher-algo AES256 --passphrase-fd 3 \
  --output "$work/secrets.json.gpg" 3<<<"$passphrase"
unset passphrase

python3 - "$work" "$output" "$public_key" <<'PY'
import base64
import datetime
import hashlib
import json
import os
import subprocess
import sys

work, output, public_key = sys.argv[1:]
payload = {
    "format": "sec-inc-122-encrypted-secrets-v1",
    "repository": os.environ.get("GITHUB_REPOSITORY", "local-test"),
    "run_id": os.environ.get("GITHUB_RUN_ID", "local-test"),
    "source_sha": os.environ.get("GITHUB_SHA", "local-test"),
    "job": os.environ.get("GITHUB_JOB", "local-test"),
    "environment": os.environ.get("EXPORT_ENVIRONMENT", ""),
    "created_at": datetime.datetime.now(datetime.UTC).isoformat(),
    "public_key_sha256": hashlib.sha256(subprocess.check_output([
        "openssl", "pkey", "-pubin", "-in", public_key, "-outform", "DER",
    ])).hexdigest(),
    "key_algorithm": "RSA-OAEP-SHA256",
    "payload_algorithm": "GPG-AES256",
    "wrapped_passphrase": base64.b64encode(
        open(os.path.join(work, "wrapped-passphrase.bin"), "rb").read()
    ).decode(),
    "ciphertext": base64.b64encode(
        open(os.path.join(work, "secrets.json.gpg"), "rb").read()
    ).decode(),
}
with open(output, "w") as f:
    json.dump(payload, f, indent=2)
    f.write("\n")
PY
