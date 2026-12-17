#!/bin/sh
# Fetch one artifact from R2 as parallel ranges and verify it against SHA256SUMS.
# Credentials come from the buildkit secret at /run/secrets/r2 as "key:secret".
# Usage: fetch-artifact.sh <name> <output-path>
set -eu

name=$1
out=$2
base=${ARTIFACT_BASE:?ARTIFACT_BASE must be set}
parts=${PARTS:-8}
# The buildkit secret holds "key:secret" inline. A file path also works, which is
# what a local build passes.
cred=${R2_CREDENTIAL_FILE:-/run/secrets/r2}
if [ -f "$cred" ]; then
    pair=$(cat "$cred")
else
    pair=$cred
fi

# tr strips the trailing newline that printf/write leaves, which otherwise lands
# inside the secret key and makes every SigV4 signature invalid (R2 answers 400).
AWS_ACCESS_KEY_ID=$(printf '%s' "$pair" | cut -d: -f1 | tr -d '\r\n')
AWS_SECRET_ACCESS_KEY=$(printf '%s' "$pair" | cut -d: -f2- | tr -d '\r\n')
AWS_REGION=auto
export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_REGION

if [ "${DEBUG_FETCH:-0}" = "1" ]; then
    echo "debug: pair bytes=${#pair}"
    echo "debug: keylen=${#AWS_ACCESS_KEY_ID} secretlen=${#AWS_SECRET_ACCESS_KEY}"
    echo "debug: bucket=$R2_BUCKET base=$base"
fi

sums=$(aws --endpoint-url "$base" s3 cp "s3://$R2_BUCKET/runner-toolchain/SHA256SUMS" -)
want=$(printf '%s\n' "$sums" | awk -v n="$name" '$2 == n {print $1}')
[ -n "$want" ] || { echo "fetch-artifact: $name missing from SHA256SUMS" >&2; exit 1; }

size=$(aws --endpoint-url "$base" s3api head-object --bucket "$R2_BUCKET" \
    --key "runner-toolchain/$name" --query ContentLength --output text)

tmp=$(mktemp -d)
chunk=$(( (size + parts - 1) / parts ))
for i in $(seq 0 $((parts - 1))); do
    start=$((i * chunk))
    end=$((start + chunk - 1))
    [ "$start" -ge "$size" ] && break
    [ "$end" -ge "$size" ] && end=$((size - 1))
    aws --endpoint-url "$base" s3api get-object --bucket "$R2_BUCKET" \
        --key "runner-toolchain/$name" --range "bytes=$start-$end" \
        "$tmp/part$i" --query ContentLength --output text >/dev/null &
done
wait

cat "$tmp"/part* > "$out"
rm -rf "$tmp"

got=$(sha256sum "$out" | awk '{print $1}')
[ "$got" = "$want" ] || { echo "fetch-artifact: checksum mismatch for $name" >&2; exit 1; }
echo "fetch-artifact: $name ok ($size bytes, $parts ranges)"
