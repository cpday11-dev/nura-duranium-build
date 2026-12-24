#!/usr/bin/env bash
# Build Coolpad CPDAY11 (MT6789) Nura Duranium 9.00 GiB `super` image AND
# systemd-sysupdate OTA artifacts:
#   - Nested 4096-byte-sector GPT inside Android UFS `super` (9,663,676,416 bytes):
#       1. ESP (512 MiB FAT32, LABEL=DURANIUMESP): systemd-bootaa64.efi + UKI
#       2. duranium_<ver>_vty (128 MiB dm-verity hash tree, 4K blocks)
#       3. duranium_<ver>_usr (4.0 GiB EROFS lz4 /usr, 4K blocks)
#       4. _empty (128 MiB Slot B usr-verity, NoAuto)
#       5. _empty (4.0 GiB Slot B usr, NoAuto)
#   - Split OTA files in $OUT/ota/:
#       - coolpad-cpday11_plasma-mobile_edge_<ver>.usr-arm64-verity.<vty-uuid>.raw.zst
#       - coolpad-cpday11_plasma-mobile_edge_<ver>.usr-arm64.<usr-uuid>.raw.zst
#       - coolpad-cpday11_plasma-mobile_edge_<ver>.efi
#       - SHA256SUMS (+ SHA256SUMS.gpg when OTA_GPG_HOME is set)
#       - latest.json
#       - eco.nura.duranium.cpday11.metainfo.xml (AppStream metadata for KDE Discover)
#   - Bare LUKS2 mutable root lives separately on Android UFS `userdata` (auto-sized
#     to the device's userdata partition), auto-initialized on-device on first boot
#     with a unique per-device key.
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
	echo "Run as root (e.g. sudo WORKSPACE=... $0 [version])" >&2
	exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
WORKSPACE="${WORKSPACE:-$REPO_ROOT/workspace}"
OUT_ROOT="${OUT_ROOT:-$WORKSPACE/duranium_out}"
WORK="$OUT_ROOT/work"
OUT="$OUT_ROOT/out"
OTA_OUT="$OUT/ota"

APK_STATIC="${APK_STATIC:-$WORKSPACE/work/apk.static}"
LOCAL_REPO="${LOCAL_REPO:-$WORKSPACE/work/packages/edge}"
APK_CACHE="${APK_CACHE:-$WORKSPACE/work/cache_apk_aarch64}"
PANVK_GLIBC_OUT="${PANVK_GLIBC_OUT:-$WORKSPACE/panvk_glibc_out}"
SKIP_PANVK_GLIBC="${SKIP_PANVK_GLIBC:-0}"
QEMU_STATIC="${QEMU_STATIC:-/usr/bin/qemu-aarch64-static}"
PUBKEY_ASC="${PUBKEY_ASC:-$REPO_ROOT/keys/cpday11-duranium-ota.pub.asc}"
OTA_GPG_HOME="${OTA_GPG_HOME:-}"
OTA_GPG_KEY="${OTA_GPG_KEY:-cpday11-dev}"
BUILD_OWNER="${BUILD_OWNER:-${SUDO_USER:-}}"

VER="${1:-$(date +%Y%m%d.%H%M)}"
DEVICE="coolpad-cpday11"
VARIANT="plasma-mobile"
RELEASE="edge"
IMAGE_ID="${DEVICE}_${VARIANT}_${RELEASE}"
SUPER_SIZE_BYTES=9663676416   # exact UFS `super` size: 0x240000 * 4096 = 9.00 GiB

BASE="$WORK/base"
INITRD="$WORK/initrd"
ASSETS="$WORK/boot_assets"
REPART_DIR="$WORK/repart.d"
ESP_MNT="$WORK/esp_mnt"

for req in "$APK_STATIC" "$QEMU_STATIC" "$PUBKEY_ASC"; do
	[ -e "$req" ] || { echo "FATAL: Missing required file: $req" >&2; exit 1; }
done
[ -d "$LOCAL_REPO" ] || { echo "FATAL: Local package repo missing: $LOCAL_REPO (run build_packages.sh first)" >&2; exit 1; }
if [ "$SKIP_PANVK_GLIBC" != "1" ]; then
	for req in "$PANVK_GLIBC_OUT/libvulkan_panfrost.so" "$PANVK_GLIBC_OUT/nura_panvk_icd.aarch64.json"; do
		[ -f "$req" ] || { echo "FATAL: Missing Ubuntu 24.04 glibc PanVK artifact: $req (run build_panvk_glibc.sh or build_packages.sh first)" >&2; exit 1; }
	done
fi

cleanup() {
	set +e
	if mountpoint -q "$ESP_MNT" 2>/dev/null; then
		umount "$ESP_MNT"
	fi
	if [ -n "${SUPER_LOOP:-}" ]; then
		losetup -d "$SUPER_LOOP" 2>/dev/null
	fi
	for mp in "$BASE/proc" "$BASE/sys" "$BASE/dev" "$INITRD/proc" "$INITRD/sys" "$INITRD/dev"; do
		if mountpoint -q "$mp" 2>/dev/null; then
			umount -l "$mp" 2>/dev/null
		fi
	done
}
trap cleanup EXIT

echo "=== Building Coolpad CPDAY11 Nura Duranium (version=$VER) ==="
rm -rf "$WORK" "$OTA_OUT"
mkdir -p "$BASE" "$INITRD" "$ASSETS" "$REPART_DIR" "$ESP_MNT" "$OUT" "$OTA_OUT"

setup_apk_root() {
	local root="$1"
	mkdir -p "$root/usr/bin" "$root/usr/lib" "$root/etc/apk" "$root/dev" "$root/proc" "$root/sys" "$root/tmp"
	ln -snf bin "$root/usr/sbin"
	ln -snf usr/bin "$root/bin"
	ln -snf usr/bin "$root/sbin"
	ln -snf usr/lib "$root/lib"
	cp -f "$QEMU_STATIC" "$root/usr/bin/qemu-aarch64-static"
	chmod 755 "$root/usr/bin/qemu-aarch64-static"
	cat > "$root/etc/apk/repositories" <<EOF
$LOCAL_REPO
http://mirror.nura.eco/postmarketos/extra-repos/systemd/main
http://mirror.nura.eco/postmarketos/main
http://cdn.alpinelinux.org/edge/main
http://cdn.alpinelinux.org/edge/community
http://cdn.alpinelinux.org/edge/testing
EOF
	if [ -f /etc/resolv.conf ]; then
		cp -L /etc/resolv.conf "$root/etc/resolv.conf"
	fi
	mount --bind /dev "$root/dev"
	mount -t proc proc "$root/proc"
	mount -t sysfs sysfs "$root/sys"
}

teardown_apk_root() {
	local root="$1"
	for mp in "$root/proc" "$root/sys" "$root/dev"; do
		if mountpoint -q "$mp" 2>/dev/null; then
			umount -l "$mp"
		fi
	done
	rm -f "$root/usr/bin/qemu-aarch64-static" "$root/etc/resolv.conf"
}

echo "=== [1/7] Installing Duranium base rootfs (aarch64) ==="
setup_apk_root "$BASE"

BASE_PKGS=(
	alpine-base
	postmarketos-duranium
	postmarketos-duranium-plasma
	systemd-boot
	systemd-efistub
	sudo-rs
	openssh-server
	device-coolpad-cpday11
	device-coolpad-cpday11-systemd
	device-coolpad-cpday11-duranium
	postmarketos-ui-plasma-mobile
	firefox
	mobile-config-firefox
	keepassxc
	keepassxc-browser
	keepassxc-firefox-manifest
	cable-uhid-bridge
	cable-uhid-bridge-systemd
	fido2
	dolphin
	kclock
	krecorder
	kweather
	plasma-camera
	plasma-dialer
	plasma-mobile-sounds
	plasma-phonebook
	spacebar
	ttyescape
	vvmplayer
	breeze-gtk
	cups
	discover
	flatpak
	kde-gtk-config
	kdeconnect
	plasma-keyboard
	nura-artwork-wallpapers
	tuned-ppd
	xdg-user-dirs
	font-droid
	font-droid-nonlatin
	font-twemoji
	lang
	evtest
	i2c-tools
	usbutils
	tmux
	vulkan-tools
	musl-locales
	font-noto
	font-noto-cjk
	font-noto-emoji
	qt6-qttranslations
	solid-lang
	solid5-lang
	baloo-lang
	gcr4-lang
)

"$APK_STATIC" \
	--arch aarch64 \
	--root "$BASE" \
	--cache-dir "$APK_CACHE" \
	--initdb \
	--allow-untrusted \
	add "${BASE_PKGS[@]}"

# Exclude mutable apk GUI backends and all non-Firefox web browsers
"$APK_STATIC" \
	--arch aarch64 \
	--root "$BASE" \
	--allow-untrusted \
	del --no-network \
		gnome-software-plugin-apk \
		discover-backend-apk \
		angelfish \
		angelfish-lang \
		falkon \
		falkon-lang \
		chromium \
		chromium-lang \
		konqueror \
		konqueror-lang \
		epiphany \
		epiphany-lang \
		firefox-esr \
		firefox-esr-intl 2>/dev/null || true

"$APK_STATIC" --arch aarch64 --root "$BASE" list --installed | sort > "$OUT/packages.txt"

# Enforce single-browser policy (Firefox only) and passkey stack presence
if grep -qE '^(angelfish|chromium|epiphany|falkon|firefox-esr|konqueror|librewolf|midori|qutebrowser)-' "$OUT/packages.txt"; then
	echo "FATAL: Unexpected non-Firefox browser found in rootfs!" >&2
	grep -E '^(angelfish|chromium|epiphany|falkon|firefox-esr|konqueror|librewolf|midori|qutebrowser)-' "$OUT/packages.txt" >&2
	exit 1
fi
for req_pkg in firefox mobile-config-firefox keepassxc keepassxc-browser keepassxc-firefox-manifest cable-uhid-bridge cable-uhid-bridge-systemd; do
	if ! grep -qE "^${req_pkg}-[0-9]" "$OUT/packages.txt"; then
		echo "FATAL: Required browser/passkey package missing from rootfs: $req_pkg" >&2
		exit 1
	fi
done

teardown_apk_root "$BASE"

echo "=== [2/7] Extracting boot assets & finalizing Duranium base /usr + confext ==="
KDIR="$(find "$BASE/usr/lib/modules" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
KVER="$(basename "$KDIR")"
echo "Detected kernel version: $KVER"

[ -f "$BASE/boot/linux.efi" ] || { echo "FATAL: /boot/linux.efi missing from kernel package!" >&2; exit 1; }
[ -f "$BASE/boot/dtbs/mediatek/mt6789-coolpad-cpday11.dtb" ] || { echo "FATAL: mt6789-coolpad-cpday11.dtb missing!" >&2; exit 1; }
[ -f "$BASE/usr/lib/systemd/boot/efi/systemd-bootaa64.efi" ] || { echo "FATAL: systemd-bootaa64.efi missing!" >&2; exit 1; }
[ -f "$BASE/usr/lib/systemd/boot/efi/linuxaa64.efi.stub" ] || { echo "FATAL: linuxaa64.efi.stub missing!" >&2; exit 1; }

cp -f "$BASE/boot/linux.efi" "$ASSETS/linux.efi"
cp -f "$BASE/boot/dtbs/mediatek/mt6789-coolpad-cpday11.dtb" "$ASSETS/mt6789-coolpad-cpday11.dtb"
cp -f "$BASE/usr/lib/systemd/boot/efi/systemd-bootaa64.efi" "$ASSETS/systemd-bootaa64.efi"
cp -f "$BASE/usr/lib/systemd/boot/efi/linuxaa64.efi.stub" "$ASSETS/linuxaa64.efi.stub"
if [ -f "$BASE/boot/dtbo.img" ]; then
	cp -f "$BASE/boot/dtbo.img" "$OUT/dtbo.img"
fi
if [ -f "$BASE/boot/init_boot.img" ]; then
	cp -f "$BASE/boot/init_boot.img" "$OUT/init_boot.img"
fi

# Stash cpday11 Duranium initrd units before finalizing base /etc into confext
mkdir -p "$ASSETS/cpday11_initrd"
cp -a "$BASE/usr/lib/device-coolpad-cpday11/cpday11-super-attach" "$ASSETS/cpday11_initrd/"
cp -a "$BASE/usr/lib/device-coolpad-cpday11/cpday11-userdata-init" "$ASSETS/cpday11_initrd/"
cp -a "$BASE/usr/lib/systemd/system/cpday11-super-loop.service" "$ASSETS/cpday11_initrd/"
cp -a "$BASE/usr/lib/systemd/system/cpday11-userdata-init.service" "$ASSETS/cpday11_initrd/"
cp -a "$BASE/usr/lib/systemd/system/systemd-repart.service.d" "$ASSETS/cpday11_initrd/"
cp -a "$BASE/usr/lib/systemd/system/dev-mapper-root.device.d" "$ASSETS/cpday11_initrd/"
cp -a "$BASE/usr/lib/systemd/system/dev-disk-by\\x2dpartlabel-userdata.device.d" "$ASSETS/cpday11_initrd/"
cp -a "$BASE/usr/lib/systemd/initrd-preset/85-device-coolpad-cpday11-duranium.preset" "$ASSETS/cpday11_initrd/"
cp -a "$BASE/usr/lib/udev/rules.d/90-cpday11-super.rules" "$ASSETS/cpday11_initrd/"

# Remove /boot contents from base tree (boot lives on ESP)
rm -rf "${BASE:?}/boot/"*

# Apply systemd system & user presets BEFORE moving /etc to confext
systemctl --root="$BASE" preset-all
systemctl --root="$BASE" --global preset-all
systemctl --root="$BASE" enable sshd.service 2>/dev/null || true

# Default timezone, locale, keymap, locked root, and container mirror preference (all customizable in Nura OOBE)
ln -snf ../usr/share/zoneinfo/Asia/Shanghai "$BASE/etc/localtime"
printf 'LANG=zh_CN.UTF-8\nLANGUAGE=zh_CN:zh\n' > "$BASE/etc/locale.conf"
printf 'KEYMAP=us\n' > "$BASE/etc/vconsole.conf"
sed -i 's/^root::/root:!:/' "$BASE/etc/shadow"
mkdir -p "$BASE/etc/nura-tricks"
printf 'tuna\n' > "$BASE/etc/nura-tricks/mirror-mode"

# Remove package manager state (immutable /usr)
rm -rf "$BASE/etc/apk" "$BASE/var/cache/apk" "$BASE/usr/lib/apk"
if [ -f "$BASE/usr/sbin/unix_chkpwd" ]; then
	chmod 4755 "$BASE/usr/sbin/unix_chkpwd"
fi

# Update /usr/lib/os-release
if [ ! -f "$BASE/usr/lib/os-release" ] && [ -f "$BASE/etc/os-release" ]; then
	cp -L "$BASE/etc/os-release" "$BASE/usr/lib/os-release"
fi
sed -i -E '/^(IMAGE_ID|IMAGE_VERSION|VARIANT_ID|BUILD_ID|CONFEXT_LEVEL|SYSEXT_LEVEL)=/d' "$BASE/usr/lib/os-release"
cat >> "$BASE/usr/lib/os-release" <<EOF
IMAGE_ID=$DEVICE
IMAGE_VERSION=$VER
VARIANT_ID=$VARIANT
BUILD_ID=cpday11-dev
CONFEXT_LEVEL=$VER
SYSEXT_LEVEL=$VER
EOF
ln -snf ../usr/lib/os-release "$BASE/etc/os-release"

# Ensure cpday11-dev OpenPGP binary keyring is installed for systemd-sysupdate
mkdir -p "$BASE/usr/lib/systemd"
gpg --dearmor < "$PUBKEY_ASC" > "$BASE/usr/lib/systemd/import-pubring.pgp"
cp -f "$BASE/usr/lib/systemd/import-pubring.pgp" "$OUT/import-pubring.pgp"

# Install Ubuntu 24.04 glibc PanVK v9 driver for Distrobox/Podman Steam & DXVK containers
PANVK_GLIBC_SHA256="skipped"
if [ "$SKIP_PANVK_GLIBC" != "1" ]; then
	install -Dm755 "$PANVK_GLIBC_OUT/libvulkan_panfrost.so" \
		"$BASE/usr/lib/nura-glibc-vulkan/libvulkan_panfrost.so"
	install -Dm644 "$PANVK_GLIBC_OUT/nura_panvk_icd.aarch64.json" \
		"$BASE/usr/share/nura-glibc-vulkan/nura_panvk_icd.aarch64.json"
	if [ -f "$PANVK_GLIBC_OUT/SHA256SUMS" ]; then
		install -Dm644 "$PANVK_GLIBC_OUT/SHA256SUMS" \
			"$BASE/usr/share/nura-glibc-vulkan/SHA256SUMS"
	fi
	PANVK_GLIBC_SHA256="$(sha256sum "$PANVK_GLIBC_OUT/libvulkan_panfrost.so" | awk '{print $1}')"
fi

# Generate sysusers.d and tmpfiles.d config for Alpine system users
mkdir -p "$BASE/usr/lib/sysusers.d" "$BASE/usr/lib/tmpfiles.d"
SYSUSERS_OUT="$BASE/usr/lib/sysusers.d/alpine-compat.conf"
TMPFILES_OUT="$BASE/usr/lib/tmpfiles.d/alpine-compat.conf"

SKIP_USERS="$(awk '/^u/ {print $2}' "$BASE"/usr/lib/sysusers.d/*.conf 2>/dev/null || true)"
SKIP_GROUPS="$(awk '/^[ug]/ {print $2}' "$BASE"/usr/lib/sysusers.d/*.conf 2>/dev/null || true)"
SKIP_MEMBERS="$(awk '/^m/ {print $2":"$3}' "$BASE"/usr/lib/sysusers.d/*.conf 2>/dev/null || true)"

printf '# Auto-generated by build_duranium.sh from buildroot passwd/group\n' | tee "$SYSUSERS_OUT" > "$TMPFILES_OUT"

while IFS=: read -r name _ _ gid gecos home shell; do
	[ -z "$name" ] && continue
	[ "$name" = "root" ] && continue
	printf '%s\n' "$SKIP_USERS" | grep -qxF "$name" && continue

	primary="$(awk -F: -v g="$gid" '$3==g {print $1; exit}' "$BASE/etc/group")"
	[ -z "$primary" ] && primary="$name"
	printf '%s\n' "$SKIP_GROUPS" | grep -qxF "$primary" || printf 'g %s -\n' "$primary" >> "$SYSUSERS_OUT"

	[ -z "$gecos" ] && gecos="-" || gecos="\"$gecos\""
	[ "$primary" = "$name" ] && id="-" || id="-:$primary"
	case "$home" in /var/*) ;; *) home="-" ;; esac
	case "$shell" in /sbin/nologin|/usr/sbin/nologin) shell="-" ;; esac

	printf 'u! %s %s %s %s %s\n' "$name" "$id" "$gecos" "$home" "$shell" >> "$SYSUSERS_OUT"
	if [ "$home" != "-" ] && [ ! -d "$BASE$home" ]; then
		printf 'd %s 0755 %s %s -\n' "$home" "$name" "$name" >> "$TMPFILES_OUT"
	fi
done < "$BASE/etc/passwd"

while IFS=: read -r group _ _ members; do
	[ -z "$members" ] && continue
	printf '%s\n' "$members" | tr ',' '\n' | while IFS= read -r member; do
		[ -z "$member" ] && continue
		printf '%s\n' "$SKIP_USERS" | grep -qxF "$member" && continue
		[ "$member" = "root" ] && continue
		[ "$member" = "$group" ] && continue
		printf '%s\n' "$SKIP_MEMBERS" | grep -qxF "$member:$group" && continue
		printf 'm %s %s\n' "$member" "$group" >> "$SYSUSERS_OUT"
	done
done < "$BASE/etc/group"

# Build base confext from /etc
rm -f "$BASE/etc/machine-id" \
	"$BASE/etc/hostname" \
	"$BASE/etc/passwd-" \
	"$BASE/etc/group-" \
	"$BASE/etc/shadow-" \
	"$BASE/etc/gshadow-" \
	"$BASE/etc/.pwd.lock"

mkdir -p "$BASE/usr/lib/confexts/duranium-base-config"
mv "$BASE/etc" "$BASE/usr/lib/confexts/duranium-base-config/etc"
mkdir -p "$BASE/usr/lib/confexts/duranium-base-config/etc/extension-release.d"
OS_ID="$(grep '^ID=' "$BASE/usr/lib/os-release" | head -n 1 | cut -d= -f2 | tr -d '"')"
cat > "$BASE/usr/lib/confexts/duranium-base-config/etc/extension-release.d/extension-release.duranium-base-config" <<EOF
ID=$OS_ID
CONFEXT_LEVEL=$VER
EOF
mkdir -p "$BASE/etc"

echo "=== [3/7] Building Duranium systemd initrd (aarch64) ==="
setup_apk_root "$INITRD"

INITRD_PKGS=(
	alpine-baselayout
	blkid
	busybox
	systemd
	systemd-udevd
	systemd-journald
	cryptsetup
	e2fsprogs-extra
	losetup
	mount
	partx
	umount
	util-linux-misc
	postmarketos-duranium-initramfs
)

"$APK_STATIC" \
	--arch aarch64 \
	--root "$INITRD" \
	--cache-dir "$APK_CACHE" \
	--initdb \
	--allow-untrusted \
	add "${INITRD_PKGS[@]}"

teardown_apk_root "$INITRD"

# Install cpday11 super-loop, first-boot LUKS2 userdata-init, repart-disable, and LUKS no-timeout units
install -Dm755 "$ASSETS/cpday11_initrd/cpday11-super-attach" \
	"$INITRD/usr/lib/device-coolpad-cpday11/cpday11-super-attach"
install -Dm644 "$ASSETS/cpday11_initrd/cpday11-super-loop.service" \
	"$INITRD/usr/lib/systemd/system/cpday11-super-loop.service"
install -Dm755 "$ASSETS/cpday11_initrd/cpday11-userdata-init" \
	"$INITRD/usr/lib/device-coolpad-cpday11/cpday11-userdata-init"
install -Dm644 "$ASSETS/cpday11_initrd/cpday11-userdata-init.service" \
	"$INITRD/usr/lib/systemd/system/cpday11-userdata-init.service"
cp -a "$ASSETS/cpday11_initrd/systemd-repart.service.d" "$INITRD/usr/lib/systemd/system/"
cp -a "$ASSETS/cpday11_initrd/dev-mapper-root.device.d" "$INITRD/usr/lib/systemd/system/"
cp -a "$ASSETS/cpday11_initrd/dev-disk-by\\x2dpartlabel-userdata.device.d" "$INITRD/usr/lib/systemd/system/"
install -Dm644 "$ASSETS/cpday11_initrd/85-device-coolpad-cpday11-duranium.preset" \
	"$INITRD/usr/lib/systemd/initrd-preset/85-device-coolpad-cpday11-duranium.preset"
install -Dm644 "$ASSETS/cpday11_initrd/90-cpday11-super.rules" \
	"$INITRD/usr/lib/udev/rules.d/90-cpday11-super.rules"

# Override /etc/crypttab to target Android UFS `userdata`
cat > "$INITRD/etc/crypttab" <<'EOF'
# Coolpad CPDAY11 Duranium: bare LUKS2 mutable root on Android UFS userdata
root	PARTLABEL=userdata	/dev/null	luks,keyfile-timeout=0
EOF

cp -f "$BASE/usr/lib/os-release" "$INITRD/usr/lib/os-release"
ln -snf ../usr/lib/os-release "$INITRD/etc/os-release"
ln -snf ../usr/lib/os-release "$INITRD/etc/initrd-release"
ln -snf usr/lib/systemd/systemd "$INITRD/init"

for pfile in "$INITRD"/usr/lib/systemd/initrd-preset/*.preset; do
	[ -f "$pfile" ] || continue
	while read -r action unit _; do
		case "$action" in
			enable)
				echo "  initrd enable: $unit"
				systemctl --root="$INITRD" enable "$unit" || true
				;;
			disable)
				echo "  initrd disable: $unit"
				systemctl --root="$INITRD" disable "$unit" 2>/dev/null || true
				;;
		esac
	done < "$pfile"
done

# Wire initrd debug USB gadget + telnet + buffyboard into emergency.target
mkdir -p "$INITRD/etc/systemd/system/emergency.target.wants"
for u in initramfs-usb-gadget.service initramfs-unudhcpd.service initramfs-telnetd.service initramfs-buffyboard.service; do
	if [ -f "$INITRD/usr/lib/systemd/system/$u" ]; then
		ln -sf "/usr/lib/systemd/system/$u" "$INITRD/etc/systemd/system/emergency.target.wants/$u"
	fi
done

rm -rf "$INITRD/etc/apk" "$INITRD/var/cache/apk" "$INITRD/usr/lib/apk" \
	"$INITRD/usr/share/doc" "$INITRD/usr/share/man" "$INITRD/usr/share/locale" \
	"$INITRD/etc/machine-id"

(
	cd "$INITRD"
	find . -mindepth 1 -print0 | LC_ALL=C sort -z | cpio --null --reproducible -o -H newc 2>/dev/null | gzip -9 > "$WORK/initrd.cpio.gz"
)
echo "Initrd built: $(du -h "$WORK/initrd.cpio.gz" | awk '{print $1}')"

echo "=== [4/7] Assembling 9.00 GiB 4K-sector super_duranium.img via systemd-repart ==="
cat > "$REPART_DIR/00-esp.conf" <<'EOF'
[Partition]
Type=esp
Label=DURANIUMESP
Format=vfat
SizeMinBytes=512M
SizeMaxBytes=512M
EOF

cat > "$REPART_DIR/10-usr-verity.conf" <<EOF
[Partition]
Type=usr-verity
Label=duranium_${VER}_vty
Verity=hash
VerityMatchKey=usr
VerityDataBlockSizeBytes=4096
VerityHashBlockSizeBytes=4096
SizeMinBytes=128M
SizeMaxBytes=128M
EOF

cat > "$REPART_DIR/11-usr.conf" <<EOF
[Partition]
Type=usr
Label=duranium_${VER}_usr
Format=erofs
CopyFiles=/usr:/
Verity=data
VerityMatchKey=usr
Compression=lz4
SizeMinBytes=4G
SizeMaxBytes=4G
EOF

cat > "$REPART_DIR/20-usr-verity.conf" <<'EOF'
[Partition]
Type=usr-verity
Label=_empty
NoAuto=1
SizeMinBytes=128M
SizeMaxBytes=128M
EOF

cat > "$REPART_DIR/21-usr.conf" <<'EOF'
[Partition]
Type=usr
Label=_empty
NoAuto=1
SizeMinBytes=4G
SizeMaxBytes=4G
EOF

rm -f "$OUT/super_duranium.img" "$OUT/repart.json"
SYSTEMD_REPART_MKFS_OPTIONS_EROFS="-b 4096" \
	systemd-repart \
		--empty=create \
		--size="$SUPER_SIZE_BYTES" \
		--sector-size=4096 \
		--architecture=arm64 \
		--root="$BASE" \
		--definitions="$REPART_DIR" \
		--json=pretty \
		--dry-run=no \
		"$OUT/super_duranium.img" > "$OUT/repart.json"

eval "$(python3 - "$OUT/repart.json" <<'PY'
import json, sys
arr = json.load(open(sys.argv[1]))
vty = [p for p in arr if p.get("type") == "usr-arm64-verity" and p.get("roothash")][0]
usr = [p for p in arr if p.get("type") == "usr-arm64" and p.get("roothash")][0]
print(f'ROOTHASH={usr["roothash"]}')
print(f'VTY_UUID={vty["uuid"]}')
print(f'VTY_OFFSET={vty["offset"]}')
print(f'VTY_SIZE={vty["raw_size"]}')
print(f'USR_UUID={usr["uuid"]}')
print(f'USR_OFFSET={usr["offset"]}')
print(f'USR_SIZE={usr["raw_size"]}')
PY
)"

echo "dm-verity usrhash: $ROOTHASH"
echo "  usr-verity UUID: $VTY_UUID (offset=$VTY_OFFSET size=$VTY_SIZE)"
echo "  usr        UUID: $USR_UUID (offset=$USR_OFFSET size=$USR_SIZE)"
printf '%s\n' "$ROOTHASH" > "$OUT/usrhash.txt"

echo "=== [5/7] Building UKI via ukify ==="
UKI_NAME="${IMAGE_ID}_${VER}.efi"
UKI_PATH="$OUT/$UKI_NAME"
# loglevel=5 (> CONSOLE_LOGLEVEL_QUIET=4) keeps fbcon console output clean without debug log spam.
# plymouth.enable=0 prevents plymouthd from taking over DRM/VT1 during switch-root and fighting fbcon / Nura OOBE.
CMDLINE="root=/dev/mapper/root rootfstype=ext4 rw usrhash=${ROOTHASH} mount.usr=/dev/mapper/usr mount.usrfstype=erofs mount.usrflags=ro systemd.gpt_auto=0 ramoops.mem_address=0x48090000 ramoops.mem_size=0xe0000 ramoops.pmsg_size=0x80000 ramoops.console_size=0x40000 ufshcd_core.poll_queues=0 mtk_printk_ctrl.disable_uart=1 plymouth.enable=0 pmos.nosplash loglevel=5 console=tty0"

ukify build \
	--linux="$ASSETS/linux.efi" \
	--initrd="$WORK/initrd.cpio.gz" \
	--stub="$ASSETS/linuxaa64.efi.stub" \
	--devicetree="$ASSETS/mt6789-coolpad-cpday11.dtb" \
	--os-release="@$BASE/usr/lib/os-release" \
	--uname="$KVER" \
	--efi-arch=aa64 \
	--cmdline="$CMDLINE" \
	--output="$UKI_PATH"

ukify inspect "$UKI_PATH"

echo "=== [6/7] Populating ESP, verifying dm-verity, and packing MTK-safe super_duranium.simg ==="
SUPER_LOOP="$(losetup --sector-size 4096 --partscan -f --show "$OUT/super_duranium.img")"
udevadm settle --timeout=10 2>/dev/null || sleep 1

fatlabel "${SUPER_LOOP}p1" DURANIUMESP 2>/dev/null || true
mount "${SUPER_LOOP}p1" "$ESP_MNT"
mkdir -p "$ESP_MNT/EFI/BOOT" "$ESP_MNT/EFI/Linux" "$ESP_MNT/loader"
cp -f "$ASSETS/systemd-bootaa64.efi" "$ESP_MNT/EFI/BOOT/BOOTAA64.EFI"
cp -f "$UKI_PATH" "$ESP_MNT/EFI/Linux/$UKI_NAME"
cat > "$ESP_MNT/loader/loader.conf" <<'EOF'
timeout 2
console-mode max
EOF
sync
find "$ESP_MNT" -maxdepth 3 -ls
umount "$ESP_MNT"

echo "Verifying dm-verity hash tree (p3 data vs p2 hash) against usrhash..."
veritysetup verify "${SUPER_LOOP}p3" "${SUPER_LOOP}p2" "$ROOTHASH"
echo "dm-verity VERIFICATION PASSED!"
sgdisk -p "$SUPER_LOOP"

losetup -d "$SUPER_LOOP"
SUPER_LOOP=""

# Build MTK-fastboot-safe Android sparse image (zero trailing DONT_CARE, zero internal DONT_CARE holes inside p1..p3)
python3 - "$OUT/super_duranium.img" "$OUT/super_duranium.simg" <<'PY'
import os, struct, sys

SRC, DST = sys.argv[1], sys.argv[2]
BLK = 4096
SPARSE_MAGIC = 0xED26FF3A
CHUNK_RAW = 0xCAC1
CHUNK_DONT_CARE = 0xCAC3
MAX_RAW_BLKS = 16384  # 64 MiB

size = os.path.getsize(SRC)
total_blks = size // BLK
zero_blk = b'\x00' * BLK

raw_ranges = [(0, 255), (total_blks - 8, total_blks - 1)]
with open(SRC, 'rb') as f:
    f.seek(BLK)
    hdr = f.read(92)
    part_lba = struct.unpack_from('<Q', hdr, 72)[0]
    num_parts, part_sz = struct.unpack_from('<II', hdr, 80)
    f.seek(part_lba * BLK)
    parts = []
    for i in range(min(3, num_parts)):
        ent = f.read(part_sz)
        fl, ll = struct.unpack_from('<QQ', ent, 32)
        if fl and ll >= fl:
            parts.append((i + 1, fl, ll))
    for idx, fl, ll in parts:
        last_nz = fl
        pos = ll
        while pos >= fl:
            start = max(fl, pos - 255)
            cnt = pos - start + 1
            f.seek(start * BLK)
            buf = f.read(cnt * BLK)
            if buf != b'\x00' * len(buf):
                for j in range(cnt - 1, -1, -1):
                    if buf[j*BLK:(j+1)*BLK] != zero_blk:
                        last_nz = start + j
                        break
                break
            pos = start - 1
        raw_ranges.append((fl, last_nz))

raw_ranges.sort()
merged = []
for s, e in raw_ranges:
    if merged and s <= merged[-1][1] + 1:
        merged[-1] = (merged[-1][0], max(merged[-1][1], e))
    else:
        merged.append((s, e))

chunks = []
cur = 0
for s, e in merged:
    if cur < s:
        chunks.append((CHUNK_DONT_CARE, cur, s - cur))
    b = s
    while b <= e:
        n = min(MAX_RAW_BLKS, e - b + 1)
        chunks.append((CHUNK_RAW, b, n))
        b += n
    cur = e + 1
assert cur == total_blks and chunks[-1][0] == CHUNK_RAW

with open(SRC, 'rb') as fin, open(DST, 'wb') as fout:
    fout.write(struct.pack('<IHHHHIIII', SPARSE_MAGIC, 1, 0, 28, 12, BLK, total_blks, len(chunks), 0))
    for ct, start_blk, nblks in chunks:
        if ct == CHUNK_RAW:
            fout.write(struct.pack('<HHII', CHUNK_RAW, 0, nblks, 12 + nblks * BLK))
            fin.seek(start_blk * BLK)
            rem = nblks * BLK
            while rem > 0:
                buf = fin.read(min(rem, 4 * 1024 * 1024))
                fout.write(buf)
                rem -= len(buf)
        else:
            fout.write(struct.pack('<HHII', CHUNK_DONT_CARE, 0, nblks, 12))
print(f"Packed MTK-safe sparse image {DST}: {os.path.getsize(DST)/1048576:.1f} MiB ({len(chunks)} chunks)")
PY

echo "=== [7/7] Generating systemd-sysupdate split OTA artifacts & SHA256SUMS ==="
VTY_OTA_NAME="${IMAGE_ID}_${VER}.usr-arm64-verity.${VTY_UUID}.raw.zst"
USR_OTA_NAME="${IMAGE_ID}_${VER}.usr-arm64.${USR_UUID}.raw.zst"

# Extract byte-exact partition slices and compress with zstd (matches sysupdate.d MatchPattern)
dd if="$OUT/super_duranium.img" bs=4M iflag=skip_bytes,count_bytes \
	skip="$VTY_OFFSET" count="$VTY_SIZE" status=none \
	| zstd -T0 -9 -q -o "$OTA_OUT/$VTY_OTA_NAME"

dd if="$OUT/super_duranium.img" bs=4M iflag=skip_bytes,count_bytes \
	skip="$USR_OFFSET" count="$USR_SIZE" status=none \
	| zstd -T0 -9 -q -o "$OTA_OUT/$USR_OTA_NAME"

cp -f "$UKI_PATH" "$OTA_OUT/$UKI_NAME"

# Round-trip verify decompressed split OTA images against dm-verity roothash
echo "Round-trip verifying split OTA .raw.zst images against dm-verity..."
mkdir -p "$WORK/ota_verify"
zstd -dc "$OTA_OUT/$VTY_OTA_NAME" > "$WORK/ota_verify/vty.raw"
zstd -dc "$OTA_OUT/$USR_OTA_NAME" > "$WORK/ota_verify/usr.raw"
veritysetup verify "$WORK/ota_verify/usr.raw" "$WORK/ota_verify/vty.raw" "$ROOTHASH"
rm -rf "$WORK/ota_verify"
echo "Split OTA .raw.zst dm-verity VERIFICATION PASSED!"

# Generate SHA256SUMS matching systemd-sysupdate expectations
(
	cd "$OTA_OUT"
	sha256sum "$VTY_OTA_NAME" "$USR_OTA_NAME" "$UKI_NAME" > SHA256SUMS
)

# Sign SHA256SUMS if OTA_GPG_HOME is provided, and verify against embedded import-pubring.pgp
if [ -n "$OTA_GPG_HOME" ] && [ -d "$OTA_GPG_HOME" ]; then
	echo "Signing OTA SHA256SUMS with GPG key ($OTA_GPG_KEY)..."
	GNUPGHOME="$OTA_GPG_HOME" gpg --batch --yes --armor --detach-sign \
		-u "$OTA_GPG_KEY" -o "$OTA_OUT/SHA256SUMS.gpg" "$OTA_OUT/SHA256SUMS"
	gpgv --keyring "$OUT/import-pubring.pgp" "$OTA_OUT/SHA256SUMS.gpg" "$OTA_OUT/SHA256SUMS"
	echo "OTA GPG SIGNATURE VERIFIED!"
else
	echo "NOTE: OTA_GPG_HOME not set; SHA256SUMS.gpg was not generated."
fi

cat > "$OTA_OUT/latest.json" <<EOF
{
  "device": "$DEVICE",
  "device_name": "Coolpad CPDAY11",
  "release": "$RELEASE",
  "ui": "$VARIANT",
  "version": "$VER",
  "kernel": "$KVER",
  "usrhash": "$ROOTHASH",
  "files": {
    "usr_verity": "$VTY_OTA_NAME",
    "usr": "$USR_OTA_NAME",
    "uki": "$UKI_NAME"
  }
}
EOF

RELEASE_DATE="$(printf '%s' "$VER" | sed -nE 's/^([0-9]{4})([0-9]{2})([0-9]{2}).*/\1-\2-\3/p')"
[ -n "$RELEASE_DATE" ] || RELEASE_DATE="$(date -u +%Y-%m-%d)"
cat > "$OTA_OUT/eco.nura.duranium.cpday11.metainfo.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<component type="operating-system">
  <id>eco.nura.duranium.cpday11</id>
  <name>Nura Duranium (Coolpad CPDAY11)</name>
  <name xml:lang="zh-CN">Nura Duranium 系统更新（酷派 CPDAY11）</name>
  <name xml:lang="zh-TW">Nura Duranium 系統更新（酷派 CPDAY11）</name>
  <summary>Immutable A/B Plasma Mobile operating system for Coolpad CPDAY11</summary>
  <summary xml:lang="zh-CN">面向酷派 CPDAY11 的不可变 A/B 分区 Plasma Mobile 操作系统</summary>
  <summary xml:lang="zh-TW">面向酷派 CPDAY11 的不可變 A/B 分割區 Plasma Mobile 作業系統</summary>
  <pkgname>host</pkgname>
  <metadata_license>CC0-1.0</metadata_license>
  <project_license>GPL-3.0-or-later</project_license>
  <description>
    <p>Nura Duranium is an immutable, dm-verity verified A/B operating system based on postmarketOS edge and Mainline Linux 7.4 for Coolpad CPDAY11 (MediaTek MT6789 / Helio G99), delivered via signed systemd-sysupdate OTA images.</p>
    <p xml:lang="zh-CN">Nura Duranium 是面向酷派 CPDAY11（联发科 MT6789 / Helio G99）的不可变操作系统，基于 postmarketOS edge 与主线 Linux 7.4，采用 dm-verity 校验与签名 A/B 分区 systemd-sysupdate OTA 更新。</p>
  </description>
  <url type="homepage">https://github.com/cpday11-dev/docs</url>
  <url type="bugtracker">https://github.com/cpday11-dev/nura-duranium-build/issues</url>
  <url type="vcs-browser">https://github.com/cpday11-dev/nura-duranium-build</url>
  <developer id="io.github.cpday11-dev">
    <name>cpday11-dev</name>
  </developer>
  <releases>
    <release version="$VER" date="$RELEASE_DATE" type="development">
      <description>
        <p>Nura Duranium system update $VER (Kernel $KVER) for Coolpad CPDAY11.</p>
        <p xml:lang="zh-CN">酷派 CPDAY11 Nura Duranium 系统更新 $VER（内核 $KVER）。</p>
      </description>
    </release>
  </releases>
  <content_rating type="oars-1.1"/>
</component>
EOF

cat > "$OUT/MANIFEST.txt" <<EOF
Coolpad CPDAY11 Nura Duranium Build
Version: $VER
Kernel: $KVER
Image ID: $IMAGE_ID
UKI: $UKI_NAME
usrhash: $ROOTHASH
usr-verity UUID: $VTY_UUID
usr UUID: $USR_UUID
panvk-glibc sha256: $PANVK_GLIBC_SHA256
cmdline: $CMDLINE
super_duranium.img size: $(stat -c%s "$OUT/super_duranium.img") bytes (4096-byte sectors)
EOF

(cd "$OUT" && sha256sum "$UKI_NAME" super_duranium.simg usrhash.txt > SHA256SUMS)

if [ -n "$BUILD_OWNER" ]; then
	chown -R "$BUILD_OWNER:$BUILD_OWNER" "$OUT_ROOT"
fi

echo "=== DONE! Artifacts in $OUT and $OTA_OUT ==="
ls -lh "$OUT" "$OTA_OUT"
