#!/usr/bin/env bash
# Reproducibly cross-compile a glibc (aarch64-linux-gnu, Ubuntu 24.04 Noble ABI)
# libvulkan_panfrost.so (PanVK Valhall v9 JM / Mali-G57 + mainline panfrost DRM)
# for Distrobox / Podman Ubuntu 24.04 containers (Steam / DXVK / Proton / Vulkan).
#
# Reuses the exact pinned mali-panvk commit, sha512sum, and patch from
# $WORKSPACE/pmaports/temp/mesa-vulkan-panfrost/ so host musl and container
# glibc builds never drift.
#
# Output in $PANVK_GLIBC_OUT (default: $WORKSPACE/panvk_glibc_out):
#   - libvulkan_panfrost.so
#   - nura_panvk_icd.aarch64.json
#   - SHA256SUMS
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
WORKSPACE="${WORKSPACE:-$REPO_ROOT/workspace}"
PMAPORTS_PANVK="${PMAPORTS_PANVK:-$WORKSPACE/pmaports/temp/mesa-vulkan-panfrost}"
DISTFILES_DIR="${DISTFILES_DIR:-$WORKSPACE/work/cache_distfiles}"
PANVK_GLIBC_OUT="${PANVK_GLIBC_OUT:-$WORKSPACE/panvk_glibc_out}"
PANVK_GLIBC_WORK="${PANVK_GLIBC_WORK:-$WORKSPACE/panvk_glibc_work}"
BUILDER_IMAGE="${BUILDER_IMAGE:-localhost/cpday11-panvk-ubuntu2404-builder:v1}"
CONTAINER_RT="${CONTAINER_RT:-}"
FORCE_REBUILD="${FORCE_REBUILD:-0}"

if [ -z "$CONTAINER_RT" ]; then
	if command -v podman >/dev/null 2>&1; then
		CONTAINER_RT="podman"
	elif command -v docker >/dev/null 2>&1; then
		CONTAINER_RT="docker"
	else
		echo "FATAL: podman or docker is required to build Ubuntu 24.04 glibc PanVK." >&2
		exit 1
	fi
fi

APKBUILD="$PMAPORTS_PANVK/APKBUILD"
[ -f "$APKBUILD" ] || { echo "FATAL: Missing required file: $APKBUILD" >&2; exit 1; }

# Extract pinned repo URL, commit, and expected sha512 directly from pmaports APKBUILD
# (single source of truth so host musl and container glibc builds never drift).
REPO_URL="$(sed -nE 's/^url="([^"]+)"/\1/p' "$APKBUILD" | head -n 1)"
COMMIT="$(sed -nE 's/^_commit="([0-9a-f]{40})"/\1/p' "$APKBUILD" | head -n 1)"
TARBALL_NAME="mali-panvk-${COMMIT}.tar.gz"
TARBALL_URL="${REPO_URL%/}/archive/${COMMIT}.tar.gz"
TARBALL_SHA512="$(awk -v f="$TARBALL_NAME" '$2 == f { print $1; exit }' "$APKBUILD")"

if [ -z "$REPO_URL" ] || [ -z "$COMMIT" ] || [ -z "$TARBALL_SHA512" ]; then
	echo "FATAL: Failed to parse url / _commit / sha512sums from $APKBUILD" >&2
	exit 1
fi

PATCH_FILES=()
for p in "$PMAPORTS_PANVK"/*.patch; do
	[ -f "$p" ] && PATCH_FILES+=("$p")
done

INPUT_STAMP="$(
	{
		printf 'url=%s\n' "$TARBALL_URL"
		printf 'commit=%s\n' "$COMMIT"
		printf 'tarball_sha512=%s\n' "$TARBALL_SHA512"
		for p in "${PATCH_FILES[@]}"; do
			sha512sum "$p"
		done
		sha256sum "$BASH_SOURCE" | awk '{print "script_sha256="$1}'
	} | sha256sum | awk '{print $1}'
)"

if [ "$FORCE_REBUILD" != "1" ] &&
   [ -f "$PANVK_GLIBC_OUT/.build-stamp" ] &&
   [ "$(cat "$PANVK_GLIBC_OUT/.build-stamp" 2>/dev/null)" = "$INPUT_STAMP" ] &&
   [ -f "$PANVK_GLIBC_OUT/libvulkan_panfrost.so" ] &&
   [ -f "$PANVK_GLIBC_OUT/nura_panvk_icd.aarch64.json" ]; then
	echo "=== Ubuntu 24.04 glibc PanVK v9 up to date in $PANVK_GLIBC_OUT (stamp=${INPUT_STAMP:0:12}) ==="
	ls -lh "$PANVK_GLIBC_OUT/libvulkan_panfrost.so" "$PANVK_GLIBC_OUT/nura_panvk_icd.aarch64.json"
	exit 0
fi

mkdir -p "$PANVK_GLIBC_WORK" "$PANVK_GLIBC_OUT"

# Reuse pmbootstrap distfile cache when available, otherwise fetch into work dir
TARBALL_PATH="$DISTFILES_DIR/$TARBALL_NAME"
if [ ! -f "$TARBALL_PATH" ]; then
	TARBALL_PATH="$PANVK_GLIBC_WORK/$TARBALL_NAME"
	if [ ! -f "$TARBALL_PATH" ]; then
		echo "=== Downloading $TARBALL_NAME from $TARBALL_URL ==="
		curl -fSL "$TARBALL_URL" -o "${TARBALL_PATH}.tmp"
		mv -f "${TARBALL_PATH}.tmp" "$TARBALL_PATH"
	fi
fi

echo "=== Verifying source tarball sha512sum ==="
ACTUAL_TARBALL_SHA512="$(sha512sum "$TARBALL_PATH" | awk '{print $1}')"
if [ "$ACTUAL_TARBALL_SHA512" != "$TARBALL_SHA512" ]; then
	echo "FATAL: Tarball sha512 mismatch for $TARBALL_PATH" >&2
	exit 1
fi

# Build cached Ubuntu 24.04 (Noble) amd64 -> arm64 cross-compilation builder image if absent
if ! "$CONTAINER_RT" image exists "$BUILDER_IMAGE" 2>/dev/null; then
	echo "=== Building cached Ubuntu 24.04 cross-compiler image ($BUILDER_IMAGE) ==="
	CONTAINERFILE_DIR="$PANVK_GLIBC_WORK/containerfile"
	rm -rf "$CONTAINERFILE_DIR"
	mkdir -p "$CONTAINERFILE_DIR"
	cat > "$CONTAINERFILE_DIR/Containerfile" <<'EOF'
FROM docker.io/library/ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive

# Configure multiarch arm64 repositories cleanly alongside amd64
RUN set -eux; \
    dpkg --add-architecture arm64; \
    if [ -f /etc/apt/sources.list.d/ubuntu.sources ]; then \
        sed -i '/^Types:/a Architectures: amd64' /etc/apt/sources.list.d/ubuntu.sources; \
    fi; \
    cat > /etc/apt/sources.list.d/ubuntu-arm64.sources <<'SRC'
Types: deb
URIs: http://ports.ubuntu.com/ubuntu-ports/
Suites: noble noble-updates noble-security
Components: main universe
Architectures: arm64
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
SRC

RUN set -eux; \
    apt-get update -o Acquire::Retries=5; \
    apt-get install -y --no-install-recommends -o Acquire::Retries=5 \
        ca-certificates \
        curl \
        xz-utils \
        patch \
        file \
        bison \
        flex \
        build-essential \
        ninja-build \
        pkg-config \
        python3 \
        python3-pip \
        python3-mako \
        python3-yaml \
        python3-packaging \
        glslang-tools \
        libwayland-bin \
        llvm-20-dev \
        libclang-20-dev \
        clang-20 \
        libclc-20-dev \
        libllvmspirvlib-20-dev \
        libelf-dev \
        zlib1g-dev \
        libexpat1-dev \
        gcc-aarch64-linux-gnu \
        g++-aarch64-linux-gnu \
        binutils-aarch64-linux-gnu \
        libwayland-dev:arm64 \
        libx11-dev:arm64 \
        libx11-xcb-dev:arm64 \
        libxcb1-dev:arm64 \
        libxcb-dri3-dev:arm64 \
        libxcb-present-dev:arm64 \
        libxcb-xfixes0-dev:arm64 \
        libxcb-sync-dev:arm64 \
        libxcb-randr0-dev:arm64 \
        libxcb-shm0-dev:arm64 \
        libxshmfence-dev:arm64 \
        libxrandr-dev:arm64 \
        libxfixes-dev:arm64 \
        libelf-dev:arm64; \
    pip3 install --no-cache-dir --break-system-packages 'meson>=1.6.0,<2.0'; \
    rm -rf /var/lib/apt/lists/*
EOF
	"$CONTAINER_RT" build --arch amd64 -t "$BUILDER_IMAGE" -f "$CONTAINERFILE_DIR/Containerfile" "$CONTAINERFILE_DIR"
fi

echo "=== Preparing patched mali-panvk source tree ==="
SRC_DIR="$PANVK_GLIBC_WORK/src"
SUBPROJ_CACHE="$PANVK_GLIBC_WORK/subproject_cache"
mkdir -p "$SUBPROJ_CACHE"
rm -rf "$SRC_DIR"
mkdir -p "$SRC_DIR"
tar -xzf "$TARBALL_PATH" -C "$SRC_DIR" --strip-components=1
for p in "${PATCH_FILES[@]}"; do
	echo "Applying patch: $(basename "$p")"
	patch -d "$SRC_DIR" -p1 < "$p"
done

# Persist Meson wrap downloads across rebuilds
mkdir -p "$SRC_DIR/subprojects/packagecache"
cp -an "$SUBPROJ_CACHE"/. "$SRC_DIR/subprojects/packagecache/" 2>/dev/null || true

BUILD_SCRIPT="$PANVK_GLIBC_WORK/run_cross_build.sh"
cat > "$BUILD_SCRIPT" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

SRC=/work/src
HOSTB=/work/build-host
CROSSB=/work/build-arm64
OUT=/out
SUBCACHE=/work/subproject_cache

export PATH="/usr/lib/llvm-20/bin:$PATH"
JOBS="$(nproc)"

echo "=== [1/2] Building native x86_64 host tools (mesa_clc, vtn_bindgen2, panfrost_compile) ==="
rm -rf "$HOSTB" "$CROSSB"
meson setup "$HOSTB" "$SRC" \
	-Dbuildtype=debugoptimized \
	-Dmesa-clc=enabled \
	-Dprecomp-compiler=enabled \
	-Dpanfrost-rust=false \
	-Dvulkan-drivers=panfrost \
	-Dgallium-drivers= \
	-Dplatforms= \
	-Dllvm=enabled \
	-Dshared-llvm=enabled \
	-Dgles1=disabled \
	-Dgles2=disabled \
	-Degl=disabled \
	-Dglx=disabled \
	-Dgbm=disabled \
	-Dopengl=false \
	-Dgallium-rusticl=false \
	-Dgallium-va=disabled \
	-Dtools= \
	-Dvideo-codecs= \
	-Dperfetto=false \
	-Dvalgrind=disabled \
	-Dlibunwind=disabled \
	-Dlmsensors=disabled \
	-Dzstd=disabled \
	-Dallow-fallback-for=libdrm \
	--force-fallback-for=libdrm,expat,zlib \
	-Dlibdrm:default_library=static

ninja -C "$HOSTB" -j "$JOBS" \
	src/compiler/clc/mesa_clc \
	src/compiler/spirv/vtn_bindgen2 \
	src/panfrost/clc/panfrost_compile

mkdir -p "$HOSTB/bin"
cp -f \
	"$HOSTB/src/compiler/clc/mesa_clc" \
	"$HOSTB/src/compiler/spirv/vtn_bindgen2" \
	"$HOSTB/src/panfrost/clc/panfrost_compile" \
	"$HOSTB/bin/"
export PATH="$HOSTB/bin:$PATH"

echo "=== [2/2] Cross-compiling Ubuntu 24.04 (aarch64-linux-gnu) libvulkan_panfrost.so ==="
# Provide a wayland-scanner pkg-config wrapper pointing to Ubuntu 24.04's native scanner (1.22.0)
SCANNER_PC=/work/scanner-pc
mkdir -p "$SCANNER_PC"
cat > "$SCANNER_PC/wayland-scanner.pc" <<'PC'
wayland_scanner=/usr/bin/wayland-scanner

Name: Wayland Scanner
Description: Wayland scanner
Version: 1.22.0
PC

CROSS_FILE=/work/aarch64-ubuntu2404.ini
cat > "$CROSS_FILE" <<'INI'
[binaries]
c = 'aarch64-linux-gnu-gcc'
cpp = 'aarch64-linux-gnu-g++'
ar = 'aarch64-linux-gnu-ar'
strip = 'aarch64-linux-gnu-strip'
pkg-config = 'pkg-config'
wayland-scanner = '/usr/bin/wayland-scanner'

[built-in options]
c_args = ['-O2']
cpp_args = ['-O2']

[properties]
pkg_config_libdir = ['/usr/lib/aarch64-linux-gnu/pkgconfig', '/usr/share/pkgconfig']

[host_machine]
system = 'linux'
cpu_family = 'aarch64'
cpu = 'aarch64'
endian = 'little'
INI

meson setup "$CROSSB" "$SRC" \
	--cross-file "$CROSS_FILE" \
	-Dbuild.pkg_config_path="$SCANNER_PC" \
	-Dbuildtype=release \
	-Db_ndebug=true \
	-Db_lto=false \
	-Dprefix=/usr \
	-Dlibdir=lib/aarch64-linux-gnu \
	-Dplatforms=x11,wayland \
	-Dvulkan-drivers=panfrost \
	-Dgallium-drivers= \
	-Dvulkan-layers= \
	-Dpanfrost-rust=false \
	-Dtools= \
	-Dvideo-codecs= \
	-Dmesa-clc=system \
	-Dprecomp-compiler=system \
	-Dllvm=disabled \
	-Dzstd=disabled \
	-Dlmsensors=disabled \
	-Dperfetto=false \
	-Dvalgrind=disabled \
	-Dlibunwind=disabled \
	-Dxmlconfig=enabled \
	-Dshader-cache=enabled \
	-Dallow-kcmp=enabled \
	-Dxlib-lease=enabled \
	-Dglx=disabled \
	-Dgbm=disabled \
	-Degl=disabled \
	-Dopengl=false \
	-Dgles1=disabled \
	-Dgles2=disabled \
	-Dgallium-rusticl=false \
	-Dgallium-va=disabled \
	-Dbuild-tests=false \
	-Dallow-fallback-for=libdrm \
	--force-fallback-for=expat,libdrm,zlib,wayland-protocols \
	-Dlibdrm:default_library=static \
	-Dexpat:default_library=static \
	-Dzlib:default_library=static \
	-Dwayland-protocols:tests=false

ninja -C "$CROSSB" -j "$JOBS" \
	src/panfrost/vulkan/libvulkan_panfrost.so \
	src/panfrost/vulkan/panfrost_icd.aarch64.json

# Save downloaded wrap tarballs back to host cache
cp -an "$SRC/subprojects/packagecache"/. "$SUBCACHE/" 2>/dev/null || true

install -Dm755 "$CROSSB/src/panfrost/vulkan/libvulkan_panfrost.so" "$OUT/libvulkan_panfrost.so"
aarch64-linux-gnu-strip --strip-unneeded "$OUT/libvulkan_panfrost.so"

# Extract exact api_version generated by Mesa and emit container-side ICD manifest
python3 - "$CROSSB/src/panfrost/vulkan/panfrost_icd.aarch64.json" "$OUT/nura_panvk_icd.aarch64.json" <<'PY'
import json, sys
src = json.load(open(sys.argv[1], "r", encoding="utf-8"))
api_ver = src["ICD"]["api_version"]
out = {
    "ICD": {
        "api_version": api_ver,
        "library_arch": "64",
        "library_path": "/usr/local/lib/nura-panvk/libvulkan_panfrost.so",
    },
    "file_format_version": "1.0.1",
}
with open(sys.argv[2], "w", encoding="utf-8") as f:
    json.dump(out, f, indent=4)
    f.write("\n")
print(f"Generated nura_panvk_icd.aarch64.json (api_version={api_ver})")
PY
EOF
chmod +x "$BUILD_SCRIPT"

echo "=== Running Ubuntu 24.04 glibc PanVK v9 cross-build in $CONTAINER_RT ==="
"$CONTAINER_RT" run --rm --arch amd64 \
	-v "$PANVK_GLIBC_WORK:/work:Z" \
	-v "$PANVK_GLIBC_OUT:/out:Z" \
	"$BUILDER_IMAGE" \
	/work/run_cross_build.sh

echo "=== Verifying Ubuntu 24.04 ABI gate & ELF symbols ==="
SO="$PANVK_GLIBC_OUT/libvulkan_panfrost.so"
ICD="$PANVK_GLIBC_OUT/nura_panvk_icd.aarch64.json"

python3 - "$SO" "$ICD" <<'PY'
import json, re, subprocess, sys

so_path, icd_path = sys.argv[1], sys.argv[2]

def run_c(cmd):
    return subprocess.check_output(cmd, env={"LC_ALL": "C", "PATH": "/usr/bin:/bin"}, text=True)

hdr = run_c(["readelf", "-h", so_path])
assert "ELF64" in hdr and "AArch64" in hdr and "DYN" in hdr, f"Bad ELF header:\n{hdr}"

dyn = run_c(["readelf", "-d", so_path])
needed = re.findall(r"\(NEEDED\)\s+Shared library: \[([^\]]+)\]", dyn)
print("NEEDED libraries:", ", ".join(needed))

forbidden = ("libLLVM", "libdrm.so", "libexpat.so", "libz.so", "libzstd.so", "libSPIRV-Tools", "libdisplay-info", "libxcb-keysyms", "musl")
for lib in needed:
    for bad in forbidden:
        assert bad not in lib, f"Unexpected dynamic dependency for Ubuntu 24.04 / Steam portability: {lib}"

syms = run_c(["readelf", "--dyn-syms", "-W", so_path])
for req_sym in ("vk_icdGetInstanceProcAddr", "vk_icdNegotiateLoaderICDInterfaceVersion", "vk_icdGetPhysicalDeviceProcAddr"):
    assert req_sym in syms, f"Missing exported ICD symbol: {req_sym}"

ver_out = run_c(["readelf", "-V", so_path])
glibc_vers = [tuple(map(int, m.split("."))) for m in re.findall(r"Name: GLIBC_([0-9]+(?:\.[0-9]+)+)", ver_out)]
glibcxx_vers = [tuple(map(int, m.split("."))) for m in re.findall(r"Name: GLIBCXX_([0-9]+(?:\.[0-9]+)+)", ver_out)]
max_glibc = max(glibc_vers) if glibc_vers else (0,)
max_glibcxx = max(glibcxx_vers) if glibcxx_vers else (0,)
print("Max GLIBC version:", ".".join(map(str, max_glibc)))
print("Max GLIBCXX version:", ".".join(map(str, max_glibcxx)))
assert max_glibc <= (2, 39), f"GLIBC symbol version {max_glibc} exceeds Ubuntu 24.04 (2.39)!"
assert max_glibcxx <= (3, 4, 32), f"GLIBCXX symbol version {max_glibcxx} exceeds Ubuntu 24.04 (3.4.32)!"

raw = open(so_path, "rb").read()
for marker in (b"Mali-G57", b"DRM_IOCTL_PANFROST_SUBMIT (vtc) failed", b"continuing anyway"):
    assert marker in raw, f"Missing expected v9/DRM binary marker: {marker!r}"

icd = json.load(open(icd_path, "r", encoding="utf-8"))
assert icd["ICD"]["library_path"] == "/usr/local/lib/nura-panvk/libvulkan_panfrost.so"
assert icd["ICD"]["api_version"].startswith("1.4.")
print("ABI & ICD gate VERIFICATION PASSED!")
PY

(
	cd "$PANVK_GLIBC_OUT"
	sha256sum libvulkan_panfrost.so nura_panvk_icd.aarch64.json > SHA256SUMS
)
printf '%s\n' "$INPUT_STAMP" > "$PANVK_GLIBC_OUT/.build-stamp"

echo "=== DONE! Ubuntu 24.04 glibc PanVK v9 artifacts in $PANVK_GLIBC_OUT ==="
ls -lh "$PANVK_GLIBC_OUT/libvulkan_panfrost.so" "$PANVK_GLIBC_OUT/nura_panvk_icd.aarch64.json" "$PANVK_GLIBC_OUT/SHA256SUMS"
