#!/usr/bin/env bash
# Publish signed Nura Duranium systemd-sysupdate OTA artifacts (and optional
# first-flash bundle) to Cloudflare R2 (https://cpday11-ota.hcgstudio.com).
#
# Requires standard S3-compatible R2 environment variables:
#   R2_ENDPOINT          e.g. https://<account_id>.r2.cloudflarestorage.com
#   R2_BUCKET            default: cpday11-ota
#   AWS_ACCESS_KEY_ID    R2 S3 access key
#   AWS_SECRET_ACCESS_KEY R2 S3 secret key
set -euo pipefail

OTA_DIR="${1:-}"
FIRST_FLASH_ZIP="${2:-}"
R2_BUCKET="${R2_BUCKET:-cpday11-ota}"
R2_ENDPOINT="${R2_ENDPOINT:-}"
OTA_PREFIX="${OTA_PREFIX:-nura/duranium/coolpad-cpday11/edge/immutable/plasma-mobile}"
RELEASE_PREFIX="${RELEASE_PREFIX:-nura/duranium/releases}"

if [ -z "$OTA_DIR" ] || [ ! -f "$OTA_DIR/SHA256SUMS" ] || [ ! -f "$OTA_DIR/SHA256SUMS.gpg" ]; then
	echo "Usage: R2_ENDPOINT=... AWS_ACCESS_KEY_ID=... AWS_SECRET_ACCESS_KEY=... $0 <ota_dir> [first_flash.zip]" >&2
	echo "       ota_dir must contain signed SHA256SUMS, SHA256SUMS.gpg, and split OTA artifacts." >&2
	exit 1
fi
[ -n "$R2_ENDPOINT" ] || { echo "ERROR: R2_ENDPOINT is required" >&2; exit 1; }
command -v aws >/dev/null 2>&1 || { echo "ERROR: aws CLI is required for multipart R2 uploads" >&2; exit 1; }

upload_file() {
	local src="$1"
	local key="$2"
	local ct="$3"
	local cc="$4"
	echo "==> Uploading $(basename "$src") -> s3://$R2_BUCKET/$key"
	aws s3 cp "$src" "s3://$R2_BUCKET/$key" \
		--endpoint-url "$R2_ENDPOINT" \
		--content-type "$ct" \
		--cache-control "$cc"
}

# Upload versioned binary payloads first (immutable cache)
for f in "$OTA_DIR"/*.raw.zst "$OTA_DIR"/*.efi; do
	[ -f "$f" ] || continue
	upload_file "$f" "$OTA_PREFIX/$(basename "$f")" "application/octet-stream" "public, max-age=31536000, immutable"
done

# Upload signed manifests last (short/no-cache so devices immediately see new OTA)
upload_file "$OTA_DIR/SHA256SUMS"     "$OTA_PREFIX/SHA256SUMS"     "text/plain; charset=utf-8" "no-cache, max-age=60"
upload_file "$OTA_DIR/SHA256SUMS.gpg" "$OTA_PREFIX/SHA256SUMS.gpg" "application/pgp-signature" "no-cache, max-age=60"
if [ -f "$OTA_DIR/latest.json" ]; then
	upload_file "$OTA_DIR/latest.json" "$OTA_PREFIX/latest.json" "application/json" "no-cache, max-age=60"
fi
for f in "$OTA_DIR"/*.metainfo.xml; do
	[ -f "$f" ] || continue
	upload_file "$f" "$OTA_PREFIX/$(basename "$f")" "application/xml; charset=utf-8" "no-cache, max-age=60"
done

if [ -n "$FIRST_FLASH_ZIP" ] && [ -f "$FIRST_FLASH_ZIP" ]; then
	upload_file "$FIRST_FLASH_ZIP" "$RELEASE_PREFIX/$(basename "$FIRST_FLASH_ZIP")" "application/zip" "public, max-age=31536000, immutable"
	if [ -f "${FIRST_FLASH_ZIP}.sha256" ]; then
		upload_file "${FIRST_FLASH_ZIP}.sha256" "$RELEASE_PREFIX/$(basename "$FIRST_FLASH_ZIP").sha256" "text/plain; charset=utf-8" "no-cache, max-age=60"
	fi
fi

echo "=== Published cleanly to R2 bucket $R2_BUCKET ==="
