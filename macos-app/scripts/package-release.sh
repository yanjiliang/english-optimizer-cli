#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
APP_NAME="UMic"
ICON_ICNS="${APP_ROOT}/Resources/AppIcon-Wave.icns"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${APP_ROOT}/Info.plist")"
ARCH="universal"
OUT_DIR="${APP_ROOT}/dist/release"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)
      VERSION="${2#v}"
      VERSION="${VERSION#umic-v}"
      shift 2
      ;;
    --arch)
      ARCH="$2"
      shift 2
      ;;
    --out-dir)
      OUT_DIR="$2"
      shift 2
      ;;
    *)
      echo "Unknown option: $1" >&2
      echo "Usage: $0 [--version X.Y.Z] [--arch universal|arm64|x86_64] [--out-dir DIR]" >&2
      exit 1
      ;;
  esac
done

if [[ ! -f "${ICON_ICNS}" ]]; then
  echo "❌ App icon not found at ${ICON_ICNS}" >&2
  exit 1
fi

case "${OUT_DIR}" in
  /*) ;;
  *) OUT_DIR="$(pwd)/${OUT_DIR}" ;;
esac

cd "${APP_ROOT}"

BUILD_ARGS=(-c release)
case "${ARCH}" in
  universal)
    BUILD_ARGS+=(--arch arm64 --arch x86_64)
    ;;
  arm64|x86_64)
    BUILD_ARGS+=(--arch "${ARCH}")
    ;;
  *)
    echo "❌ Unsupported arch: ${ARCH} (use universal, arm64, or x86_64)" >&2
    exit 1
    ;;
esac

echo "🔨 Building ${APP_NAME} v${VERSION} (${ARCH})..."
swift build "${BUILD_ARGS[@]}"

BIN_PATH="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)/${APP_NAME}"
if [[ ! -f "${BIN_PATH}" ]]; then
  echo "❌ Built binary not found at ${BIN_PATH}" >&2
  exit 1
fi

STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "${STAGE_DIR}"' EXIT

APP_BUNDLE="${STAGE_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"

echo "📦 Assembling ${APP_NAME}.app..."
mkdir -p "${MACOS_DIR}" "${CONTENTS_DIR}/Resources"
cp "${BIN_PATH}" "${MACOS_DIR}/${APP_NAME}"
cp "${APP_ROOT}/Info.plist" "${CONTENTS_DIR}/Info.plist"
cp "${ICON_ICNS}" "${CONTENTS_DIR}/Resources/AppIcon.icns"
chmod +x "${MACOS_DIR}/${APP_NAME}"

# Stamp release version into packaged Info.plist
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" "${CONTENTS_DIR}/Info.plist"

SIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
if [[ "${SIGN_IDENTITY}" == "-" ]]; then
  echo "✍️  Ad-hoc signing ${APP_NAME}.app..."
  codesign --force --deep --sign - "${APP_BUNDLE}"
else
  echo "✍️  Signing ${APP_NAME}.app with '${SIGN_IDENTITY}'..."
  codesign --force --deep --options runtime --timestamp --sign "${SIGN_IDENTITY}" "${APP_BUNDLE}"
fi

mkdir -p "${OUT_DIR}"
ARTIFACT_BASE="${APP_NAME}-${VERSION}-macos-${ARCH}"
DMG_PATH="${OUT_DIR}/${ARTIFACT_BASE}.dmg"
ZIP_PATH="${OUT_DIR}/${ARTIFACT_BASE}.zip"
CHECKSUM_PATH="${OUT_DIR}/SHA256SUMS.txt"

rm -f "${DMG_PATH}" "${ZIP_PATH}" "${CHECKSUM_PATH}"

# 1. Portable ZIP (preserves macOS bundle signatures & resource forks)
echo "🗜️  Creating ${ZIP_PATH}..."
ditto -c -k --sequesterRsrc --keepParent "${APP_BUNDLE}" "${ZIP_PATH}"

# 2. Drag-to-Applications DMG
echo "💿 Creating ${DMG_PATH}..."
DMG_ROOT="${STAGE_DIR}/dmg-root"
mkdir -p "${DMG_ROOT}"
cp -R "${APP_BUNDLE}" "${DMG_ROOT}/${APP_NAME}.app"
ln -s /Applications "${DMG_ROOT}/Applications"

hdiutil create \
  -volname "${APP_NAME} ${VERSION}" \
  -srcfolder "${DMG_ROOT}" \
  -ov \
  -format UDZO \
  -imagekey zlib-level=9 \
  "${DMG_PATH}" >/dev/null

# 3. SHA-256 checksums
echo "🔐 Generating SHA256SUMS.txt..."
(
  cd "${OUT_DIR}"
  shasum -a 256 "${ARTIFACT_BASE}.dmg" "${ARTIFACT_BASE}.zip" > SHA256SUMS.txt
)

echo ""
echo "✅ Release artifacts created in ${OUT_DIR}:"
ls -lh "${DMG_PATH}" "${ZIP_PATH}" "${CHECKSUM_PATH}"
echo ""
cat "${CHECKSUM_PATH}"
