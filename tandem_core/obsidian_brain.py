from __future__ import annotations

import asyncio
from datetime import datetime
import json
import os
from pathlib import Path
import re
import urllib.parse
from typing import Any


SKIP_VAULT_DIRS = {".obsidian", ".git", ".trash", "node_modules", ".venv", "__pycache__"}
WIKILINK_RE = re.compile(r"\[\[([^\]|#]+)(?:[|#][^\]]*)?\]\]")


def discover_local_obsidian_vault(explicit_override: str = "") -> Path | None:
    """Auto-discovers the user's active local Obsidian vault on macOS from:
    1. Explicit `explicit_override` or `TANDEM_OBSIDIAN_VAULT` environment variable, OR
    2. Official Obsidian desktop registry `~/Library/Application Support/obsidian/obsidian.json`
       (preferring vaults marked `"open": true`, then most recently opened `ts`).
    Zero personal paths are hardcoded in source code."""
    cand = explicit_override.strip() or os.environ.get("TANDEM_OBSIDIAN_VAULT", "").strip()
    if cand:
        p = Path(os.path.expanduser(cand))
        if p.exists() and p.is_dir():
            return p

    obs_cfg = Path.home() / "Library" / "Application Support" / "obsidian" / "obsidian.json"
    if not obs_cfg.exists():
        return None
    try:
        raw = json.loads(obs_cfg.read_text(encoding="utf-8"))
        vaults = raw.get("vaults") or {}
        if not isinstance(vaults, dict):
            return None
        entries: list[tuple[bool, int, Path]] = []
        for info in vaults.values():
            if not isinstance(info, dict):
                continue
            vp = Path(str(info.get("path", "")))
            if vp.exists() and vp.is_dir():
                is_open = bool(info.get("open", False))
                ts = int(info.get("ts", 0))
                entries.append((is_open, ts, vp))
        if not entries:
            return None
        entries.sort(key=lambda item: (item[0], item[1]), reverse=True)
        return entries[0][2]
    except Exception:
        return None


class ObsidianBrain:
    """100% Local Apple Silicon Obsidian Vault Second-Brain Connector.
    Reads character sheets, project bibles, episode lore, and team hubs in `<25ms` locally,
    and writes/appends structured Markdown notes & brainstorm beat-sheets directly into the user's vault."""

    def __init__(self, vault_path: Path | None = None) -> None:
        self._explicit_path = vault_path

    def resolve_vault(self) -> Path | None:
        if self._explicit_path is not None and self._explicit_path.exists():
            return self._explicit_path
        return discover_local_obsidian_vault()

    def iter_markdown_files(self, vault: Path, folder_filter: str = "") -> list[Path]:
        filt = folder_filter.strip().lower()
        notes: list[Path] = []
        for root, dirs, files in os.walk(vault):
            dirs[:] = [d for d in dirs if d not in SKIP_VAULT_DIRS and not d.startswith(".")]
            rel_dir = os.path.relpath(root, vault)
            if filt and filt not in rel_dir.lower():
                continue
            for fn in files:
                if fn.endswith(".md") and not fn.startswith("."):
                    notes.append(Path(root) / fn)
        return notes

    def vault_status(self) -> dict[str, Any]:
        vault = self.resolve_vault()
        if vault is None:
            return {
                "success": True,
                "linked": False,
                "vault_name": "",
                "vault_path": "",
                "note_count": 0,
                "top_folders": [],
                "message": "No local Obsidian vault detected yet (open a vault in Obsidian or set TANDEM_OBSIDIAN_VAULT).",
            }

        notes = self.iter_markdown_files(vault)
        top_folders = sorted(
            [
                p.name
                for p in vault.iterdir()
                if p.is_dir() and p.name not in SKIP_VAULT_DIRS and not p.name.startswith(".")
            ]
        )
        characters: list[str] = []
        for char_dir_name in ("Character", "Characters", "02 Characters"):
            cdir = vault / char_dir_name
            if cdir.exists() and cdir.is_dir():
                characters.extend(
                    sorted(p.stem for p in cdir.iterdir() if not p.name.startswith("."))[:16]
                )
        projects: list[str] = []
        for proj_dir_name in ("Projects", "03 Projects", "Stories", "03 Stories", "Episodes", "Games"):
            pdir = vault / proj_dir_name
            if pdir.exists() and pdir.is_dir():
                projects.extend(
                    sorted(p.stem for p in pdir.iterdir() if not p.name.startswith("."))[:12]
                )

        return {
            "success": True,
            "linked": True,
            "vault_name": vault.name,
            "vault_path": str(vault),
            "note_count": len(notes),
            "top_folders": top_folders[:18],
            "characters_discovered": list(dict.fromkeys(characters))[:16],
            "projects_and_stories_discovered": list(dict.fromkeys(projects))[:18],
        }

    def compact_prompt_summary(self) -> str:
        st = self.vault_status()
        if not st.get("linked"):
            return ""
        chars = ", ".join(st.get("characters_discovered") or [])
        projs = ", ".join((st.get("projects_and_stories_discovered") or [])[:10])
        folders = ", ".join((st.get("top_folders") or [])[:10])
        lines = [
            f"LINKED LOCAL OBSIDIAN VAULT (`obsidian_vault_action` & `creative_studio_director`): '{st['vault_name']}' ({st['note_count']} markdown notes on disk).",
            f"  - Vault Folders: {folders}",
        ]
        if chars:
            lines.append(f"  - Known Characters: {chars}")
        if projs:
            lines.append(f"  - Known Stories / Projects: {projs}")
        lines.append(
            "  - Whenever the user asks about their brand, characters, episodes, lore, or has writer's block, query `obsidian_vault_action` or `creative_studio_director` to ground your ideas in their actual Obsidian notes!"
        )
        return "\n".join(lines)

    def search_notes(self, query: str, folder_filter: str = "", max_results: int = 6) -> dict[str, Any]:
        vault = self.resolve_vault()
        if vault is None:
            return {"success": False, "error": "No Obsidian vault linked on this Mac."}

        tokens = [
            t.lower()
            for t in re.findall(r"[a-zA-Z0-9_]{2,}", query)
            if t.lower() not in {"the", "and", "for", "with", "about", "from", "what", "that", "this", "note", "notes", "obsidian"}
        ]
        notes = self.iter_markdown_files(vault, folder_filter=folder_filter)
        scored_hits: list[tuple[float, Path, str]] = []

        for path in notes:
            rel = str(path.relative_to(vault))
            rel_low = rel.lower()
            stem_low = path.stem.lower()
            try:
                body = path.read_text(encoding="utf-8", errors="replace")
            except OSError:
                continue
            if not body.strip():
                continue
            body_low = body.lower()

            score = 0.0
            if not tokens:
                # If empty query, surface hub / start-here / character overview notes
                if any(k in stem_low for k in ("start here", "hub", "map", "character", "guide")):
                    score = 100.0
            else:
                q_low = query.strip().lower()
                if q_low in stem_low:
                    score += 600.0
                elif q_low in rel_low:
                    score += 420.0
                if q_low in body_low:
                    score += 240.0
                for tok in tokens:
                    if tok in stem_low:
                        score += 180.0
                    elif tok in rel_low:
                        score += 110.0
                    hits_in_body = min(6, body_low.count(tok))
                    score += hits_in_body * 32.0

            if "99 archive" in rel_low:
                score *= 0.45  # Prefer active creative notes over legacy archive

            if score > 0:
                snippet = self._extract_best_snippet(body, tokens)
                scored_hits.append((score, path, snippet))

        scored_hits.sort(key=lambda x: x[0], reverse=True)
        results = [
            {
                "relative_path": str(p.relative_to(vault)),
                "title": p.stem,
                "score": round(sc, 1),
                "snippet": snip,
                "wikilinks": WIKILINK_RE.findall(snip)[:8],
            }
            for sc, p, snip in scored_hits[: max(1, min(15, int(max_results)))]
        ]
        return {
            "success": True,
            "vault_name": vault.name,
            "query": query,
            "match_count": len(results),
            "results": results,
        }

    def read_note(self, note_query_or_path: str, max_chars: int = 4500) -> dict[str, Any]:
        vault = self.resolve_vault()
        if vault is None:
            return {"success": False, "error": "No Obsidian vault linked on this Mac."}

        q = note_query_or_path.strip()
        if not q:
            return {"success": False, "error": "note_query_or_path is required."}

        direct = (vault / q) if q.endswith(".md") else (vault / f"{q}.md")
        target: Path | None = direct if (direct.exists() and direct.is_file()) else None

        if target is None:
            q_low = q.lower().removesuffix(".md")
            best_score = -1
            for p in self.iter_markdown_files(vault):
                rel_low = str(p.relative_to(vault)).lower()
                st_low = p.stem.lower()
                sc = 0
                if st_low == q_low:
                    sc = 1000
                elif q_low in st_low:
                    sc = 650
                elif q_low in rel_low:
                    sc = 450
                if "99 archive" in rel_low:
                    sc -= 200
                if sc > best_score and sc > 0:
                    best_score = sc
                    target = p

        if target is None:
            return {"success": False, "error": f"No Obsidian note matching '{q}' found in '{vault.name}'."}

        content = target.read_text(encoding="utf-8", errors="replace")
        links = list(dict.fromkeys(WIKILINK_RE.findall(content)))[:20]
        return {
            "success": True,
            "vault_name": vault.name,
            "relative_path": str(target.relative_to(vault)),
            "title": target.stem,
            "wikilinks": links,
            "content": content[:max_chars],
            "truncated": len(content) > max_chars,
        }

    async def write_or_append_note(
        self,
        title: str,
        content: str,
        folder: str = "00 Inbox",
        mode: str = "create_or_append",
        open_in_obsidian: bool = False,
    ) -> dict[str, Any]:
        vault = self.resolve_vault()
        if vault is None:
            return {"success": False, "error": "No Obsidian vault linked on this Mac."}

        clean_title = re.sub(r'[<>:"/\\|?*]', "-", title.strip()).strip(" .") or f"Tandem Note {datetime.now().strftime('%Y-%m-%d %H%M')}"
        if clean_title.endswith(".md"):
            clean_title = clean_title[:-3]

        clean_folder = folder.strip().strip("/")
        dest_dir = (vault / clean_folder).resolve() if clean_folder else vault.resolve()
        # Security boundary: ensure destination stays strictly inside `vault.resolve()`
        if vault.resolve() not in (dest_dir, *dest_dir.parents):
            return {"success": False, "error": "Target folder must reside inside the linked Obsidian vault."}

        dest_dir.mkdir(parents=True, exist_ok=True)
        note_path = dest_dir / f"{clean_title}.md"
        now_str = datetime.now().strftime("%Y-%m-%d %H:%M")

        m = mode.strip().lower()
        if note_path.exists() and m in ("append", "create_or_append"):
            existing = note_path.read_text(encoding="utf-8", errors="replace")
            updated = existing.rstrip() + f"\n\n---\n### Tandem Studio Entry ({now_str})\n{content.strip()}\n"
            note_path.write_text(updated, encoding="utf-8")
            action_taken = "appended"
        else:
            frontmatter = (
                f"---\n"
                f"created: \"{now_str}\"\n"
                f"source: tandem-studio\n"
                f"tags:\n"
                f"  - tandem\n"
                f"  - studio-spark\n"
                f"---\n\n"
            )
            body = content.strip()
            if not body.startswith("# "):
                body = f"# {clean_title}\n\n{body}"
            note_path.write_text(frontmatter + body + "\n", encoding="utf-8")
            action_taken = "created"

        rel_path = str(note_path.relative_to(vault))
        if open_in_obsidian:
            uri = (
                f"obsidian://open?vault={urllib.parse.quote(vault.name)}"
                f"&file={urllib.parse.quote(rel_path)}"
            )
            proc = await asyncio.create_subprocess_exec("/usr/bin/open", uri)
            await proc.communicate()

        return {
            "success": True,
            "action": action_taken,
            "vault_name": vault.name,
            "relative_path": rel_path,
            "absolute_path": str(note_path),
            "opened_in_obsidian": open_in_obsidian,
        }

    @staticmethod
    def _extract_best_snippet(body: str, tokens: list[str], window: int = 340) -> str:
        clean = re.sub(r"\s+", " ", body).strip()
        if not tokens or len(clean) <= window:
            return clean[:window]
        low = clean.lower()
        for tok in tokens:
            idx = low.find(tok)
            if idx >= 0:
                start = max(0, idx - 80)
                return clean[start : start + window].strip()
        return clean[:window]
