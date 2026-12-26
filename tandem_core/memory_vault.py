from __future__ import annotations

import json
import os
from pathlib import Path
from typing import Any

from .config import USER_TANDEM_DIR


# Clean, universal open-source defaults (zero hardcoded personal paths or channels in source code;
# user-specific memories live strictly inside each user's local `~/.tandem/memory.json`!).
DEFAULT_SEED_MEMORIES: dict[str, str] = {}


class MemoryVault:
    """Persistent local JSON memory store (`~/.tandem/memory.json`).
    Allows Tandem to permanently remember the user's channels, project paths,
    nicknames, and workflow preferences across restarts."""

    def __init__(self, vault_path: Path | None = None) -> None:
        self.vault_path = vault_path or (USER_TANDEM_DIR / "memory.json")
        self._ensure_initialized()

    def _ensure_initialized(self) -> None:
        self.vault_path.parent.mkdir(parents=True, exist_ok=True)
        if not self.vault_path.exists():
            self._save(dict(DEFAULT_SEED_MEMORIES))

    def _load(self) -> dict[str, str]:
        try:
            data = json.loads(self.vault_path.read_text(encoding="utf-8"))
            if isinstance(data, dict):
                return {str(k): str(v) for k, v in data.items()}
        except Exception:
            pass
        return dict(DEFAULT_SEED_MEMORIES)

    def _save(self, data: dict[str, str]) -> None:
        self.vault_path.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        try:
            os.chmod(self.vault_path, 0o600)
        except OSError:
            pass

    def remember(self, key: str, value: str) -> dict[str, Any]:
        k = key.strip().lower().replace(" ", "_")
        v = value.strip()
        if not k or not v:
            return {"success": False, "error": "Both key and value are required."}
        mem = self._load()
        mem[k] = v
        self._save(mem)
        return {"success": True, "saved_key": k, "value": v, "total_memories": len(mem)}

    def forget(self, key: str) -> dict[str, Any]:
        k = key.strip().lower().replace(" ", "_")
        mem = self._load()
        existed = k in mem
        mem.pop(k, None)
        self._save(mem)
        return {"success": True, "removed": existed, "key": k}

    def all_memories(self) -> dict[str, str]:
        return self._load()

    def format_for_prompt(self) -> str:
        mem = self._load()
        if not mem:
            return ""
        lines = ["PERSISTENT USER MEMORY VAULT (`~/.tandem/memory.json`):"]
        for k, v in mem.items():
            lines.append(f"- {k}: {v}")
        return "\n".join(lines)
