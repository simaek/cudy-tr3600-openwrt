#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

cd "$(dirname "${BASH_SOURCE[0]}")/.."
project_dir=$PWD
source_dir=$project_dir/openwrt
output_dir=$project_dir/output
logs_dir=$output_dir/logs
# shellcheck source=configs/sources.env
source configs/sources.env

fail() {
    printf 'Error: %s\n' "$*" >&2
    exit 1
}

apply_patches() {
    local patches_dir=$project_dir/patches
    local vendor_patch=0001-mtd-ubi-add-configurable-rootdev.patch
    local kernel_patch=target/linux/mediatek/patches-6.12/999-mtd-ubi-add-configurable-rootdev.patch

    (cd "$patches_dir" && sha256sum -c sha256sums)
    cp -R "$patches_dir" "$output_dir/"

    [[ -d "$source_dir/${kernel_patch%/*}" && ! -e "$source_dir/$kernel_patch" ]] ||
        fail "Cannot install the Cudy kernel patch at $kernel_patch."
    cp "$patches_dir/cudy/$vendor_patch" "$source_dir/$kernel_patch"
    git -C "$source_dir" add -- "$kernel_patch"
    printf 'Queued the original Cudy UBI patch for Linux 6.12\n'

    cp "$patches_dir/cudy/TR3600v1_dts/R126.dts" "$source_dir/target/linux/mediatek/dts/R126.dts"
    git -C "$source_dir" add -- target/linux/mediatek/dts/R126.dts
    git -C "$source_dir" apply --index "$patches_dir/local/0001-mediatek-add-cudy-tr3600-v1-support.patch"
    git -C "$source_dir" apply --index "$patches_dir/local/0002-mediatek-fix-cudy-tr3600-v1-fan-led-mac.patch"
    git -C "$source_dir" apply --index "$patches_dir/local/0003-tools-fix-liblzo-ccache-dependency.patch"
}

prepare() {
    [[ ! -e "$source_dir" ]] || fail "$source_dir already exists. Resume with configure or use a fresh checkout."
    cp configs/sources.env "$output_dir/sources.env"
    git init --quiet "$source_dir"
    git -C "$source_dir" remote add origin "$OPENWRT_REPO"
    git -C "$source_dir" fetch --no-tags --depth=1 origin "refs/tags/$OPENWRT_TAG"
    git -C "$source_dir" checkout --quiet --detach FETCH_HEAD
    [[ "$(git -C "$source_dir" rev-parse HEAD)" == "$OPENWRT_COMMIT" ]] ||
        fail "Tag $OPENWRT_TAG does not resolve to $OPENWRT_COMMIT."
    apply_patches

    cd "$source_dir"
    printf 'OpenWrt %s %s\n' "$OPENWRT_TAG" "$OPENWRT_COMMIT" > "$output_dir/revisions.txt"
    printf '%s  feeds.conf.default\n' "$OPENWRT_FEEDS_SHA256" | sha256sum -c -
    cp feeds.conf.default "$output_dir/feeds.conf"
    ./scripts/feeds update -a
    while read -r type name url; do
        [[ "$type" == src-git* ]] || continue
        [[ "$url" == *^* ]] || fail "Feed $name is missing a pinned revision."
        revision=$(git -C "feeds/$name" rev-parse HEAD)
        [[ "$revision" == "${url##*^}" ]] || fail "Feed $name resolved to $revision."
        printf '%s %s\n' "$name" "$revision" >> "$output_dir/revisions.txt"
    done < feeds.conf.default
    ./scripts/feeds install -a
    cp "$project_dir/configs/tr3600.config" .config
    configure
    while IFS= read -r setting; do
        case "$setting" in
            CONFIG_*=*|'# CONFIG_'*' is not set')
                grep -Fxq "$setting" .config || fail "Release configuration did not retain: $setting"
                ;;
        esac
    done < "$project_dir/configs/tr3600.config"
}

configure() {
    cd "$source_dir"
    make defconfig
    local device=CONFIG_TARGET_DEVICE_mediatek_filogic_DEVICE_cudy_tr3600-v1
    [[ "$(grep -E '^CONFIG_TARGET_DEVICE_.*=y$' .config)" == "$device=y" ]] ||
        fail 'Only the TR3600 v1 device profile must be selected.'
    local setting
    for setting in CONFIG_TARGET_mediatek CONFIG_TARGET_mediatek_filogic \
        CONFIG_TARGET_MULTI_PROFILE CONFIG_TARGET_PER_DEVICE_ROOTFS \
        CONFIG_TARGET_ROOTFS_INITRAMFS CONFIG_TARGET_ROOTFS_SQUASHFS \
        CONFIG_JSON_OVERVIEW_IMAGE_INFO; do
        grep -Fxq "$setting=y" .config || fail "$setting=y is required to build and validate both TR3600 v1 images."
    done
    cp .config "$output_dir/build.config"
    ./scripts/diffconfig.sh > "$output_dir/selected.config"
    git diff HEAD --binary > "$output_dir/source.diff"
    git status --short > "$output_dir/source-status.txt"
}

run_make() {
    local phase=$1
    shift
    local jobs=${BUILD_JOBS:-0}
    [[ "$jobs" =~ ^(0|[1-9][0-9]*)$ ]] || fail "BUILD_JOBS must be zero or a positive integer."
    if [[ "$jobs" == 0 ]]; then
        jobs=$(nproc)
    fi
    printf 'OpenWrt %s using %s jobs\n' "$phase" "$jobs"
    make -C "$source_dir" -j"$jobs" "$@"
}

mkdir -p "$logs_dir"
case "${1:-}" in
    prepare)   prepare 2>&1 | tee "$logs_dir/prepare.log" ;;
    configure) configure 2>&1 | tee "$logs_dir/configure.log" ;;
    download)  run_make download download 2>&1 | tee "$logs_dir/download.log" ;;
    tools)     run_make tools tools/install 2>&1 | tee "$logs_dir/tools.log" ;;
    toolchain) run_make toolchain toolchain/install 2>&1 | tee "$logs_dir/toolchain.log" ;;
    compile)   run_make firmware BUILD_LOG=1 2>&1 | tee "$logs_dir/build.log" ;;
    collect)
        export OPENWRT_KERNEL_ABI OPENWRT_RELEASE_SHA256 OPENWRT_APK_REPOSITORIES_SHA256
        export OPENWRT_APK_KEY OPENWRT_APK_KEY_SHA256
        python3 scripts/collect.py "$source_dir" "$output_dir" "${OPENWRT_TAG#v}"
        ;;
    *)         fail 'Usage: scripts/build.sh {prepare|configure|download|tools|toolchain|compile|collect}' ;;
esac
