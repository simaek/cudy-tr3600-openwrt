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

prepare() {
    scripts/download.sh source
    scripts/prepare.sh patches
    scripts/download.sh feeds
    scripts/prepare.sh prepare-config
}

build_jobs() {
    local jobs=${BUILD_JOBS:-0}
    [[ "$jobs" =~ ^(0|[1-9][0-9]*)$ ]] || fail "BUILD_JOBS must be zero or a positive integer."
    if [[ "$jobs" == 0 ]]; then
        nproc
    else
        printf '%s\n' "$jobs"
    fi
}

run_make() {
    local phase=$1
    shift
    local jobs
    jobs=$(build_jobs)
    printf 'OpenWrt %s using %s jobs\n' "$phase" "$jobs"
    make -C "$source_dir" -j"$jobs" "$@"
}

mkdir -p "$logs_dir"
case "${1:-}" in
    prepare)   prepare 2>&1 | tee "$logs_dir/prepare.log" ;;
    configure) scripts/prepare.sh configure 2>&1 | tee "$logs_dir/configure.log" ;;
    download)
        (
            jobs=$(build_jobs)
            scripts/download.sh packages "$jobs"
        ) 2>&1 | tee "$logs_dir/download.log"
        ;;
    tools)     run_make tools tools/install 2>&1 | tee "$logs_dir/tools.log" ;;
    toolchain) run_make toolchain toolchain/install 2>&1 | tee "$logs_dir/toolchain.log" ;;
    compile)   run_make firmware BUILD_LOG=1 2>&1 | tee "$logs_dir/build.log" ;;
    collect)
        python3 scripts/collect.py "$source_dir" "$output_dir" "${OPENWRT_TAG#v}"
        ;;
    *)         fail 'Usage: scripts/build.sh {prepare|configure|download|tools|toolchain|compile|collect}' ;;
esac
