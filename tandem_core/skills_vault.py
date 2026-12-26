from __future__ import annotations

import asyncio
from datetime import datetime
import json
import os
from pathlib import Path
import re
from typing import Any

from .config import USER_TANDEM_DIR


def _clean_base_skill_name(raw_name: str) -> str:
    """Strips any trailing `V1 (2026-12-25)` suffix so version upgrades always increment cleanly."""
    s = re.sub(r"\s+[vV]\d+(?:\s*\(\d{4}-\d{2}-\d{2}[^)]*\))?$", "", raw_name.strip())
    return s.strip() or raw_name.strip()


def _now_date_stamps() -> tuple[str, str]:
    now = datetime.now()
    return now.strftime("%Y-%m-%d"), now.strftime("%Y-%m-%d %H:%M")


class SkillsVault:
    """Sky-inspired user-extensible Custom Skills & Workflow Macros vault (`~/.tandem/skills.json`).
    Supports:
    - Versioned skill naming with dates (`<Skill Name> V1 (YYYY-MM-DD)` -> `V2` -> `V3`)
    - Full chronological `history` array preserving every prior version snapshot & step list
    - `approved` status (`PENDING APPROVAL` for freshly recorded `TEACH` drafts until approved in GUI or by voice)."""

    def __init__(self, vault_path: Path | None = None) -> None:
        self.vault_path = vault_path or (USER_TANDEM_DIR / "skills.json")
        self._ensure_initialized()

    def _ensure_initialized(self) -> None:
        self.vault_path.parent.mkdir(parents=True, exist_ok=True)
        if not self.vault_path.exists():
            self._save({})

    def _load(self) -> dict[str, dict[str, Any]]:
        try:
            data = json.loads(self.vault_path.read_text(encoding="utf-8"))
            if isinstance(data, dict):
                return data
        except Exception:
            pass
        return {}

    def _save(self, data: dict[str, dict[str, Any]]) -> None:
        self.vault_path.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        try:
            os.chmod(self.vault_path, 0o600)
        except OSError:
            pass

    def _resolve_key(self, skills: dict[str, dict[str, Any]], raw_name: str) -> str:
        base = _clean_base_skill_name(raw_name)
        key = base.lower().replace(" ", "_")
        if key in skills:
            return key
        for existing_k, val in skills.items():
            existing_base = _clean_base_skill_name(str(val.get("name", ""))).lower()
            if key == existing_base.replace(" ", "_") or (len(key) >= 4 and (key in existing_k or key in existing_base)):
                return existing_k
        return key

    def save_skill(
        self,
        name: str,
        description: str,
        steps_json: str = "[]",
        shell_command: str = "",
        shortcut_name: str = "",
        approved: bool = True,
    ) -> dict[str, Any]:
        base_name = _clean_base_skill_name(name)
        key = base_name.lower().replace(" ", "_")
        if not key:
            return {"success": False, "error": "Skill name is required."}
        try:
            parsed_steps = json.loads(steps_json) if steps_json.strip() else []
        except Exception as exc:
            return {"success": False, "error": f"Invalid steps_json: {exc}"}

        skills = self._load()
        prev = skills.get(key) or {}
        clean_steps = parsed_steps if isinstance(parsed_steps, list) else []
        new_version = int(prev.get("version", 0)) + 1
        short_date, full_ts = _now_date_stamps()
        display_title = f"{base_name} V{new_version} ({short_date})"
        final_desc = description.strip() or str(prev.get("description", ""))

        history = list(prev.get("history") or [])
        history.append({
            "version": new_version,
            "display_title": display_title,
            "date": full_ts,
            "description": final_desc,
            "step_count": len(clean_steps),
            "steps": clean_steps,
        })

        skills[key] = {
            "name": base_name,
            "display_title": display_title,
            "description": final_desc,
            "steps": clean_steps,
            "shell_command": shell_command.strip(),
            "shortcut_name": shortcut_name.strip(),
            "version": new_version,
            "updated_date": full_ts,
            "approved": bool(approved),
            "history": history[-20:],
        }
        self._save(skills)
        return {
            "success": True,
            "skill_key": key,
            "display_title": display_title,
            "version": new_version,
            "updated_date": full_ts,
            "approved": bool(approved),
            "step_count": len(clean_steps),
            "total_skills": len(skills),
        }

    def extend_skill(
        self,
        name: str,
        additional_steps_json: str = "[]",
        description_append: str = "",
        shell_command: str = "",
        shortcut_name: str = "",
        approved: bool = True,
    ) -> dict[str, Any]:
        """Upgrades an existing saved workflow skill (`V1 -> V2 -> V3`) with new steps, dated display title,
        and full version history preserved in `~/.tandem/skills.json`."""
        raw_name = _clean_base_skill_name(name)
        if not raw_name:
            return {"success": False, "error": "Skill name is required to extend a skill."}
        try:
            extra_steps = json.loads(additional_steps_json) if additional_steps_json.strip() else []
        except Exception as exc:
            return {"success": False, "error": f"Invalid additional_steps_json: {exc}"}
        if not isinstance(extra_steps, list):
            return {"success": False, "error": "additional_steps_json must be a JSON array."}

        skills = self._load()
        key = self._resolve_key(skills, raw_name)
        existing = skills.get(key)
        if existing is None:
            return self.save_skill(
                name=raw_name,
                description=description_append or f"Taught workflow: {raw_name}",
                steps_json=json.dumps(extra_steps),
                shell_command=shell_command,
                shortcut_name=shortcut_name,
                approved=approved,
            )

        base_name = _clean_base_skill_name(str(existing.get("name") or raw_name))
        merged_steps = list(existing.get("steps") or []) + list(extra_steps)
        old_desc = str(existing.get("description", "")).strip()
        new_desc = (
            f"{old_desc} + {description_append.strip()}".strip(" +")
            if description_append.strip() and description_append.strip() not in old_desc
            else old_desc
        )
        new_version = int(existing.get("version", 1)) + 1
        short_date, full_ts = _now_date_stamps()
        display_title = f"{base_name} V{new_version} ({short_date})"

        history = list(existing.get("history") or [])
        if not history:
            # Backfill V1 snapshot if skill predated v0.8 history array
            history.append({
                "version": int(existing.get("version", 1)),
                "display_title": existing.get("display_title") or f"{base_name} V{existing.get('version', 1)}",
                "date": existing.get("updated_date") or full_ts,
                "description": old_desc,
                "step_count": len(existing.get("steps") or []),
                "steps": list(existing.get("steps") or []),
            })
        history.append({
            "version": new_version,
            "display_title": display_title,
            "date": full_ts,
            "description": new_desc,
            "step_count": len(merged_steps),
            "steps": merged_steps,
        })

        skills[key] = {
            "name": base_name,
            "display_title": display_title,
            "description": new_desc,
            "steps": merged_steps,
            "shell_command": shell_command.strip() or str(existing.get("shell_command", "")),
            "shortcut_name": shortcut_name.strip() or str(existing.get("shortcut_name", "")),
            "version": new_version,
            "updated_date": full_ts,
            "approved": bool(approved),
            "history": history[-20:],
        }
        self._save(skills)
        return {
            "success": True,
            "skill_key": key,
            "display_title": display_title,
            "extended": True,
            "added_steps": len(extra_steps),
            "total_steps": len(merged_steps),
            "version": new_version,
            "updated_date": full_ts,
            "approved": bool(approved),
            "history_count": len(skills[key]["history"]),
        }

    def approve_skill(self, name: str) -> dict[str, Any]:
        skills = self._load()
        key = self._resolve_key(skills, name)
        if key not in skills:
            return {"success": False, "error": f"Skill '{name}' not found."}
        skills[key]["approved"] = True
        self._save(skills)
        return {"success": True, "skill_key": key, "display_title": skills[key].get("display_title"), "approved": True}

    def rollback_skill(self, name: str, target_version: int) -> dict[str, Any]:
        skills = self._load()
        key = self._resolve_key(skills, name)
        if key not in skills:
            return {"success": False, "error": f"Skill '{name}' not found."}
        entry = skills[key]
        hist = list(entry.get("history") or [])
        snap = next((h for h in hist if int(h.get("version", 0)) == int(target_version)), None)
        if snap is None:
            return {"success": False, "error": f"Version V{target_version} not found in '{name}' history."}
        entry["steps"] = list(snap.get("steps") or [])
        entry["description"] = str(snap.get("description", entry.get("description", "")))
        entry["version"] = int(snap["version"])
        entry["display_title"] = str(snap.get("display_title") or f"{entry['name']} V{target_version}")
        entry["updated_date"] = str(snap.get("date") or entry.get("updated_date", ""))
        self._save(skills)
        return {"success": True, "skill_key": key, "restored_version": target_version, "display_title": entry["display_title"]}

    def delete_skill(self, name: str) -> dict[str, Any]:
        skills = self._load()
        key = self._resolve_key(skills, name)
        existed = key in skills
        skills.pop(key, None)
        self._save(skills)
        return {"success": True, "removed": existed, "skill_key": key}

    def list_skills(self) -> dict[str, Any]:
        skills = self._load()
        return {"success": True, "count": len(skills), "skills": skills}

    def get_skill(self, name: str) -> dict[str, Any] | None:
        skills = self._load()
        key = self._resolve_key(skills, name)
        return skills.get(key)

    def format_for_prompt(self) -> str:
        skills = self._load()
        if not skills:
            return ""
        lines = ["SAVED CUSTOM TANDEM SKILLS (`~/.tandem/skills.json` — replay via `manage_custom_skill(operation='run', name=...)` or upgrade via `operation='extend'`):"]
        for k, v in skills.items():
            title = v.get("display_title") or f"{v.get('name')} V{v.get('version', 1)}"
            n_steps = len(v.get("steps") or [])
            status = "APPROVED" if v.get("approved", True) else "PENDING APPROVAL"
            lines.append(f"- {k} ['{title}' • {n_steps} steps • {status}]: {v.get('description', '')}")
        return "\n".join(lines)


async def run_macos_shortcuts_action(
    operation: str = "list",
    shortcut_name: str = "",
    input_text: str = "",
) -> dict[str, Any]:
    """Integrates directly with Apple's native `/usr/bin/shortcuts` engine (Sky's signature macOS Shortcuts bridge)."""
    op = operation.lower().strip()
    if not os.path.exists("/usr/bin/shortcuts"):
        return {"success": False, "error": "/usr/bin/shortcuts is not available on this macOS version."}

    if op == "list":
        proc = await asyncio.create_subprocess_exec(
            "/usr/bin/shortcuts",
            "list",
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.PIPE,
        )
        out, err = await proc.communicate()
        items = [line.strip() for line in out.decode("utf-8", errors="replace").splitlines() if line.strip()]
        return {"success": proc.returncode == 0, "count": len(items), "shortcuts": items[:80], "stderr": err.decode("utf-8", errors="replace").strip()}

    if op == "run":
        if not shortcut_name.strip():
            return {"success": False, "error": "shortcut_name is required to run a macOS Shortcut."}
        cmd = ["/usr/bin/shortcuts", "run", shortcut_name.strip()]
        proc = await asyncio.create_subprocess_exec(
            *cmd,
            stdin=asyncio.subprocess.PIPE if input_text else None,
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.PIPE,
        )
        out, err = await proc.communicate(input=input_text.encode("utf-8") if input_text else None)
        return {
            "success": proc.returncode == 0,
            "shortcut": shortcut_name.strip(),
            "output": out.decode("utf-8", errors="replace").strip()[:4000],
            "error": err.decode("utf-8", errors="replace").strip()[:1000] if proc.returncode != 0 else "",
        }

    return {"success": False, "error": f"Unknown shortcuts operation '{operation}' (use 'list' or 'run')."}
