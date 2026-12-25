# Coolpad CPDAY11 — Nura Duranium Build & Release Scripts

Clean, reproducible build, LK KVM patching, Android first-flash packaging, and Cloudflare R2 (`systemd-sysupdate`) OTA publishing scripts for **Nura Duranium (Mainline Linux 7.4)** on **Coolpad CPDAY11 (`MT6789`)**.

## Repository Layout

- `keys/cpday11-duranium-ota.pub.asc` — Public Ed25519 GPG key embedded in `/usr/lib/systemd/import-pubring.pgp` to verify `SHA256SUMS.gpg` on OTA updates.
- `scripts/setup_workspace.sh` — Clones `cpday11-dev/pmbootstrap`, `cpday11-dev/pmaports`, `cpday11-dev/edk2-mt6789`, and `cpday11-dev/u-boot-mtk-g99`, and creates an isolated `pmbootstrap.cfg`.
- `scripts/build_packages.sh` — Builds `linux-postmarketos-mediatek-g99`, `mesa-vulkan-panfrost` (host musl PanVK Valhall v9 JM for Mali-G57), `cable-uhid-bridge`, `discover` (`6.8.4-r1` with `systemd-sysupdate` progress/mobile Refresh fixes + `SystemdSysupdateNotifier`), `modemmanager`, `nura-oobe`, `nura-tricks`, `opengps-mtk`, `plasma-nm`, `plasma-mobile`, `postmarketos-ui-plasma-mobile`, `device-coolpad-cpday11` (`aarch64`), and invokes `build_panvk_glibc.sh`.
- `scripts/build_panvk_glibc.sh` — Reproducibly cross-compiles an Ubuntu 24.04 (`noble`, `GLIBC <= 2.39`) glibc `aarch64` `libvulkan_panfrost.so` + ICD manifest inside a cached `podman`/`docker` `ubuntu:24.04` builder container (with ABI gate checks) for Distrobox/Steam/DXVK containers.
- `scripts/build_edk2.sh` — Builds default LK-chainloaded EDK2 / Project Mu UEFI (`cpday11-dev/edk2-mt6789`, `BOOT_MODE=edk2`) and packs Android Boot Header v4 `boot_edk2_release.img` & `vendor_boot_edk2.img` into `workspace/edk2_out/`.
- `scripts/build_uboot.sh` — Cross-compiles legacy LK-chainloaded U-Boot (`BOOT_MODE=uboot`) and packs Android Boot Header v4 `boot_uboot.img` & `vendor_boot_uboot.img`.
- `scripts/build_duranium.sh` — Builds the 9.00 GiB nested-GPT `super_duranium.img`, MTK-fastboot-safe `super_duranium.simg`, UKI, and signed split `systemd-sysupdate` OTA artifacts (`.raw.zst` + `.efi` + `SHA256SUMS` + `SHA256SUMS.gpg`).
- `scripts/patch_lk_kvm.py` — Reproducibly applies the verified 4-byte EL2 `hyp_unmap -> ret` patch to stock MediaTek LK (`lk_a.img`) to enable KVM VHE virtualization.
- `scripts/package_first_flash.sh` — Packages the full Android → Nura Duranium first-flash ZIP (default `BOOT_MODE=edk2`: patched `lk.img`, EDK2 UEFI `boot_edk2.img` + `vendor_boot_edk2.img`, `vbmeta*`, `dtbo.img`, `init_boot.img`, `super_duranium.simg`, `userdata_init.img`, and `flash_nura.sh`/`.bat`; set `BOOT_MODE=uboot` for legacy U-Boot).
- `scripts/publish_ota_r2.sh` — Uploads signed OTA artifacts and first-flash releases to Cloudflare R2 (`https://cpday11-ota.hcgstudio.com`).

## Quick Start

```bash
# 1. Initialize clean workspace
./scripts/setup_workspace.sh

# 2. Build all aarch64 packages
./scripts/build_packages.sh

# 3. Build EDK2 UEFI boot/vendor_boot images (default; or ./scripts/build_uboot.sh for legacy U-Boot)
./scripts/build_edk2.sh

# 4. Build Duranium super image + split OTA artifacts
sudo OTA_GPG_HOME=/path/to/ota-gpg ./scripts/build_duranium.sh 20261226.0303

# 5. Patch stock LK for KVM EL2 and package Android first-flash ZIP (default: EDK2 UEFI)
./scripts/patch_lk_kvm.py /path/to/stock_lk_a.img /tmp/lk_kvm.img
LK_KVM_IMG=/tmp/lk_kvm.img VBMETA_DIR=/path/to/vbmeta_dir ./scripts/package_first_flash.sh 20261226.0303
```

See [cpday11-dev/docs](https://github.com/cpday11-dev/docs) for full flashing and build documentation.
