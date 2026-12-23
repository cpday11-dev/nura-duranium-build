#!/usr/bin/env bash
# Build LK-chainloaded U-Boot for Coolpad CPDAY11 (MT6789) and pack Android
# Boot Header v4 boot_uboot.img + vendor_boot_uboot.img.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKSPACE="${WORKSPACE:-$SCRIPT_DIR/../workspace}"
UBOOT_DIR="${UBOOT_DIR:-$WORKSPACE/u-boot-mtk-g99}"
BUILD_DIR="${BUILD_DIR:-$UBOOT_DIR/build_cpday11}"
OUT_DIR="${OUT_DIR:-$WORKSPACE/uboot_out}"
CROSS_COMPILE="${CROSS_COMPILE:-aarch64-linux-gnu-}"
DTB_IMG="${DTB_IMG:-}"

# Auto-extract mt6789-coolpad-cpday11-dtimg.dtb from the built kernel APK if DTB_IMG is not provided
if [ -z "$DTB_IMG" ]; then
	KAPK="$(ls -1t "$WORKSPACE/work/packages/edge/aarch64"/linux-postmarketos-mediatek-g99-*.apk 2>/dev/null | head -n 1 || true)"
	if [ -n "$KAPK" ]; then
		mkdir -p "$OUT_DIR"
		tar -xzf "$KAPK" -O boot/dtbs/mediatek/mt6789-coolpad-cpday11-dtimg.dtb > "$OUT_DIR/mt6789-coolpad-cpday11-dtimg.dtb"
		DTB_IMG="$OUT_DIR/mt6789-coolpad-cpday11-dtimg.dtb"
	fi
fi

[ -f "$DTB_IMG" ] || { echo "ERROR: Could not locate mt6789-coolpad-cpday11-dtimg.dtb (build kernel package first or pass DTB_IMG=...)" >&2; exit 1; }
[ -d "$UBOOT_DIR" ] || { echo "ERROR: U-Boot directory not found at $UBOOT_DIR" >&2; exit 1; }

echo "=== Building U-Boot for Coolpad CPDAY11 ==="
make -C "$UBOOT_DIR" O="$BUILD_DIR" ARCH=arm CROSS_COMPILE="$CROSS_COMPILE" mt6789_coolpad_cpday11_defconfig
make -C "$UBOOT_DIR" O="$BUILD_DIR" ARCH=arm CROSS_COMPILE="$CROSS_COMPILE" -j"$(nproc)"

echo "=== Packing Android Boot Header v4 images ==="
BUILD_DIR="$BUILD_DIR" OUT_DIR="$OUT_DIR" DTB_IMG="$DTB_IMG" \
	"$UBOOT_DIR/pack_cpday11_bootimg.sh"
