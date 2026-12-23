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
	modemmanager \
	nura-oobe \
	nura-tricks

"$PMB" -y build --lax --arch=aarch64 device-coolpad-cpday11

echo "=== Built packages in $WORKSPACE/work/packages/edge/aarch64 ==="
ls -lh "$WORKSPACE/work/packages/edge/aarch64"/*.apk
