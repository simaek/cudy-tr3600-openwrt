#!/usr/bin/env bash
set -euo pipefail
shopt -s nullglob
export LC_ALL=C

fail() {
    printf 'Error: %s\n' "$*" >&2
    exit 1
}

[[ $# == 3 ]] || fail 'Usage: sign-apks.sh APK_TOOL OUTPUT_DIR SIGNING_KEY'
apk_tool=$1
output_dir=$2
signing_key=$3
key_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")/keys" && pwd)
public_key="$key_dir/cudy-tr3600-apk.pem"

[[ -x "$apk_tool" ]] || fail "Missing SDK APK tool '$apk_tool'."
[[ -s "$signing_key" ]] || fail "Missing APK signing key '$signing_key'."
[[ -s "$public_key" ]] || fail "Missing APK public key '$public_key'."
if ! openssl pkey -in "$signing_key" -pubout | cmp -s - "$public_key"; then
    fail 'The APK signing key does not match the committed public key.'
fi

apks=("$output_dir"/*.apk)
(( ${#apks[@]} > 0 )) || fail "No APKs found in '$output_dir'."

for apk_file in "${apks[@]}"; do
    # SDK output may be unsigned or signed with a temporary SDK key.
    "$apk_tool" adbsign --allow-untrusted --reset-signatures --sign-key "$signing_key" "$apk_file"
done
"$apk_tool" verify --keys-dir "$key_dir" "${apks[@]}"
"$apk_tool" mkndx --keys-dir "$key_dir" --sign-key "$signing_key" \
    --output "$output_dir/packages.adb" "${apks[@]}"
"$apk_tool" verify --keys-dir "$key_dir" "$output_dir/packages.adb"

cp -- "$public_key" "$output_dir/${public_key##*/}"
(cd "$output_dir" && sha256sum -- *.apk packages.adb "${public_key##*/}" > sha256sums)
