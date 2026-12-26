#!/usr/bin/env zsh
# Double-clickable macOS Finder installer for Tandem v1.0 (Apple Silicon).
# Sets up the local environment, builds dist/Tandem.app, and launches Tandem automatically!
set -euo pipefail

REPO_ROOT="${0:A:h}"
cd "${REPO_ROOT}"

# Clear macOS browser-download quarantine attribute on this folder so Tandem.app opens cleanly
/usr/bin/xattr -dr com.apple.quarantine "${REPO_ROOT}" 2>/dev/null || true
chmod +x "${REPO_ROOT}/install.sh" "${REPO_ROOT}/scripts/build_app.sh" "${REPO_ROOT}/bin/tandem" 2>/dev/null || true

"${REPO_ROOT}/install.sh"

if [[ -d "${REPO_ROOT}/dist/Tandem.app" ]]; then
  echo ""
  echo "==> Launching Tandem.app..."
  open "${REPO_ROOT}/dist/Tandem.app"
  echo "✓ Tandem.app is open on your screen! You can safely close this Terminal window."
fi
