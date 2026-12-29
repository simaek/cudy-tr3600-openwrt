#!/usr/bin/env bash
set -euo pipefail
shopt -s nullglob
export LC_ALL=C

fail() {
    printf 'Error: %s\n' "$*" >&2
    exit 1
}

[[ $# == 2 ]] || fail 'Usage: build-apks.sh SDK_DIR OUTPUT_DIR'
package_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
mkdir -p "$2"
output_dir=$(cd "$2" && pwd)
cd "$1"

cp "$package_dir/feeds.conf" feeds.conf
if [[ -d "$package_dir/local" ]]; then
    printf '\nsrc-link local %s\n' "$package_dir/local" >> feeds.conf
fi
feed_names=$(./scripts/feeds list -n)
[[ -n "$feed_names" ]] || fail 'No package feeds configured.'
mapfile -t package_feeds <<< "$feed_names"
printf '\n' >> feeds.conf
cat feeds.conf.default >> feeds.conf
./scripts/feeds update -a

cat > .config <<'EOF'
# CONFIG_ALL is not set
# CONFIG_ALL_KMODS is not set
# CONFIG_ALL_NONSHARED is not set
EOF

packages=()
targets=()
for feed in "${package_feeds[@]}"; do
    feed_patches=("$package_dir/patches/$feed/"*.patch)
    if (( ${#feed_patches[@]} > 0 )); then
        feed_repo=$(git -C "feeds/$feed" rev-parse --show-toplevel)
        for feed_patch in "${feed_patches[@]}"; do
            if ! git -C "$feed_repo" apply --reverse --check "$feed_patch" 2>/dev/null; then
                git -C "$feed_repo" apply "$feed_patch"
            fi
        done
        ./scripts/feeds update -i "$feed"
    fi

    index="feeds/$feed.index"
    [[ -s "$index" ]] || fail "Missing package index for feed '$feed'."
    package_names=$(awk '$1 == "Package:" {print $2}' "$index" | sort -u)
    [[ -n "$package_names" ]] || fail "Feed '$feed' defines no packages."
    mapfile -t feed_packages <<< "$package_names"
    packages+=("${feed_packages[@]}")
    ./scripts/feeds install -a -p "$feed"
    for recipe in package/feeds/"$feed"/*; do
        if [[ -f "$recipe/Makefile" ]]; then
            targets+=("$recipe/compile")
        fi
    done
done
(( ${#targets[@]} > 0 )) || fail 'No package build targets were installed.'

printf 'CONFIG_PACKAGE_%s=m\n' "${packages[@]}" >> .config
make defconfig
grep -qx 'CONFIG_USE_APK=y' .config || fail 'The selected SDK does not use APK.'
grep -qx 'CONFIG_PER_FEED_REPO=y' .config || fail 'The SDK does not split package output by feed.'
for package in "${packages[@]}"; do
    if ! grep -Fqx -e "CONFIG_PACKAGE_$package=m" -e "CONFIG_PACKAGE_$package=y" .config; then
        fail "Package '$package' was dropped by defconfig. Check its dependencies and target constraints."
    fi
done
make -j"$(nproc)" "${targets[@]}" V=s

for feed in "${package_feeds[@]}"; do
    apks=(bin/packages/*/"$feed"/*.apk)
    (( ${#apks[@]} > 0 )) || fail "No APKs were generated for feed '$feed'."
    for apk in "${apks[@]}"; do
        [[ ! -e "$output_dir/${apk##*/}" ]] || fail "Duplicate output '${apk##*/}'."
        cp -- "$apk" "$output_dir/"
    done
done
cd "$output_dir"
sha256sum -- *.apk > sha256sums
