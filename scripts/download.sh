#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

cd "$(dirname "${BASH_SOURCE[0]}")/.."
source_dir=$PWD/openwrt
output_dir=$PWD/output
official_buildinfo_dir=$output_dir/official-buildinfo
# shellcheck source=configs/sources.env
source configs/sources.env

fail() {
    printf 'Error: %s\n' "$*" >&2
    exit 1
}

download_metadata() {
    local official_release_url="https://downloads.openwrt.org/releases/${OPENWRT_TAG#v}/targets/mediatek/filogic"
    local metadata_file
    mkdir -p "$official_buildinfo_dir"
    for metadata_file in config.buildinfo feeds.buildinfo version.buildinfo profiles.json; do
        curl --fail --silent --show-error --location --retry 3 --max-time 60 \
            --output "$official_buildinfo_dir/$metadata_file" "$official_release_url/$metadata_file"
    done
}

download_source() {
    [[ ! -e "$source_dir" ]] || fail "$source_dir already exists. Resume with configure or use a fresh checkout."
    download_metadata
    git init --quiet "$source_dir"
    git -C "$source_dir" remote add origin "$OPENWRT_REPO"
    git -C "$source_dir" fetch --no-tags --depth=1 origin "refs/tags/$OPENWRT_TAG"
    git -C "$source_dir" checkout --quiet --detach FETCH_HEAD
    [[ "$(git -C "$source_dir" rev-parse HEAD)" == "$OPENWRT_COMMIT" ]] ||
        fail "Tag $OPENWRT_TAG does not resolve to $OPENWRT_COMMIT."
}

download_feeds() {
    cd "$source_dir"
    printf 'OpenWrt %s %s\n' "$OPENWRT_TAG" "$OPENWRT_COMMIT" > "$output_dir/revisions.txt"
    if [[ "$OPENWRT_TAG" == v25.12.7 ]]; then
        local official_feeds_sha256
        official_feeds_sha256=$(sha256sum "$official_buildinfo_dir/feeds.buildinfo")
        printf '%s  feeds.conf.default\n' "${official_feeds_sha256%% *}" | sha256sum -c -
    fi
    cp feeds.conf.default "$output_dir/feeds.conf"
    ./scripts/feeds update -a
    while read -r type name url; do
        [[ "$type" == src-git* ]] || continue
        [[ "$url" == *^* ]] || fail "Feed $name is missing a pinned revision."
        revision=$(git -C "feeds/$name" rev-parse HEAD)
        [[ "$revision" == "${url##*^}" ]] || fail "Feed $name resolved to $revision."
        printf '%s %s\n' "$name" "$revision" >> "$output_dir/revisions.txt"
    done < feeds.conf.default
}

case "${1:-}" in
    metadata) download_metadata ;;
    source)   download_source ;;
    feeds)    download_feeds ;;
    packages)
        jobs=${2:-}
        [[ "$jobs" =~ ^[1-9][0-9]*$ ]] || fail "A positive job count is required to download packages."
        printf 'OpenWrt download using %s jobs\n' "$jobs"
        make -C "$source_dir" -j"$jobs" download
        ;;
    *)        fail 'Usage: scripts/download.sh {metadata|source|feeds|packages JOBS}' ;;
esac
