#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT_FILE="$ROOT_DIR/Concenter.xcodeproj/project.xcproj"
ARCHIVE_PATH="$ROOT_DIR/build/iOS27/Concenter.xcarchive"
EXPORT_PATH="$ROOT_DIR/build/iOS27"
EXPORT_OPTIONS="$ROOT_DIR/build/iOS27/ExportOptions.plist"
DERIVED_DATA="${DERIVED_DATA:-/tmp/ConcenterDerivedData}"

BUMP=1
for arg in "$@"; do
  case "$arg" in
    --no-bump) BUMP=0 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

if [[ "$BUMP" -eq 1 ]]; then
  NEW_BUILD=$(python3 - "$PROJECT_FILE" <<'PY'
import re, sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
match = re.search(r'("CURRENT_PROJECT_VERSION"\s*:\s*")(\d+)(")', text)
if not match:
    raise SystemExit("CURRENT_PROJECT_VERSION not found in project.xcproj")
next_build = str(int(match.group(2)) + 1)
updated = text[:match.start(2)] + next_build + text[match.end(2):]
open(path, "w", encoding="utf-8").write(updated)
print(next_build)
PY
)
  echo "Incremented CURRENT_PROJECT_VERSION -> $NEW_BUILD"
fi

xcodebuild archive \
  -project "$ROOT_DIR/Concenter.xcodeproj" \
  -scheme Concenter \
  -configuration Release \
  -destination generic/platform=iOS \
  -derivedDataPath "$DERIVED_DATA" \
  -archivePath "$ARCHIVE_PATH" \
  -allowProvisioningUpdates

xcodebuild -exportArchive \
  -archivePath "$ARCHIVE_PATH" \
  -exportPath "$EXPORT_PATH" \
  -exportOptionsPlist "$EXPORT_OPTIONS" || \
xcodebuild -exportArchive \
  -archivePath "$ARCHIVE_PATH" \
  -exportPath "$EXPORT_PATH" \
  -exportOptionsPlist "$EXPORT_OPTIONS" \
  -allowProvisioningUpdates

echo "IPA exported to: $EXPORT_PATH/Concenter.ipa"
