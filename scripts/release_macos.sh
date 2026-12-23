#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
export DISABLE_SWIFTLINT=1

NOTARY_PROFILE="${NOTARY_PROFILE:-com.latenightsw.Script-Notary2.6D7J9B84UR}"
SIGN_IDENTITY="${SIGN_IDENTITY:-Developer ID Application: yan he (6D7J9B84UR)}"
GITHUB_REPO="${GITHUB_REPO:-michaellee123/sing-box-for-apple}"
ARCHS="${ARCHS:-arm64}"
SKIP_BUILD="${SKIP_BUILD:-0}"
SKIP_GITHUB_UPLOAD="${SKIP_GITHUB_UPLOAD:-0}"
RELEASE_NOTES_FILE="${RELEASE_NOTES_FILE:-}"
RELEASE_NOTES="${RELEASE_NOTES:-}"

# Auto-detect active macOS HTTP proxy for gh CLI if not already set
if [ -z "${HTTPS_PROXY:-}" ] && [ -z "${https_proxy:-}" ]; then
  PROXY_PORT="$(scutil --proxy 2>/dev/null | awk '/HTTPPort :/ {print $3; exit}')"
  if [ -n "$PROXY_PORT" ]; then
    export HTTPS_PROXY="http://127.0.0.1:${PROXY_PORT}"
    export HTTP_PROXY="http://127.0.0.1:${PROXY_PORT}"
    echo "Detected macOS HTTP proxy on 127.0.0.1:${PROXY_PORT}"
  fi
fi

# Read MARKETING_VERSION and CURRENT_PROJECT_VERSION from SFM.System Release config
eval "$(python3 - <<'PY'
import re, pathlib, sys
text = pathlib.Path("sing-box.xcodeproj/project.pbxproj").read_text(encoding="utf-8")
blocks = re.findall(r'buildSettings = \{(.*?)\};\s*name = Release;', text, re.S)
for b in blocks:
    if 'PRODUCT_NAME = SFM;' in b and '.standalone' in b:
        mv = re.search(r'MARKETING_VERSION = "?([^";]+)"?;', b)
        bv = re.search(r'CURRENT_PROJECT_VERSION = "?([^";]+)"?;', b)
        if mv and bv:
            print(f'VERSION="{mv.group(1)}"')
            print(f'BUILD="{bv.group(1)}"')
            sys.exit(0)
sys.exit("Failed to read SFM.System Release MARKETING_VERSION / CURRENT_PROJECT_VERSION from project.pbxproj")
PY
)"

TAG="${TAG:-v${VERSION}}"
ARCHIVE_PATH="build/SFM.System-${ARCHS}.xcarchive"
APP_DIR="build/SFM.System-${ARCHS}"
APP_PATH="${APP_DIR}/SFM.app"
DMG_NAME="SFM-${VERSION}-build${BUILD}.dmg"
DMG_PATH="build/${DMG_NAME}"

echo "=========================================="
echo "SFM macOS Standalone Release Pipeline"
echo "  Version : ${VERSION} (build ${BUILD})"
echo "  Tag     : ${TAG}"
echo "  Arch    : ${ARCHS}"
echo "  DMG     : ${DMG_PATH}"
echo "  Repo    : ${GITHUB_REPO}"
echo "=========================================="

if [ "$SKIP_BUILD" != "1" ]; then
  rm -rf "$ARCHIVE_PATH" "$APP_DIR" "$DMG_PATH" "build/dmg-staging"

  archive_ok=0
  for attempt in 1 2 3; do
    echo "=== [1/5] Archiving SFM.System Release (attempt ${attempt}/3) ==="
    if xcodebuild archive \
      -skipPackagePluginValidation \
      -scheme SFM.System \
      -configuration Release \
      -archivePath "$ARCHIVE_PATH" \
      -derivedDataPath build/DerivedData \
      ARCHS="$ARCHS" \
      -jobs 1; then
      archive_ok=1
      break
    fi
    sleep 3
  done
  test "$archive_ok" -eq 1

  echo "=== [2/5] Extracting signed SFM.app (preserving entitlements) ==="
  mkdir -p "$APP_DIR"
  ditto "${ARCHIVE_PATH}/Products/Applications/SFM.app" "$APP_PATH"

  APP_VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${APP_PATH}/Contents/Info.plist")"
  APP_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "${APP_PATH}/Contents/Info.plist")"
  echo "Archived SFM.app Info.plist: version=${APP_VER}, build=${APP_BUILD}"
  test "$APP_VER" = "$VERSION"
  test "$APP_BUILD" = "$BUILD"

  codesign --verify --deep --strict --verbose=2 "$APP_PATH"
  codesign -d --entitlements - "$APP_PATH" 2>&1 | grep -A 2 "com.apple.developer.system-extension.install"

  echo "=== [3/5] Packaging & signing ${DMG_NAME} ==="
  mkdir -p "build/dmg-staging"
  ditto "$APP_PATH" "build/dmg-staging/SFM.app"
  ln -s /Applications "build/dmg-staging/Applications"

  hdiutil create \
    -volname "SFM ${VERSION}" \
    -srcfolder "build/dmg-staging" \
    -ov \
    -format UDZO \
    "$DMG_PATH"
  rm -rf "build/dmg-staging"

  sign_ok=0
  for attempt in 1 2 3; do
    if codesign --force --sign "$SIGN_IDENTITY" --timestamp "$DMG_PATH"; then
      sign_ok=1
      break
    fi
    sleep 2
  done
  test "$sign_ok" -eq 1

  echo "=== [4/5] Submitting ${DMG_NAME} to Apple Notary Service ==="
  xcrun notarytool submit "$DMG_PATH" \
    -p "$NOTARY_PROFILE" \
    --wait \
    --timeout 1800

  echo "=== [5/5] Stapling & verifying Gatekeeper acceptance ==="
  xcrun stapler staple -v "$DMG_PATH"
  xcrun stapler validate "$DMG_PATH"
  spctl -a -vvv -t open --context context:primary-signature "$DMG_PATH" 2>&1

  if xcrun stapler staple -v "$APP_PATH"; then
    xcrun stapler validate "$APP_PATH"
    spctl -a -vvv -t exec "$APP_PATH" 2>&1
  else
    echo "Note: SFM.app standalone staple skipped (DMG ticket is stapled and valid)."
  fi

  ls -lh "$DMG_PATH"
fi

if [ "$SKIP_GITHUB_UPLOAD" != "1" ]; then
  if ! command -v gh >/dev/null 2>&1; then
    echo "Error: GitHub CLI (gh) not found. Install with: brew install gh" >&2
    exit 1
  fi
  test -f "$DMG_PATH" || { echo "Error: DMG not found at ${DMG_PATH}" >&2; exit 1; }

  echo "=== Publishing GitHub Release ${TAG} to ${GITHUB_REPO} ==="
  gh auth status

  NOTES_ARG=()
  if [ -n "$RELEASE_NOTES_FILE" ] && [ -f "$RELEASE_NOTES_FILE" ]; then
    NOTES_ARG=(--notes-file "$RELEASE_NOTES_FILE")
  elif [ -n "$RELEASE_NOTES" ]; then
    NOTES_ARG=(--notes "$RELEASE_NOTES")
  else
    NOTES_ARG=(--notes "SFM 独立版 ${VERSION} (build ${BUILD}) 发布。

安装包：${DMG_NAME}")
  fi

  if gh release view "$TAG" --repo "$GITHUB_REPO" >/dev/null 2>&1; then
    echo "Release ${TAG} already exists; uploading ${DMG_NAME} with --clobber..."
    gh release upload "$TAG" "$DMG_PATH" --repo "$GITHUB_REPO" --clobber
    if [ -n "$RELEASE_NOTES_FILE" ] || [ -n "$RELEASE_NOTES" ]; then
      gh release edit "$TAG" --repo "$GITHUB_REPO" "${NOTES_ARG[@]}"
    fi
  else
    RELEASE_FLAGS=(--title "$TAG")
    if [[ "$VERSION" == *-* ]]; then
      RELEASE_FLAGS+=(--prerelease)
    else
      RELEASE_FLAGS+=(--latest)
    fi
    gh release create "$TAG" "$DMG_PATH" \
      --repo "$GITHUB_REPO" \
      "${RELEASE_FLAGS[@]}" \
      "${NOTES_ARG[@]}"
  fi

  gh release view "$TAG" --repo "$GITHUB_REPO"
fi

echo "Done: ${DMG_PATH}"
