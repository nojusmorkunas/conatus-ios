#!/usr/bin/env bash
set -euo pipefail

# Builds a signed Release archive of Conatus (app + widget + share extension) for TestFlight,
# validates the packaged privacy manifests and metadata, and optionally exports/uploads it.
#
# Usage:
#   CONATUS_TEAM_ID=<YOUR_TEAM_ID> CONATUS_BUILD_NUMBER=1 ./scripts/archive-testflight.sh
#   CONATUS_TEAM_ID=<YOUR_TEAM_ID> CONATUS_BUILD_NUMBER=2 ./scripts/archive-testflight.sh --export
#   CONATUS_TEAM_ID=<YOUR_TEAM_ID> CONATUS_BUILD_NUMBER=2 ./scripts/archive-testflight.sh --upload

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

TEAM_ID="${CONATUS_TEAM_ID:-}"
BUILD_NUMBER="${CONATUS_BUILD_NUMBER:-1}"
MARKETING_VERSION_OVERRIDE="${CONATUS_MARKETING_VERSION:-}"
ACTION="${1:-archive}"

if [[ -z "$TEAM_ID" ]]; then
  echo "error: set CONATUS_TEAM_ID to your Apple Developer Team ID (e.g. CONATUS_TEAM_ID=ABC123DEF4)" >&2
  exit 1
fi

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "error: xcodegen is required (brew install xcodegen)" >&2
  exit 1
fi

echo "==> Running ConatusKit tests"
(cd ConatusKit && swift test)

echo "==> Generating Xcode project"
xcodegen

ARCHIVE_PATH="$ROOT/build/Conatus.xcarchive"
EXPORT_PATH="$ROOT/build/TestFlightExport"
rm -rf "$ARCHIVE_PATH" "$EXPORT_PATH"

ARCHIVE_ARGS=(
  -project Conatus.xcodeproj
  -scheme Conatus
  -configuration Release
  -destination 'generic/platform=iOS'
  -archivePath "$ARCHIVE_PATH"
  -allowProvisioningUpdates
  "DEVELOPMENT_TEAM=$TEAM_ID"
  "CURRENT_PROJECT_VERSION=$BUILD_NUMBER"
)

if [[ -n "$MARKETING_VERSION_OVERRIDE" ]]; then
  ARCHIVE_ARGS+=("MARKETING_VERSION=$MARKETING_VERSION_OVERRIDE")
fi

echo "==> Archiving Conatus (team=$TEAM_ID, build=$BUILD_NUMBER)"
xcodebuild archive "${ARCHIVE_ARGS[@]}"

APP_BUNDLE="$ARCHIVE_PATH/Products/Applications/Conatus.app"
WIDGET_BUNDLE="$APP_BUNDLE/PlugIns/ConatusWidgets.appex"
SHARE_BUNDLE="$APP_BUNDLE/PlugIns/ConatusShare.appex"

echo "==> Verifying archive bundles and privacy manifests"
for bundle in "$APP_BUNDLE" "$WIDGET_BUNDLE" "$SHARE_BUNDLE"; do
  if [[ ! -d "$bundle" ]]; then
    echo "error: missing bundle $bundle" >&2
    exit 1
  fi
  if [[ ! -f "$bundle/PrivacyInfo.xcprivacy" ]]; then
    echo "error: missing PrivacyInfo.xcprivacy in $bundle" >&2
    exit 1
  fi
done

if ! /usr/libexec/PlistBuddy -c "Print :ITSAppUsesNonExemptEncryption" "$APP_BUNDLE/Info.plist" | grep -q "false"; then
  echo "error: ITSAppUsesNonExemptEncryption is not false in Conatus.app/Info.plist" >&2
  exit 1
fi

echo "==> Archive verified: $ARCHIVE_PATH"

if [[ "$ACTION" == "--export" || "$ACTION" == "--upload" ]]; then
  TMP_EXPORT_DIR="$(mktemp -d)"
  trap 'rm -rf "$TMP_EXPORT_DIR"' EXIT
  TMP_EXPORT_PLIST="$TMP_EXPORT_DIR/ExportOptions.plist"
  cp "$ROOT/ExportOptions.plist" "$TMP_EXPORT_PLIST"
  /usr/libexec/PlistBuddy -c "Add :teamID string $TEAM_ID" "$TMP_EXPORT_PLIST" 2>/dev/null \
    || /usr/libexec/PlistBuddy -c "Set :teamID $TEAM_ID" "$TMP_EXPORT_PLIST"

  if [[ "$ACTION" == "--upload" ]]; then
    /usr/libexec/PlistBuddy -c "Set :destination upload" "$TMP_EXPORT_PLIST"
    echo "==> Uploading archive directly to App Store Connect / TestFlight"
  else
    echo "==> Exporting IPA to $EXPORT_PATH"
  fi

  xcodebuild -exportArchive \
    -archivePath "$ARCHIVE_PATH" \
    -exportPath "$EXPORT_PATH" \
    -exportOptionsPlist "$TMP_EXPORT_PLIST" \
    -allowProvisioningUpdates
else
  echo ""
  echo "Next steps:"
  echo "  • Open the archive in Xcode Organizer: open \"$ARCHIVE_PATH\""
  echo "    (Choose Distribute App → TestFlight & App Store so the same build works for both Internal and External TestFlight.)"
  echo "  • Or upload from CLI: CONATUS_TEAM_ID=$TEAM_ID CONATUS_BUILD_NUMBER=$BUILD_NUMBER ./scripts/archive-testflight.sh --upload"
fi
