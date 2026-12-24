#!/usr/bin/env bash
# Assemble the complete Android -> Nura Duranium first-flash fastboot bundle
# (including the KVM-enabled modified LK image, EDK2/UEFI boot/vendor_boot
# images, AVB-disabled vbmeta*, empty dtbo/init_boot, super_duranium.simg,
# userdata_init.img, and cross-platform flash_nura.sh / flash_nura.bat scripts).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
WORKSPACE="${WORKSPACE:-$REPO_ROOT/workspace}"
DURANIUM_OUT="${DURANIUM_OUT:-$WORKSPACE/duranium_out/out}"
BOOT_MODE="${BOOT_MODE:-edk2}"
EDK2_OUT="${EDK2_OUT:-$WORKSPACE/edk2_out}"
UBOOT_OUT="${UBOOT_OUT:-$WORKSPACE/uboot_out}"
LK_KVM_IMG="${LK_KVM_IMG:-}"
VBMETA_DIR="${VBMETA_DIR:-}"
VER="${1:-$(awk '/^Version:/{print $2}' "$DURANIUM_OUT/MANIFEST.txt")}"
STAGE_DIR="${STAGE_DIR:-$WORKSPACE/release_first_flash_${VER}}"
BUNDLE_ZIP="${BUNDLE_ZIP:-$WORKSPACE/nura-duranium-cpday11-${VER}-first-flash.zip}"

[ -n "$VER" ] || { echo "ERROR: Could not determine build version" >&2; exit 1; }
[ -f "$LK_KVM_IMG" ] || { echo "ERROR: Set LK_KVM_IMG=/path/to/lk_kvm.img (generate via patch_lk_kvm.py)" >&2; exit 1; }
[ -d "$VBMETA_DIR" ] || { echo "ERROR: Set VBMETA_DIR=/path/to/dir-with-vbmeta*.img" >&2; exit 1; }

case "$BOOT_MODE" in
	edk2)
		BOOT_SRC="$EDK2_OUT/boot_edk2_release.img"
		[ -f "$BOOT_SRC" ] || BOOT_SRC="$EDK2_OUT/boot_edk2.img"
		VENDOR_BOOT_SRC="$EDK2_OUT/vendor_boot_edk2.img"
		BOOT_NAME="boot_edk2.img"
		VENDOR_BOOT_NAME="vendor_boot_edk2.img"
		BOOT_LABEL="LK-chainloaded EDK2 UEFI (Project Mu / Silicium)"
		;;
	uboot)
		BOOT_SRC="$UBOOT_OUT/boot_uboot.img"
		VENDOR_BOOT_SRC="$UBOOT_OUT/vendor_boot_uboot.img"
		BOOT_NAME="boot_uboot.img"
		VENDOR_BOOT_NAME="vendor_boot_uboot.img"
		BOOT_LABEL="LK-chainloaded U-Boot"
		;;
	*)
		echo "ERROR: Unsupported BOOT_MODE='$BOOT_MODE' (expected 'edk2' or 'uboot')" >&2
		exit 1
		;;
esac

for f in \
	"$DURANIUM_OUT/super_duranium.simg" \
	"$DURANIUM_OUT/dtbo.img" \
	"$DURANIUM_OUT/init_boot.img" \
	"$BOOT_SRC" \
	"$VENDOR_BOOT_SRC" \
	"$VBMETA_DIR/vbmeta.img" \
	"$VBMETA_DIR/vbmeta_system.img" \
	"$VBMETA_DIR/vbmeta_vendor.img"; do
	[ -f "$f" ] || { echo "ERROR: Required file missing: $f" >&2; exit 1; }
done

rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR"

cp -f "$LK_KVM_IMG"                       "$STAGE_DIR/lk.img"
cp -f "$BOOT_SRC"                         "$STAGE_DIR/$BOOT_NAME"
cp -f "$VENDOR_BOOT_SRC"                  "$STAGE_DIR/$VENDOR_BOOT_NAME"
cp -f "$DURANIUM_OUT/dtbo.img"            "$STAGE_DIR/dtbo.img"
cp -f "$DURANIUM_OUT/init_boot.img"       "$STAGE_DIR/init_boot.img"
cp -f "$VBMETA_DIR/vbmeta.img"            "$STAGE_DIR/vbmeta.img"
cp -f "$VBMETA_DIR/vbmeta_system.img"     "$STAGE_DIR/vbmeta_system.img"
cp -f "$VBMETA_DIR/vbmeta_vendor.img"     "$STAGE_DIR/vbmeta_vendor.img"
cp -f "$DURANIUM_OUT/super_duranium.simg" "$STAGE_DIR/super_duranium.simg"
cp -f "$DURANIUM_OUT/MANIFEST.txt"        "$STAGE_DIR/MANIFEST.txt"
printf 'Bootloader: %s (%s + %s)\n' "$BOOT_LABEL" "$BOOT_NAME" "$VENDOR_BOOT_NAME" >> "$STAGE_DIR/MANIFEST.txt"

# Generate 64 KiB first-flash userdata sentinel image.
# On first boot, initrd `cpday11-userdata-init` sees this sentinel and creates
# a fresh per-device random LUKS2 volume + full ext4 filesystem sized to the
# device's actual userdata partition cleanly.
python3 - "$STAGE_DIR/userdata_init.img" <<'PY'
import sys
buf = bytearray(65536)
magic = b"CPDAY11_DURANIUM_INIT_USERDATA\n"
buf[:len(magic)] = magic
open(sys.argv[1], "wb").write(buf)
PY

cat > "$STAGE_DIR/flash_nura.sh" <<EOF
#!/usr/bin/env bash
# First-flash installer: Android / PixelOS -> Nura Duranium (Coolpad CPDAY11)
set -euo pipefail

DIR="\$(cd "\$(dirname "\${BASH_SOURCE[0]}")" && pwd)"
cd "\$DIR"

echo "================================================================"
echo "  Coolpad CPDAY11 — Nura Duranium First-Flash Installer"
echo "================================================================"
echo "WARNING: This will replace Android super, boot partitions, LK"
echo "         (with KVM EL2 patch), and WIPE userdata!"
echo "Make sure you have backed up personal data and are in fastboot."
echo ""
if [ "\${YES:-0}" != "1" ]; then
	read -r -p "Type YES to continue: " ans
	[ "\$ans" = "YES" ] || { echo "Aborted."; exit 1; }
fi

echo "==> Checking fastboot device..."
fastboot devices
SLOT="\$(fastboot getvar current-slot 2>&1 | awk -F': ' '/current-slot/{print \$2}' | tr -d '\\r\\n ')"
[ -n "\$SLOT" ] || SLOT="a"
echo "==> Active slot: _\$SLOT"

echo "==> [1/6] Flashing KVM-enabled LK to both lk_a and lk_b..."
fastboot flash lk_a lk.img
fastboot flash lk_b lk.img

echo "==> [2/6] Disabling AVB verification on vbmeta_\${SLOT}..."
fastboot --disable-verity --disable-verification flash "vbmeta_\${SLOT}" vbmeta.img
fastboot --disable-verity --disable-verification flash "vbmeta_system_\${SLOT}" vbmeta_system.img
fastboot --disable-verity --disable-verification flash "vbmeta_vendor_\${SLOT}" vbmeta_vendor.img

echo "==> [3/6] Flashing ${BOOT_LABEL} + clean dtbo/init_boot to slot _\${SLOT}..."
fastboot flash "boot_\${SLOT}" ${BOOT_NAME}
fastboot flash "vendor_boot_\${SLOT}" ${VENDOR_BOOT_NAME}
fastboot flash "dtbo_\${SLOT}" dtbo.img
fastboot flash "init_boot_\${SLOT}" init_boot.img

echo "==> [4/6] Flashing Nura Duranium immutable super image (~2.0 GiB)..."
fastboot flash super super_duranium.simg

echo "==> [5/6] Initializing userdata for first-boot per-device LUKS2..."
fastboot erase userdata
fastboot flash userdata userdata_init.img

echo "==> [6/6] Rebooting into Nura Duranium..."
fastboot reboot
echo "Done! First boot initializes LUKS2 on userdata (~5s) then opens Nura OOBE."
EOF
chmod +x "$STAGE_DIR/flash_nura.sh"

cat > "$STAGE_DIR/flash_nura.bat" <<EOF
@echo off
setlocal enabledelayedexpansion
cd /d "%~dp0"

echo ================================================================
echo   Coolpad CPDAY11 - Nura Duranium First-Flash Installer
echo ================================================================
echo WARNING: This will replace Android super, boot partitions, LK
echo          (with KVM EL2 patch), and WIPE userdata!
echo Make sure you have backed up personal data and are in fastboot.
echo.
set /p ANS=Type YES to continue: 
if /I not "%ANS%"=="YES" (
    echo Aborted.
    exit /b 1
)

fastboot devices
set SLOT=a
for /f "tokens=2 delims=: " %%A in ('fastboot getvar current-slot 2^>^&1 ^| findstr /I "current-slot"') do set SLOT=%%A
echo Active slot: _%SLOT%

echo [1/6] Flashing KVM-enabled LK to both lk_a and lk_b...
fastboot flash lk_a lk.img || exit /b 1
fastboot flash lk_b lk.img || exit /b 1

echo [2/6] Disabling AVB verification on vbmeta_%SLOT%...
fastboot --disable-verity --disable-verification flash vbmeta_%SLOT% vbmeta.img || exit /b 1
fastboot --disable-verity --disable-verification flash vbmeta_system_%SLOT% vbmeta_system.img || exit /b 1
fastboot --disable-verity --disable-verification flash vbmeta_vendor_%SLOT% vbmeta_vendor.img || exit /b 1

echo [3/6] Flashing ${BOOT_LABEL} + clean dtbo/init_boot to slot _%SLOT%...
fastboot flash boot_%SLOT% ${BOOT_NAME} || exit /b 1
fastboot flash vendor_boot_%SLOT% ${VENDOR_BOOT_NAME} || exit /b 1
fastboot flash dtbo_%SLOT% dtbo.img || exit /b 1
fastboot flash init_boot_%SLOT% init_boot.img || exit /b 1

echo [4/6] Flashing Nura Duranium immutable super image...
fastboot flash super super_duranium.simg || exit /b 1

echo [5/6] Initializing userdata for first-boot per-device LUKS2...
fastboot erase userdata || exit /b 1
fastboot flash userdata userdata_init.img || exit /b 1

echo [6/6] Rebooting into Nura Duranium...
fastboot reboot
echo Done! First boot initializes LUKS2 on userdata then opens Nura OOBE.
pause
EOF

(
	cd "$STAGE_DIR"
	sha256sum lk.img "$BOOT_NAME" "$VENDOR_BOOT_NAME" dtbo.img init_boot.img \
		vbmeta.img vbmeta_system.img vbmeta_vendor.img super_duranium.simg userdata_init.img \
		flash_nura.sh flash_nura.bat MANIFEST.txt > SHA256SUMS.txt
)

rm -f "$BUNDLE_ZIP"
echo "=== Creating first-flash archive $BUNDLE_ZIP ==="
(cd "$(dirname "$STAGE_DIR")" && zip -1 -r "$BUNDLE_ZIP" "$(basename "$STAGE_DIR")")
(cd "$(dirname "$BUNDLE_ZIP")" && sha256sum "$(basename "$BUNDLE_ZIP")" > "$(basename "$BUNDLE_ZIP").sha256")

echo "=== First-Flash Package Ready ==="
ls -lh "$BUNDLE_ZIP" "${BUNDLE_ZIP}.sha256"
cat "${BUNDLE_ZIP}.sha256"
