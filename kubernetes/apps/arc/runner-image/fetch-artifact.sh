#!/bin/sh
# Fetch one artifact from R2 as parallel ranges and verify it against SHA256SUMS.
# Reads S3 credentials from the environment, which buildkit mounts as a secret.
# Usage: fetch-artifact.sh <name> <output-path>
set -eu

name=$1
out=$2
base=${ARTIFACT_BASE:?ARTIFACT_BASE must be set}
parts=${PARTS:-8}

# R2 over the S3 API needs a SigV4-signed request, so the signed GET comes from
# aws-cli, which is installed in this image for exactly that reason.
sums=$(aws --endpoint-url "$base" s3 cp "s3://$R2_BUCKET/runner-toolchain/SHA256SUMS" - --region auto)
want=$(printf '%s\n' "$sums" | awk -v n="$name" '$2 == n {print $1}')
[ -n "$want" ] || { echo "fetch-artifact: $name missing from SHA256SUMS" >&2; exit 1; }

size=$(aws --endpoint-url "$base" s3api head-object --bucket "$R2_BUCKET" \
    --key "runner-toolchain/$name" --region auto --query ContentLength --output text)

# Parallel ranged reads: a single stream is latency-bound on this uplink, and
# R2 serves ranges well, which measured 4-10 MB/s against 0.2 MB/s serially.
tmp=$(mktemp -d)
chunk=$(( (size + parts - 1) / parts ))
for i in $(seq 0 $((parts - 1))); do
    start=$((i * chunk))
    end=$((start + chunk - 1))
    [ "$start" -ge "$size" ] && break
    [ "$end" -ge "$size" ] && end=$((size - 1))
    length=$((end - start + 1))
    aws --endpoint-url "$base" s3api get-object --bucket "$R2_BUCKET" \
        --key "runner-toolchain/$name" --range "bytes=$start-$end" \
        --region auto "$tmp/part$i" --query ContentLength --output text >/dev/null &
done
wait

cat "$tmp"/part* > "$out"
rm -rf "$tmp"

got=$(sha256sum "$out" | awk '{print $1}')
[ "$got" = "$want" ] || { echo "fetch-artifact: checksum mismatch for $name" >&2; exit 1; }
echo "fetch-artifact: $name ok ($size bytes, $parts ranges)"
