#!/usr/bin/env bash
# Build all Coolpad CPDAY11 Nura Duranium aarch64 packages via pmbootstrap.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKSPACE="${WORKSPACE:-$SCRIPT_DIR/../workspace}"
PMB="$WORKSPACE/pmb.sh"

[ -x "$PMB" ] || { echo "ERROR: $PMB not found. Run setup_workspace.sh first or set WORKSPACE=..." >&2; exit 1; }

echo "=== Building aarch64 packages (verifying APKBUILD sha512sums) ==="
"$PMB" -y build --lax --arch=aarch64 \
	linux-postmarketos-mediatek-g99 \
	mesa-vulkan-panfrost

# Use --no-cross for GCC/CMake/Meson userspace packages to avoid Alpine GCC 15
# crossdirect liblto_plugin.so mismatch on x86_64 hosts.
"$PMB" --no-cross -y build --lax --arch=aarch64 \
	modemmanager \
	nura-oobe \
	nura-tricks \
	plasma-nm \
	plasma-mobile

"$PMB" --no-cross -y build --lax --arch=aarch64 device-coolpad-cpday11

echo "=== Built packages in $WORKSPACE/work/packages/edge/aarch64 ==="
ls -lh "$WORKSPACE/work/packages/edge/aarch64"/*.apk
