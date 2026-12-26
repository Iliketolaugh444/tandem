from __future__ import annotations

from pathlib import Path
from typing import Any
import pytest

from tandem_core.fast_router import FastReflexRouter
from tandem_core.live_orchestrator import build_live_tool_declarations
from tandem_core.memory_vault import MemoryVault
from tandem_core.web_lookup import parse_view_count


def test_parse_view_count_handles_all_youtube_formats() -> None:
    assert parse_view_count("1.2 thousand views") == 1200
    assert parse_view_count("45K views") == 45000
    assert parse_view_count("2.5M views") == 2500000
    assert parse_view_count("1.1 billion views") == 1100000000
    assert parse_view_count("978 views") == 978
    assert parse_view_count("1,420 views") == 1420
    assert parse_view_count("No views") == 0
    assert parse_view_count("") == 0


def test_memory_vault_persists_facts_and_formats_prompt(tmp_path: Path) -> None:
    vault_file = tmp_path / "memory.json"
    vault = MemoryVault(vault_path=vault_file)

    res = vault.remember("Favorite IDE", "Antigravity")
    assert res["success"] is True
    assert res["saved_key"] == "favorite_ide"

    # Reload fresh instance from disk to verify persistence & clean shareable empty-seed default
    vault2 = MemoryVault(vault_path=vault_file)
    all_mem = vault2.all_memories()
    assert all_mem == {"favorite_ide": "Antigravity"}

    prompt_block = vault2.format_for_prompt()
    assert "favorite_ide: Antigravity" in prompt_block

    forget_res = vault2.forget("Favorite IDE")
    assert forget_res["removed"] is True
    assert "favorite_ide" not in vault2.all_memories()


class TilingFakeBridge:
    def __init__(self) -> None:
        self.scripts: list[str] = []

    async def call(self, method: str, params: dict[str, Any] | None = None, timeout: float = 15.0) -> dict[str, Any]:
        p = params or {}
        if method == "get_status":
            return {"screen_width": 2560, "screen_height": 1440}
        if method == "run_applescript":
            s = str(p.get("script", ""))
            self.scripts.append(s)
            return {"success": True, "output": "OK"}
        return {"success": True}


@pytest.mark.asyncio
async def test_snap_or_tile_windows_places_two_apps_side_by_side() -> None:
    bridge = TilingFakeBridge()
    router = FastReflexRouter(bridge=bridge)  # type: ignore[arg-type]

    res = await router.snap_or_tile_windows("Google Chrome", layout="side_by_side", second_app_name="TextEdit")
    assert res["success"] is True
    assert len(bridge.scripts) == 2
    assert "{0, 25}" in bridge.scripts[0]
    assert "{1280, 25}" in bridge.scripts[1]


def test_live_declarations_expose_youtube_tiling_system_and_memory_tools() -> None:
    tools = build_live_tool_declarations()
    decls = {d.name: d for d in (tools[0].function_declarations or [])}
    for expected in (
        "lookup_youtube_or_web",
        "snap_or_tile_windows",
        "macos_system_control",
        "remember_user_fact",
        "execute_complex_goal",
        "steer_active_goal",
        "find_and_open_on_mac",
        "draw_hud_sketch",
    ):
        assert expected in decls, f"Missing live tool declaration: {expected}"
