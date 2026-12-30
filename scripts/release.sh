#!/bin/bash
# Builds, Developer ID signs, notarizes, staples, packages, and verifies Jarvis.app,
# the distributed DMG installer, and the Ed25519-signed in-app update archive.
#
# Required environment variables (supplied by CI `release` environment or local release shell):
#   APPLE_SIGNING_IDENTITY         Developer ID Application identity
#   APPLE_ID                       Apple ID for notarytool
#   APPLE_PASSWORD                 App-Specific Password for notarytool
#   APPLE_TEAM_ID                  Apple Team ID
#   UPDATER_SIGNING_PRIVATE_KEY    Jarvis Ed25519 private key (JSON or base64 PKCS8)
# Optional:
#   JARVIS_RELEASE_OUT             Output directory (default: .build/release)
set -euo pipefail
cd "$(dirname "$0")/.."

: "${APPLE_SIGNING_IDENTITY:?APPLE_SIGNING_IDENTITY is required}"
: "${APPLE_ID:?APPLE_ID is required}"
: "${APPLE_PASSWORD:?APPLE_PASSWORD is required}"
: "${APPLE_TEAM_ID:?APPLE_TEAM_ID is required}"
: "${UPDATER_SIGNING_PRIVATE_KEY:?UPDATER_SIGNING_PRIVATE_KEY is required}"

version=$(plutil -extract CFBundleShortVersionString raw native/Info.plist)
out="${JARVIS_RELEASE_OUT:-.build/release}"
mkdir -p "$out"

work=$(mktemp -d "${TMPDIR:-/tmp}/jarvis-release.XXXXXX")
cleanup() {
  if [[ -n "${mounted:-}" ]]; then
    hdiutil detach "$mounted" -quiet || true
  fi
  rm -rf "$work"
}
trap cleanup EXIT

auth=(--apple-id "$APPLE_ID" --password "$APPLE_PASSWORD" --team-id "$APPLE_TEAM_ID")

staple_with_retry() {
  local target="$1"
  for attempt in 1 2 3 4 5; do
    if xcrun stapler staple "$target"; then return 0; fi
    if [[ "$attempt" -lt 5 ]]; then
      echo "Stapling $target failed (attempt $attempt), retrying in 25s..."
      sleep 25
    fi
  done
  echo "Failed to staple ticket onto $target" >&2
  return 1
}

notarize_and_staple() {
  local submit_file="$1"
  local staple_target="$2"
  local result="$work/notary-$(basename "$submit_file").json"
  local rc=0
  xcrun notarytool submit "$submit_file" "${auth[@]}" \
    --wait --timeout 20m --output-format json > "$result" || rc=$?
  cat "$result"
  local status
  status=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("status",""))' "$result")
  if [[ "$rc" -ne 0 || "$status" != "Accepted" ]]; then
    local sub_id
    sub_id=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("id",""))' "$result")
    if [[ -n "$sub_id" ]]; then
      xcrun notarytool log "$sub_id" "${auth[@]}" || true
    fi
    echo "Notarization failed for $submit_file (status=$status)" >&2
    return 1
  fi
  staple_with_retry "$staple_target"
  xcrun stapler validate "$staple_target"
}

echo "==> 1. Building Jarvis.app (v${version})"
bash scripts/app.sh
app=".build/Jarvis.app"

echo "==> 2. Signing Jarvis.app with Developer ID & Hardened Runtime"
codesign --force --options runtime --timestamp \
  --entitlements native/Jarvis.entitlements \
  --sign "$APPLE_SIGNING_IDENTITY" "$app"
codesign --verify --deep --strict --verbose=2 "$app"

echo "==> 3. Notarizing & stapling Jarvis.app"
app_zip="$work/Jarvis-${version}.zip"
ditto -c -k --keepParent "$app" "$app_zip"
notarize_and_staple "$app_zip" "$app"
spctl --assess --type execute --verbose=2 "$app"

echo "==> 4. Creating & signing in-app update archive (.app.tar.gz)"
tarball="$out/Jarvis-${version}-arm64.app.tar.gz"
COPYFILE_DISABLE=1 tar -czf "$tarball" -C "$(dirname "$app")" "$(basename "$app")"

key_file="$work/updater-key.txt"
printf '%s' "$UPDATER_SIGNING_PRIVATE_KEY" > "$key_file"
chmod 600 "$key_file"

sig_json=$(node scripts/sign-update.mjs sign "$tarball" --key-file "$key_file")
sig_b64=$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["signature"])' "$sig_json")
sha_hex=$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["sha256"])' "$sig_json")
printf '%s\n' "$sig_b64" > "${tarball}.sig"
printf '%s\n' "$sha_hex" > "${tarball}.sha256"

# Extract public key from native/UpdaterKey.swift and cryptographically verify archive signature.
pub_b64=$(python3 -c 'import re; s=open("native/UpdaterKey.swift").read(); print(re.search(r"publicKeyBase64\s*=\s*\"([^\"]+)\"", s).group(1))')
node scripts/sign-update.mjs verify "$tarball" "$sig_b64" "$pub_b64"

echo "==> 5. Verifying unpacked update archive bundle"
unpacked="$work/unpacked-update"
mkdir -p "$unpacked"
tar -xzf "$tarball" -C "$unpacked"
codesign --verify --deep --strict --verbose=2 "$unpacked/Jarvis.app"
xcrun stapler validate "$unpacked/Jarvis.app"
spctl --assess --type execute --verbose=2 "$unpacked/Jarvis.app"

echo "==> 6. Building, signing, notarizing & verifying DMG installer"
dmg="$out/Jarvis-${version}-arm64.dmg"
rm -f "$dmg"
if command -v uvx >/dev/null 2>&1; then
  swift scripts/volume.swift "$work/volume-bg.tiff"
  uvx --from 'dmgbuild==2.0.0' dmgbuild -s scripts/volume.py \
    -D "app=$app" -D "art=$work/volume-bg.tiff" "Jarvis" "$dmg"
elif command -v dmgbuild >/dev/null 2>&1; then
  swift scripts/volume.swift "$work/volume-bg.tiff"
  dmgbuild -s scripts/volume.py -D "app=$app" -D "art=$work/volume-bg.tiff" "Jarvis" "$dmg"
else
  # Fallback clean APFS/UDZO DMG with Applications symlink if dmgbuild is unavailable.
  dmg_stage="$work/dmg-stage"
  mkdir -p "$dmg_stage"
  ditto "$app" "$dmg_stage/Jarvis.app"
  ln -s /Applications "$dmg_stage/Applications"
  hdiutil create -volname "Jarvis" -srcfolder "$dmg_stage" -ov -format UDZO "$dmg"
fi

codesign --force --timestamp --sign "$APPLE_SIGNING_IDENTITY" "$dmg"
codesign --verify --strict --verbose=2 "$dmg"
notarize_and_staple "$dmg" "$dmg"
spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"

echo "==> 7. Mounting DMG and verifying shipped Jarvis.app inside DMG"
mounted="$work/mounted-dmg"
mkdir -p "$mounted"
hdiutil attach -nobrowse -readonly -noautoopen -mountpoint "$mounted" "$dmg" >/dev/null
codesign --verify --deep --strict --verbose=2 "$mounted/Jarvis.app"
xcrun stapler validate "$mounted/Jarvis.app"
spctl --assess --type execute --verbose=2 "$mounted/Jarvis.app"
hdiutil detach "$mounted" -quiet
mounted=""

echo "==> Release artifacts verified cleanly:"
ls -lh "$out"
