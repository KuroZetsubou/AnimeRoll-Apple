#!/usr/bin/env bash
#
# build.sh — build the AnimeRoll iOS app and package it as a .ipa
#
# Usage:
#   ./build.sh [method]
#
#   method: unsigned (default) | development | ad-hoc | app-store | enterprise
#
#   - unsigned    -> unsigned IPA for sideloading (AltStore, TrollStore,
#                    or re-sign it later). No Apple account needed.
#   - development -> signed with your Apple ID (a free "Personal Team" works).
#   - ad-hoc      -> signed for a fixed device list (paid account).
#   - app-store   -> for App Store Connect / TestFlight.
#   - enterprise  -> in-house distribution (Apple Developer Enterprise Program).
#
# Requirements:
#   - Xcode (command line tools + full Xcode)
#   - xcodegen:  brew install xcodegen
#
# Overridable via environment variables:
#   SCHEME, CONFIGURATION, DEVELOPMENT_TEAM, EXPORT_METHOD

set -euo pipefail

# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------
PROJECT_NAME="AnimeRoll"
SCHEME="${SCHEME:-AnimeRoll}"
CONFIGURATION="${CONFIGURATION:-Release}"
EXPORT_METHOD="${1:-${EXPORT_METHOD:-unsigned}}"
DEVELOPMENT_TEAM="${DEVELOPMENT_TEAM:-}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT_DIR="${SCRIPT_DIR}/out"
DERIVED_DATA="${OUT_DIR}/DerivedData"
ARCHIVE_PATH="${OUT_DIR}/${PROJECT_NAME}.xcarchive"
EXPORT_DIR="${OUT_DIR}/ipa"
EXPORT_OPTIONS="${OUT_DIR}/ExportOptions.plist"

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!!\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31mError:\033[0m %s\n' "$*" >&2; exit 1; }

require() {
  command -v "$1" >/dev/null 2>&1 || die "missing '$1' — install it first (${2:-see README})."
}

# ---------------------------------------------------------------------------
# Pre-flight checks
# ---------------------------------------------------------------------------
case "${EXPORT_METHOD}" in
  unsigned|development|ad-hoc|app-store|enterprise) ;;
  *) die "unknown method '${EXPORT_METHOD}' (unsigned|development|ad-hoc|app-store|enterprise)";;
esac

require xcodebuild "install Xcode from the App Store and run 'xcode-select -s /Applications/Xcode.app'"
require xcodegen   "brew install xcodegen"

# ---------------------------------------------------------------------------
# Generate the Xcode project from project.yml (always, to stay in sync)
# ---------------------------------------------------------------------------
log "Generating Xcode project (xcodegen)…"
( cd "${SCRIPT_DIR}" && xcodegen generate )

# ---------------------------------------------------------------------------
# Clean previous artifacts
# ---------------------------------------------------------------------------
log "Cleaning previous artifacts…"
rm -rf "${DERIVED_DATA}" "${ARCHIVE_PATH}" "${EXPORT_DIR}"
mkdir -p "${EXPORT_DIR}"

# ---------------------------------------------------------------------------
# Unsigned build (sideload / re-sign later)
# ---------------------------------------------------------------------------
if [[ "${EXPORT_METHOD}" == "unsigned" ]]; then
  log "Building ${SCHEME} (${CONFIGURATION}) — no code signing…"
  xcodebuild \
    -project "${SCRIPT_DIR}/${PROJECT_NAME}.xcodeproj" \
    -scheme "${SCHEME}" \
    -configuration "${CONFIGURATION}" \
    -destination "generic/platform=iOS" \
    -derivedDataPath "${DERIVED_DATA}" \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGN_IDENTITY="" \
    build

  APP_PATH="${DERIVED_DATA}/Build/Products/${CONFIGURATION}-iphoneos/${PROJECT_NAME}.app"
  [[ -d "${APP_PATH}" ]] || die "app bundle not found at '${APP_PATH}'."

  log "Packaging unsigned IPA (Payload/${PROJECT_NAME}.app)…"
  PAYLOAD="${EXPORT_DIR}/Payload"
  rm -rf "${PAYLOAD}"
  mkdir -p "${PAYLOAD}"
  cp -R "${APP_PATH}" "${PAYLOAD}/"

  IPA="${EXPORT_DIR}/${PROJECT_NAME}.ipa"
  rm -f "${IPA}"
  ( cd "${EXPORT_DIR}" && ditto -c -k --sequesterRsrc --keepParent Payload "${PROJECT_NAME}.ipa" )

  log "Done ✓"
  printf '\n   IPA: %s\n   Size: %s\n   Signed: no\n\n' \
    "${IPA}" "$(du -h "${IPA}" | cut -f1)"
  exit 0
fi

# ---------------------------------------------------------------------------
# Signed build
# ---------------------------------------------------------------------------
[[ -n "${DEVELOPMENT_TEAM}" ]] || die "set DEVELOPMENT_TEAM to your Apple Team ID."
log "Writing export options (method: ${EXPORT_METHOD})…"
cat > "${EXPORT_OPTIONS}" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key>
	<string>${EXPORT_METHOD}</string>
	<key>teamID</key>
	<string>${DEVELOPMENT_TEAM}</string>
	<key>signingStyle</key>
	<string>automatic</string>
	<key>compileBitcode</key>
	<false/>
</dict>
</plist>
EOF

log "Archiving ${SCHEME} (${CONFIGURATION})…"
xcodebuild archive \
  -project "${SCRIPT_DIR}/${PROJECT_NAME}.xcodeproj" \
  -scheme "${SCHEME}" \
  -configuration "${CONFIGURATION}" \
  -destination "generic/platform=iOS" \
  -archivePath "${ARCHIVE_PATH}" \
  -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="${DEVELOPMENT_TEAM}" \
  CODE_SIGN_STYLE=Automatic

log "Exporting signed IPA…"
xcodebuild -exportArchive \
  -archivePath "${ARCHIVE_PATH}" \
  -exportOptionsPlist "${EXPORT_OPTIONS}" \
  -exportPath "${EXPORT_DIR}" \
  -allowProvisioningUpdates

# ---------------------------------------------------------------------------
# Done
# ---------------------------------------------------------------------------
IPA="${EXPORT_DIR}/${PROJECT_NAME}.ipa"
if [[ -f "${IPA}" ]]; then
  log "Done ✓"
  printf '\n   IPA: %s\n   Size: %s\n\n' \
    "${IPA}" "$(du -h "${IPA}" | cut -f1)"
else
  warn "Export finished but ${PROJECT_NAME}.ipa was not found; check the output above."
fi
