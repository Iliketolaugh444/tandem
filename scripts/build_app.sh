#!/usr/bin/env zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
REPO_ROOT="${SCRIPT_DIR:h}"
APP_DIR="${REPO_ROOT}/dist/Tandem.app"

echo "==> [1/4] Compiling native Swift TandemHost (Release arm64)..."
cd "${REPO_ROOT}/macos-host"
swift build -c release

echo "==> [2/4] Generating cyberpunk AppIcon.icns..."
mkdir -p "${REPO_ROOT}/dist"
"${REPO_ROOT}/.venv/bin/python" "${REPO_ROOT}/scripts/generate_icon.py"

echo "==> [3/4] Assembling macOS bundle ${APP_DIR}..."
rm -rf "${APP_DIR}"
mkdir -p "${APP_DIR}/Contents/MacOS" "${APP_DIR}/Contents/Resources"

cp "${REPO_ROOT}/macos-host/.build/release/TandemHost" "${APP_DIR}/Contents/MacOS/TandemHost"
chmod +x "${APP_DIR}/Contents/MacOS/TandemHost"

cp "${REPO_ROOT}/macos-host/Info.plist" "${APP_DIR}/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "${APP_DIR}/Contents/Info.plist" 2>/dev/null || \
  /usr/libexec/PlistBuddy -c "Set :CFBundleIconFile AppIcon" "${APP_DIR}/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :TandemRepoRoot string ${REPO_ROOT}" "${APP_DIR}/Contents/Info.plist" 2>/dev/null || \
  /usr/libexec/PlistBuddy -c "Set :TandemRepoRoot ${REPO_ROOT}" "${APP_DIR}/Contents/Info.plist"

cp "${REPO_ROOT}/dist/AppIcon.icns" "${APP_DIR}/Contents/Resources/AppIcon.icns"
rm -rf "${REPO_ROOT}/dist/AppIcon.iconset" "${REPO_ROOT}/dist/AppIcon.icns"

echo "==> [4/5] Ad-hoc signing Tandem.app..."
/usr/bin/codesign --force --deep --sign - "${APP_DIR}"

echo "==> [5/5] Clearing stale TCC binary hashes so macOS Privacy toggles accept the new build cleanly..."
/usr/bin/tccutil reset Accessibility dev.openskydive.tandem 2>/dev/null || true
/usr/bin/tccutil reset ScreenCapture dev.openskydive.tandem 2>/dev/null || true

echo "✓ Built native macOS bundle: ${APP_DIR}"
