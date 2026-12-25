#!/usr/bin/env bash
# Set up an isolated, reproducible Coolpad CPDAY11 Nura Duranium build workspace
# by cloning all cpday11-dev repositories and generating pmbootstrap.cfg.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKSPACE="${1:-${WORKSPACE:-$SCRIPT_DIR/workspace}}"
ORG_URL="${ORG_URL:-https://github.com/cpday11-dev}"

mkdir -p "$WORKSPACE"
WORKSPACE="$(cd "$WORKSPACE" && pwd)"

clone_or_update() {
	local repo="$1"
	local branch="$2"
	local dest="$WORKSPACE/$repo"
	if [ -d "$dest/.git" ]; then
		echo "==> Updating $repo ($branch)..."
		git -C "$dest" fetch origin "$branch"
		git -C "$dest" checkout "$branch"
		git -C "$dest" pull --ff-only origin "$branch"
	else
		echo "==> Cloning $ORG_URL/$repo.git ($branch)..."
		git clone --branch "$branch" --depth 1 "$ORG_URL/$repo.git" "$dest"
	fi
}

clone_or_update "pmbootstrap"    "cpday11"
clone_or_update "pmaports"       "cpday11"
clone_or_update "edk2-mt6789"    "cpday11"
clone_or_update "u-boot-mtk-g99" "cpday11-chainload"

# pmbootstrap checks for an upstream gitlab.nura.eco remote and reads upstream/main:channels.cfg
if ! git -C "$WORKSPACE/pmaports" remote | grep -qx "upstream"; then
	git -C "$WORKSPACE/pmaports" remote add upstream "https://gitlab.nura.eco/nura/pmaports.git"
fi
git -C "$WORKSPACE/pmaports" update-ref refs/remotes/upstream/main HEAD

cat > "$WORKSPACE/pmbootstrap.cfg" <<EOF
[pmbootstrap]
aports = $WORKSPACE/pmaports
boot_size = 512
ccache_size = 5G
device = coolpad-cpday11
extra_packages = evtest,i2c-tools,usbutils,tmux,vulkan-tools,lang,musl-locales,font-noto,font-noto-cjk,font-noto-emoji,qt6-qttranslations,solid-lang,solid5-lang,baloo-lang,gcr4-lang
hostname = coolpad-cpday11
is_default_channel = False
jobs = $(nproc)
kernel = stable
keymap =
locale = zh_CN.UTF-8
ssh_keys = False
sudo_timer = False
timezone = Asia/Shanghai
ui = plasma-mobile
ui_extras = False
user = user
work = $WORKSPACE/work

[providers]

[mirrors]
EOF

cat > "$WORKSPACE/pmb.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
WS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec python3 "$WS/pmbootstrap/pmbootstrap.py" -c "$WS/pmbootstrap.cfg" "$@"
EOF
chmod +x "$WORKSPACE/pmb.sh"

echo "=== Workspace ready at $WORKSPACE ==="
echo "Next steps:"
echo "  1. WORKSPACE=$WORKSPACE $SCRIPT_DIR/build_packages.sh"
echo "  2. WORKSPACE=$WORKSPACE $SCRIPT_DIR/build_edk2.sh   # (or build_uboot.sh for legacy U-Boot)"
echo "  3. sudo WORKSPACE=$WORKSPACE $SCRIPT_DIR/build_duranium.sh [VERSION]"
