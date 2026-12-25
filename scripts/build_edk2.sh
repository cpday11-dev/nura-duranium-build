#!/usr/bin/env bash
# Build LK-chainloaded EDK2 / Project Mu UEFI (cpday11-dev/Mu-Silicium) for
# Coolpad CPDAY11 (MT6789) and export Android Boot Header v4 boot_edk2_*.img
# and vendor_boot_edk2.img into $WORKSPACE/edk2_out.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
WORKSPACE="${WORKSPACE:-$REPO_ROOT/workspace}"
EDK2_DIR="${EDK2_DIR:-$WORKSPACE/Mu-Silicium}"
OUT_DIR="${OUT_DIR:-$WORKSPACE/edk2_out}"
VENV_DIR="${VENV_DIR:-$WORKSPACE/.edk2-venv}"
KERNEL_DTB="${KERNEL_DTB:-}"
DTB_IMG="${DTB_IMG:-}"

[ -d "$EDK2_DIR" ] || { echo "ERROR: Mu-Silicium directory not found at $EDK2_DIR (run setup_workspace.sh first)" >&2; exit 1; }

# Prepare isolated Python virtual environment for Project Mu stuart tools
if [ ! -x "$VENV_DIR/bin/python3" ]; then
	echo "=== Creating EDK2 Python venv at $VENV_DIR ==="
	python3 -m venv "$VENV_DIR"
fi
if ! "$VENV_DIR/bin/python3" -c "import edk2toolext, coloredlogs" >/dev/null 2>&1; then
	echo "=== Installing Project Mu Python requirements ==="
	"$VENV_DIR/bin/pip" install -r "$EDK2_DIR/pip-requirements.txt"
fi

# Auto-extract DTBs from the built kernel APK if not explicitly provided
if [ -z "$KERNEL_DTB" ] || [ -z "$DTB_IMG" ]; then
	KAPK="$(ls -1t "$WORKSPACE/work/packages/edge/aarch64"/linux-postmarketos-mediatek-g99-*.apk 2>/dev/null | head -n 1 || true)"
	if [ -n "$KAPK" ]; then
		mkdir -p "$OUT_DIR"
		if [ -z "$KERNEL_DTB" ]; then
			tar -xzf "$KAPK" -O boot/dtbs/mediatek/mt6789-coolpad-cpday11.dtb 2>/dev/null > "$OUT_DIR/mt6789-coolpad-cpday11.dtb" || true
			[ -s "$OUT_DIR/mt6789-coolpad-cpday11.dtb" ] && KERNEL_DTB="$OUT_DIR/mt6789-coolpad-cpday11.dtb"
		fi
		if [ -z "$DTB_IMG" ]; then
			tar -xzf "$KAPK" -O boot/dtbs/mediatek/mt6789-coolpad-cpday11-dtimg.dtb 2>/dev/null > "$OUT_DIR/mt6789-coolpad-cpday11-dtimg.dtb" || true
			[ -s "$OUT_DIR/mt6789-coolpad-cpday11-dtimg.dtb" ] && DTB_IMG="$OUT_DIR/mt6789-coolpad-cpday11-dtimg.dtb"
		fi
	fi
fi

if [ "$#" -eq 0 ]; then
	set -- RELEASE
fi

OUT_DIR="$OUT_DIR" \
VENV_DIR="$VENV_DIR" \
KERNEL_DTB="$KERNEL_DTB" \
DTB_IMG="$DTB_IMG" \
	"$EDK2_DIR/build_cpday11.sh" "$@"
