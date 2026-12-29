#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

cd "$(dirname "${BASH_SOURCE[0]}")/.."
project_dir=$PWD
source_dir=$project_dir/openwrt
output_dir=$project_dir/output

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

check_config() {
    awk '
        {
            sub(/\r$/, "")
            if ($0 ~ /^CONFIG_[[:alnum:]_-]+=/) {
                separator = index($0, "=")
                name = substr($0, 1, separator - 1)
                value = substr($0, separator + 1)
            } else if ($0 ~ /^# CONFIG_[[:alnum:]_-]+ is not set$/) {
                name = $2
                value = "n"
            } else {
                next
            }

            if (FILENAME == ARGV[1])
                expected[name] = value
            else
                actual[name] = value
        }

        END {
            for (name in expected) {
                # Kconfig can omit disabled symbols with unmet dependencies.
                value = (name in actual) ? actual[name] : "n"
                if (value != expected[name]) {
                    printf "Error: %s expected %s after defconfig, got %s\n", \
                        name, expected[name], value > "/dev/stderr"
                    failed = 1
                }
            }
            exit failed
        }
    ' "$1" "$2"
}

prepare_config() {
    local official_buildinfo_dir="$output_dir/official-buildinfo"
    cd "$source_dir"
    ./scripts/feeds install -a
    sed -E \
        -e '/^CONFIG_TARGET_MULTI_PROFILE=y$/a\
CONFIG_TARGET_DEVICE_mediatek_filogic_DEVICE_cudy_tr3600-v1=y\
CONFIG_TARGET_DEVICE_PACKAGES_mediatek_filogic_DEVICE_cudy_tr3600-v1=""
' \
        -e 's/^(CONFIG_TARGET_DEVICE_mediatek_filogic_DEVICE_[^=]+)=y$/# \1 is not set/' \
        -e '/^CONFIG_TARGET_DEVICE_PACKAGES_mediatek_filogic_DEVICE_/d' \
        -e 's/^(CONFIG_(IB|MAKE_TOOLCHAIN|SDK|SDK_LLVM_BPF|TARGET_ALL_PROFILES))=y$/# \1 is not set/' \
        -e '/^CONFIG_ALL_NONSHARED=y$/a\
# CONFIG_ALL is not set
' \
        -e '/^CONFIG_DEVEL=y$/a\
CONFIG_CCACHE=y
' \
        "$official_buildinfo_dir/config.buildinfo" \
        > "$output_dir/requested.config"
    cp "$output_dir/requested.config" .config
    configure
    check_config "$output_dir/requested.config" .config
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

mkdir -p "$output_dir"
case "${1:-prepare-config}" in
    patches)        apply_patches ;;
    prepare-config) prepare_config ;;
    configure)      configure ;;
    *)              fail 'Usage: scripts/prepare.sh {patches|prepare-config|configure}' ;;
esac
