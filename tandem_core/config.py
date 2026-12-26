from __future__ import annotations

import os
from dataclasses import dataclass, field
from pathlib import Path
import subprocess
from dotenv import load_dotenv
from google import genai


REPO_ROOT = Path(__file__).resolve().parent.parent
USER_TANDEM_DIR = Path.home() / ".tandem"

KEYCHAIN_SERVICE = "dev.openskydive.tandem"
KEYCHAIN_ACCOUNT = "GEMINI_API_KEY"


def save_api_key_to_keychain(api_key: str) -> bool:
    """Stores `GEMINI_API_KEY` encrypted inside the macOS Login Keychain (AES-256)
    and scrubs any plaintext `GEMINI_API_KEY=` line from `~/.tandem/.env`."""
    key = api_key.strip()
    if not key:
        return False
    res = subprocess.run(
        [
            "/usr/bin/security",
            "add-generic-password",
            "-U",
            "-s",
            KEYCHAIN_SERVICE,
            "-a",
            KEYCHAIN_ACCOUNT,
            "-l",
            "Tandem Gemini API Key",
            "-w",
            key,
        ],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        check=False,
    )
    if res.returncode == 0:
        _scrub_plaintext_key_from_env_file()
        return True
    return False


def load_api_key_from_keychain() -> str:
    """Reads `GEMINI_API_KEY` from the encrypted macOS Login Keychain (auto-migrating any legacy `.env` key)."""
    _migrate_plaintext_env_key_if_needed()
    res = subprocess.run(
        [
            "/usr/bin/security",
            "find-generic-password",
            "-s",
            KEYCHAIN_SERVICE,
            "-a",
            KEYCHAIN_ACCOUNT,
            "-w",
        ],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        check=False,
    )
    if res.returncode == 0:
        val = res.stdout.decode("utf-8", errors="replace").strip()
        if len(val) >= 12:
            return val
    return ""


def _scrub_plaintext_key_from_env_file() -> None:
    vault_env = USER_TANDEM_DIR / ".env"
    if not vault_env.exists():
        return
    try:
        lines = [
            ln
            for ln in vault_env.read_text(encoding="utf-8").splitlines()
            if ln.strip() and not ln.strip().startswith("GEMINI_API_KEY=")
        ]
        vault_env.write_text(("\n".join(lines) + "\n") if lines else "", encoding="utf-8")
        os.chmod(vault_env, 0o600)
    except OSError:
        pass


def _migrate_plaintext_env_key_if_needed() -> None:
    vault_env = USER_TANDEM_DIR / ".env"
    if not vault_env.exists():
        return
    try:
        raw = vault_env.read_text(encoding="utf-8")
    except OSError:
        return
    if "GEMINI_API_KEY=" not in raw:
        return
    for ln in raw.splitlines():
        s = ln.strip()
        if s.startswith("GEMINI_API_KEY="):
            key_val = s[len("GEMINI_API_KEY="):].strip().strip("\"'")
            if len(key_val) >= 12:
                save_api_key_to_keychain(key_val)
            break


def load_all_env_files() -> None:
    """Migrates any legacy plaintext API key to macOS Keychain, then loads non-secret settings from `.env`
    (preferring user GUI settings in `~/.tandem/.env` over repo defaults)."""
    _migrate_plaintext_env_key_if_needed()
    vault_env = USER_TANDEM_DIR / ".env"
    repo_env = REPO_ROOT / ".env"
    if vault_env.exists():
        load_dotenv(vault_env, override=False)
    if repo_env.exists():
        load_dotenv(repo_env, override=False)


@dataclass
class TandemConfig:
    api_key: str = ""
    live_model: str = ""
    builder_model: str = ""
    bridge_host: str = "127.0.0.1"
    bridge_port: int = 47777
    idle_park_seconds: float = 60.0
    screen_fps: float = 1.0
    diff_threshold_percent: float = 1.0
    default_feedback_mode: str = "copilot"  # copilot | quiet | ghost
    default_control_mode: str = "split"     # split | full
    default_workspace: str = field(default_factory=lambda: str(REPO_ROOT))
    voice_name: str = "Puck"

    @classmethod
    def from_env(cls) -> "TandemConfig":
        load_all_env_files()
        key = (
            os.environ.get("GEMINI_API_KEY")
            or os.environ.get("GOOGLE_API_KEY")
            or load_api_key_from_keychain()
            or ""
        ).strip()
        return cls(
            api_key=key,
            live_model=os.environ.get("TANDEM_LIVE_MODEL", "").strip(),
            builder_model=os.environ.get("TANDEM_BUILDER_MODEL", "").strip(),
            bridge_host=os.environ.get("TANDEM_BRIDGE_HOST", "127.0.0.1").strip(),
            bridge_port=int(os.environ.get("TANDEM_BRIDGE_PORT", "47777")),
            idle_park_seconds=float(os.environ.get("TANDEM_IDLE_PARK_SECONDS", "60")),
            screen_fps=float(os.environ.get("TANDEM_SCREEN_FPS", "1.0")),
            diff_threshold_percent=float(os.environ.get("TANDEM_DIFF_THRESHOLD", "1.0")),
            default_feedback_mode=os.environ.get("TANDEM_FEEDBACK_MODE", "copilot").strip(),
            default_control_mode=os.environ.get("TANDEM_CONTROL_MODE", "split").strip(),
            default_workspace=os.environ.get("TANDEM_WORKSPACE", str(REPO_ROOT)).strip(),
            voice_name=os.environ.get("TANDEM_VOICE_NAME", "Puck").strip(),
        )


PREFERRED_LIVE_EXACT = [
    "gemini-4-live",
    "gemini-3.8-live",
    "gemini-3.1-flash-live-preview",
    "gemini-2.5-flash-native-audio-latest",
    "gemini-2.5-flash-native-audio-preview-12-2025",
]

PREFERRED_LIVE_KEYWORDS = [
    "gemini-4-live",
    "gemini-3.8-live",
    "gemini-3.5-flash-live",
    "gemini-3.1-flash-live",
    "gemini-2.5-flash-native-audio",
    "live",
]


def discover_best_live_model(api_key: str, explicit_override: str = "") -> str:
    """Queries `v1beta` models for `bidiGenerateContent` support
    and picks the newest low-latency Gemini Live model (e.g. `gemini-4-live`) automatically."""
    if explicit_override:
        return explicit_override

    fallback = "gemini-4-live"
    if not api_key:
        return fallback

    try:
        # BidiGenerateContent WebSocket endpoints live on `v1beta` in google-genai 3.x
        client = genai.Client(api_key=api_key, http_options={"api_version": "v1beta"})
        bidi_models: list[str] = []
        for m in client.models.list():
            name = getattr(m, "name", "") or ""
            actions = getattr(m, "supported_actions", None) or []
            if "bidiGenerateContent" in actions:
                clean = name.replace("models/", "")
                lowered = clean.lower()
                # Exclude single-purpose transcription, translation, or robotics-only endpoints
                if any(skip in lowered for skip in ("transcribe", "translate", "robotics")):
                    continue
                bidi_models.append(clean)

        if not bidi_models:
            return fallback

        for exact in PREFERRED_LIVE_EXACT:
            if exact in bidi_models:
                return exact

        for kw in PREFERRED_LIVE_KEYWORDS:
            for candidate in bidi_models:
                if kw in candidate.lower():
                    return candidate

        return bidi_models[0]
    except Exception:
        return fallback
