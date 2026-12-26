#!/usr/bin/env zsh
set -euo pipefail

REPO_ROOT="${0:A:h}"
cd "${REPO_ROOT}"

echo "======================================================================"
echo "  TANDEM v1.0 // Hands-Free Neural macOS Co-Pilot (Apple Silicon)"
echo "======================================================================"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "ERROR: Tandem requires macOS 14+ (Sonoma / Sequoia / Tahoe)."
  exit 1
fi

if [[ "$(uname -m)" != "arm64" ]]; then
  echo "WARNING: Tandem is optimized for Apple Silicon (M1/M2/M3/M4)."
fi

if ! command -v swift >/dev/null 2>&1; then
  echo "ERROR: Swift compiler not found. Install Xcode Command Line Tools first:"
  echo "  xcode-select --install"
  exit 1
fi

PYTHON_BIN=""
for cand in python3.12 python3.13 python3.11 python3; do
  if command -v "${cand}" >/dev/null 2>&1; then
    if "${cand}" -c 'import sys; raise SystemExit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
      PYTHON_BIN="$(command -v "${cand}")"
      break
    fi
  fi
done

if [[ -z "${PYTHON_BIN}" ]]; then
  echo "ERROR: Python 3.11+ is required (found none on PATH)."
  echo "Install Python via Homebrew:  brew install python@3.12"
  exit 1
fi

echo "==> [1/3] Setting up local Python virtual environment (${PYTHON_BIN})..."
if [[ ! -d "${REPO_ROOT}/.venv" ]]; then
  "${PYTHON_BIN}" -m venv "${REPO_ROOT}/.venv"
fi
"${REPO_ROOT}/.venv/bin/pip" install --upgrade pip >/dev/null
"${REPO_ROOT}/.venv/bin/pip" install -e "${REPO_ROOT}[dev]"

echo "==> [2/3] Building native Swift 6 macOS bundle (dist/Tandem.app)..."
"${REPO_ROOT}/scripts/build_app.sh"

echo "==> [3/3] Setup complete!"
echo ""
echo "NEXT STEPS:"
echo "  1. Launch Tandem GUI:   open \"${REPO_ROOT}/dist/Tandem.app\""
echo "     (If macOS Gatekeeper prompts on first open: Right-Click dist/Tandem.app -> Open)"
echo "  2. Click GRANT next to SCREEN CAPTURE and ACCESSIBILITY inside Tandem."
echo "  3. Paste your API key (e.g. Google AI Studio GEMINI_API_KEY) and click SAVE KEY"
echo "     (encrypted locally with AES-256 in your macOS Login Keychain)."
echo "  4. Click 📖 READ ME inside the top right of Tandem anytime for the full operator guide!"
echo "======================================================================"
