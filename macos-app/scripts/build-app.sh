#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
APP_NAME="UMic"
DIST_DIR="${APP_ROOT}/dist"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
ICON_ICNS="${APP_ROOT}/Resources/AppIcon-Wave.icns"

INSTALL_TO_APPS=false
for arg in "$@"; do
  case "${arg}" in
    --install)
      INSTALL_TO_APPS=true
      ;;
    *)
      echo "Unknown option: ${arg}" >&2
      echo "Usage: $0 [--install]" >&2
      exit 1
      ;;
  esac
done

if [[ ! -f "${ICON_ICNS}" ]]; then
  echo "❌ App icon not found at ${ICON_ICNS}" >&2
  exit 1
fi

echo "🔨 Building ${APP_NAME} (release)..."
cd "${APP_ROOT}"
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/${APP_NAME}"
if [[ ! -f "${BIN_PATH}" ]]; then
  echo "❌ Built binary not found at ${BIN_PATH}" >&2
  exit 1
fi

echo "📦 Packaging ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${CONTENTS_DIR}/Resources"
cp "${BIN_PATH}" "${MACOS_DIR}/${APP_NAME}"
cp "${APP_ROOT}/Info.plist" "${CONTENTS_DIR}/Info.plist"
chmod +x "${MACOS_DIR}/${APP_NAME}"

cp "${ICON_ICNS}" "${CONTENTS_DIR}/Resources/AppIcon.icns"

SIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
if [[ -z "${SIGN_IDENTITY}" ]]; then
  if security find-identity -v -p codesigning 2>/dev/null | grep -q '"UMic Dev"'; then
    SIGN_IDENTITY="UMic Dev"
  else
    SIGN_IDENTITY="-"
  fi
fi

if [[ "${SIGN_IDENTITY}" == "-" ]]; then
  echo "✍️  Ad-hoc signing ${APP_BUNDLE}..."
  codesign --force --deep --sign - "${APP_BUNDLE}"
  echo "ℹ️  Note: Ad-hoc signing changes the app hash on each rebuild."
  echo "   If Accessibility still shows unchecked, remove (-) UMic in System Settings → Accessibility and re-add it."
else
  echo "✍️  Signing ${APP_BUNDLE} with certificate '${SIGN_IDENTITY}'..."
  codesign --force --deep --sign "${SIGN_IDENTITY}" "${APP_BUNDLE}"
fi

if [[ "${INSTALL_TO_APPS}" == "true" ]]; then
  TARGET_APP="/Applications/${APP_NAME}.app"
  echo "📲 Installing to ${TARGET_APP}..."
  rm -rf "${TARGET_APP}"
  cp -R "${APP_BUNDLE}" "${TARGET_APP}"
  touch "${TARGET_APP}"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "${TARGET_APP}" >/dev/null 2>&1 || true
  echo "✅ Installed! Launch with:"
  echo "   open \"${TARGET_APP}\""
else
  echo "✅ Done! Launch with:"
  echo "   open \"${APP_BUNDLE}\""
  echo "   (or pass --install to copy into /Applications/${APP_NAME}.app)"
fi
