#!/usr/bin/env python3
from pathlib import Path
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tarfile
import tempfile


TARGET = "mediatek/filogic"
PROFILE = "cudy_tr3600-v1"
DEVICES = {"cudy,tr3600-v1", "R126"}
IMAGE_LIMIT = 237824 * 1024


def verified_image(target_dir, images, image_type, filesystem, suffix):
    matches = [
        image for image in images
        if image["type"] == image_type and image.get("filesystem") == filesystem
    ]
    if len(matches) != 1:
        raise ValueError(f"Expected one {filesystem} {image_type} image, found {len(matches)}")

    metadata = matches[0]
    name = metadata["name"]
    if Path(name).name != name or not name.endswith(f"-{PROFILE}-{suffix}"):
        raise ValueError(f"Unexpected image filename: {name}")

    image = target_dir / name
    with image.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    size = image.stat().st_size
    if size == 0 or size != metadata["size"] or digest != metadata["sha256"]:
        raise ValueError(f"Image size or SHA-256 mismatch: {name}")
    return image, digest


def verify_release_rootfs(archive, root_member, source_dir, temporary):
    rootfs = temporary / "root.squashfs"
    with archive.extractfile(root_member) as source, rootfs.open("wb") as target:
        shutil.copyfileobj(source, target)

    extracted = temporary / "rootfs"
    unsquashfs = source_dir / "staging_dir/host/bin/unsquashfs4"
    subprocess.run([
        unsquashfs, "-no-progress", "-no-xattrs", "-d", extracted, rootfs,
        "etc/openwrt_release", "etc/apk/repositories.d/distfeeds.list", "etc/apk/keys",
    ], check=True)

    key_dir = extracted / "etc/apk/keys"
    key_name = os.environ["OPENWRT_APK_KEY"]
    if {path.name for path in key_dir.iterdir()} != {key_name}:
        raise ValueError("Unexpected APK trust keys in the firmware root filesystem")
    for path, expected in (
        (extracted / "etc/openwrt_release", os.environ["OPENWRT_RELEASE_SHA256"]),
        (extracted / "etc/apk/repositories.d/distfeeds.list", os.environ["OPENWRT_APK_REPOSITORIES_SHA256"]),
        (key_dir / key_name, os.environ["OPENWRT_APK_KEY_SHA256"]),
    ):
        if hashlib.sha256(path.read_bytes()).hexdigest() != expected:
            raise ValueError(f"Firmware {path.relative_to(extracted)} differs from the official release")


def verify_sysupgrade(image, source_dir, destination, release):
    if image.stat().st_size > IMAGE_LIMIT:
        raise ValueError("Sysupgrade image exceeds the device's UBI image limit")

    board_path = f"sysupgrade-{PROFILE}"
    with tarfile.open(image, "r:") as archive:
        for part in ("CONTROL", "kernel", "root"):
            member = archive.getmember(f"{board_path}/{part}")
            if not member.isfile() or member.size == 0:
                raise ValueError(f"Invalid sysupgrade tar member: {member.name}")
        verify_release_rootfs(archive, f"{board_path}/root", source_dir, destination.parent)

    fwtool = next(
        (tool for tool in source_dir.glob("staging_dir/host*/bin/fwtool") if tool.is_file()),
        None,
    )
    if fwtool is None:
        raise ValueError("The build did not produce a host fwtool binary")
    meta_path = destination / "sysupgrade-metadata.json"
    subprocess.run([fwtool, "-i", meta_path, image], check=True)
    metadata = json.loads(meta_path.read_text())
    if not DEVICES.issubset(metadata["supported_devices"]) or metadata["version"]["version"] != release:
        raise ValueError("Sysupgrade metadata does not match the TR3600 v1 and locked OpenWrt release")


def collect(source_dir, output_dir, release):
    target_dir = source_dir / "bin" / "targets" / TARGET
    profiles_file = target_dir / "profiles.json"
    profiles = json.loads(profiles_file.read_text())
    if profiles["target"] != TARGET or profiles["version_number"] != release:
        raise ValueError("Unexpected OpenWrt target or release")
    kernel = profiles["linux_kernel"]
    abi = "-".join(kernel[field] for field in ("version", "release", "vermagic"))
    expected_abi = os.environ["OPENWRT_KERNEL_ABI"]
    if abi != expected_abi:
        raise ValueError(f"Kernel ABI {abi} does not match the official kmod ABI {expected_abi}")
    if set(profiles["profiles"]) != {PROFILE}:
        raise ValueError("Expected firmware images only for the TR3600 v1 profile")
    profile = profiles["profiles"][PROFILE]
    if not DEVICES.issubset(profile["supported_devices"]):
        raise ValueError("TR3600 v1 device identifiers are missing from profiles.json")

    sysupgrade, sysupgrade_digest = verified_image(
        target_dir, profile["images"], "sysupgrade", "squashfs", "squashfs-sysupgrade.bin"
    )
    initramfs, initramfs_digest = verified_image(
        target_dir, profile["images"], "kernel", "initramfs", "initramfs-kernel.bin"
    )

    with tempfile.TemporaryDirectory(dir=output_dir) as temporary:
        bundle = Path(temporary) / "firmware"
        bundle.mkdir()
        verify_sysupgrade(sysupgrade, source_dir, bundle, release)
        release_prefix = profile["image_prefix"].removesuffix(f"-{PROFILE}")
        manifest = target_dir / f"{release_prefix}.manifest"
        for path in (sysupgrade, initramfs, manifest, profiles_file):
            shutil.copy2(path, bundle)
        for filename in (
            "config.buildinfo", "feeds.buildinfo", "version.buildinfo",
            f"{release_prefix}.bom.cdx.json", "kernel-debug.tar.zst",
        ):
            path = target_dir / filename
            if path.is_file():
                shutil.copy2(path, bundle)
        (bundle / "sha256sums").write_text(
            f"{sysupgrade_digest}  {sysupgrade.name}\n{initramfs_digest}  {initramfs.name}\n"
        )
        bundle.rename(output_dir / "firmware")
    print(f"Verified and collected both TR3600 v1 images in {output_dir / 'firmware'}")


if __name__ == "__main__":
    try:
        collect(Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3])
    except (KeyError, OSError, ValueError, tarfile.TarError, subprocess.CalledProcessError) as error:
        sys.exit(f"Firmware verification failed: {error}")
