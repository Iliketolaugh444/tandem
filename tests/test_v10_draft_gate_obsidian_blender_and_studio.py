from __future__ import annotations

from pathlib import Path
from typing import Any

import pytest

import tandem_core.builtin_browser_mcp as bmcp_mod
import tandem_core.mcp_hub as hub_mod
from tandem_core.fast_router import FastReflexRouter
from tandem_core.live_orchestrator import build_live_tool_declarations
from tandem_core.memory_vault import MemoryVault
from tandem_core.obsidian_brain import ObsidianBrain


class V10MockBridge:
    def __init__(self) -> None:
        self.calls: list[tuple[str, dict[str, Any]]] = []

    async def call(self, method: str, params: dict[str, Any] | None = None, timeout: float = 10.0) -> dict[str, Any]:
        p = dict(params or {})
        self.calls.append((method, p))

        if method == "verified_paste":
            sent = bool(p.get("submit", True))
            return {
                "success": True,
                "verified_paste": True,
                "verified_sent": sent,
                "staged_as_draft_awaiting_approval": not sent,
                "composer_coords": [640.0, 820.0],
            }

        if method == "click_by_text":
            return {
                "success": True,
                "matched_label": str(p.get("target_text", "")),
                "app_name": str(p.get("app_name", "Grok Bot")),
            }

        return {"success": True}


@pytest.mark.asyncio
async def test_draft_before_send_gate_stages_text_and_sends_only_on_approval(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr(bmcp_mod, "BROWSER_STATE_FILE", tmp_path / "browser_state.json")
    monkeypatch.setattr(hub_mod, "MCP_REGISTRY_PATH", tmp_path / "mcp_servers.json")

    bridge = V10MockBridge()
    router = FastReflexRouter(bridge=bridge, control_mode="full")  # type: ignore[arg-type]
    router.enforce_draft_gate_in_test = True
    assert router.confirm_before_send is True

    # 1. Even if the model passes `submit=True` while the user pauses mid-thought,
    #    Draft-Before-Send stages the draft in the input box WITHOUT pressing Return!
    staged = await router.draft_or_edit_text_in_field(
        operation="set",
        text="Can we bring Season 2 episode times down from 19 minutes to 5 minutes?",
        field_hint="Message Social Writer",
        app_name="Grok Bot",
        submit=True,
    )
    assert staged["success"] is True
    assert staged["submitted"] is False
    assert staged["staged_as_draft_awaiting_approval"] is True
    assert not any(m == "press_hotkey" and p.get("chord") == "return" for m, p in bridge.calls)

    # 2. User finishes thinking / approves ("Looks good, send it") -> `confirm_and_send_draft()` dispatches Return!
    sent = await router.confirm_and_send_draft()
    assert sent["success"] is True
    assert sent["sent_via"] == "return"
    assert any(m == "press_hotkey" and p.get("chord") == "return" for m, p in bridge.calls)

    # 3. `handoff_to_app_or_agent(..., auto_submit=True)` ALSO respects the Draft-Before-Send gate unless `force_send_now=True`!
    bridge.calls.clear()
    handoff = await router.handoff_to_app_or_agent(
        app_name="Grok Bot",
        message="Draft a punchy cold open for Episode 1",
        target_chat_or_agent="Social Writer",
        auto_submit=True,
    )
    assert handoff["success"] is True
    assert handoff["staged_as_draft_awaiting_approval"] is True
    vp_calls = [p for m, p in bridge.calls if m == "verified_paste"]
    assert vp_calls and vp_calls[-1]["submit"] is False

    # 4. Toggling `confirm_before_send=False` via `set_tandem_mode` allows immediate auto-send when desired,
    #    and `hud_dock_layout='left'` docks the draggable HUD bar as a left vertical column!
    mode_res = await router.set_tandem_mode(hud_dock_layout="left", confirm_before_send=False)
    assert mode_res["success"] is True
    assert mode_res["updated"]["hud_dock_layout"] == "left"
    assert mode_res["updated"]["confirm_before_send"] is False

    auto_sent = await router.draft_or_edit_text_in_field(
        operation="set",
        text="Quick fire message",
        app_name="Grok Bot",
        submit=True,
    )
    assert auto_sent["submitted"] is True
    assert auto_sent["staged_as_draft_awaiting_approval"] is False


@pytest.mark.asyncio
async def test_obsidian_second_brain_and_creative_studio_director_storyboard(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr(bmcp_mod, "BROWSER_STATE_FILE", tmp_path / "browser_state.json")
    monkeypatch.setattr(hub_mod, "MCP_REGISTRY_PATH", tmp_path / "mcp_servers.json")
    # Force deterministic offline Studio pitch so unit tests stay 100% fast & hermetic
    monkeypatch.setenv("GEMINI_API_KEY", "")

    vault_dir = tmp_path / "Creator Universe Vault"
    (vault_dir / "Character").mkdir(parents=True)
    (vault_dir / "03 Stories").mkdir(parents=True)
    (vault_dir / "00 Inbox").mkdir(parents=True)

    (vault_dir / "Character" / "Nova.md").write_text(
        "# Nova\nChaotic inventor robot obsessed with over-caffeinated schemes and [[Atlas]]'s starship.\n",
        encoding="utf-8",
    )
    (vault_dir / "Character" / "Atlas.md").write_text(
        "# Atlas\nDeadpan starship captain who roasts everyone in 5 words or less.\n",
        encoding="utf-8",
    )
    (vault_dir / "03 Stories" / "Episode Blueprint.md").write_text(
        "# Episode Blueprint\nTight 5-minute comedic escalation with [[Nova]] and [[Atlas]].\n",
        encoding="utf-8",
    )

    bridge = V10MockBridge()
    router = FastReflexRouter(bridge=bridge, control_mode="full")  # type: ignore[arg-type]
    router.obsidian = ObsidianBrain(vault_path=vault_dir)
    router.memory = MemoryVault(vault_path=tmp_path / "memory.json")
    router.memory.remember("episode_length", "5 minutes fast-paced comedy")

    # 1. Vault status discovers characters, stories, and note counts locally in <25ms
    st = await router.obsidian_vault_action("status")
    assert st["linked"] is True
    assert st["vault_name"] == "Creator Universe Vault"
    assert st["note_count"] == 3
    assert "Nova" in st["characters_discovered"]
    assert "Atlas" in st["characters_discovered"]

    # 2. Search & read extracts snippet + `[[wikilinks]]`
    hits = await router.obsidian_vault_action("search", query_or_title="Nova starship")
    assert hits["success"] is True
    assert hits["match_count"] >= 1
    assert hits["results"][0]["title"] == "Nova"

    note = await router.obsidian_vault_action("read", query_or_title="Nova")
    assert note["success"] is True
    assert "Atlas" in note["wikilinks"]

    # 3. Path-traversal guard prevents writing outside the vault
    traversal = await router.obsidian.write_or_append_note(
        title="Escape",
        content="nope",
        folder="../../outside",
    )
    assert traversal["success"] is False

    # 4. `creative_studio_director` grounds in Obsidian lore, projects 5 HUD storyboard shapes
    #    (3 Act cards + 2 connecting arrows), AND writes a formatted beat-sheet into `00 Inbox/`!
    monkeypatch.setattr("tandem_core.config.TandemConfig.from_env", lambda: type("C", (), {"api_key": ""})())
    studio = await router.creative_studio_director(
        topic_or_block="Nova tries to automate Atlas's starship bridge",
        format_style="5-minute animated comedy short",
        save_to_obsidian=True,
    )
    assert studio["success"] is True
    assert studio["storyboard_projected_on_screen"] is True
    hud_draws = [p for m, p in bridge.calls if m == "draw_hud"]
    assert len(hud_draws) == 5  # 3 glowing Act cards + 2 flow arrows!

    saved_info = studio["saved_obsidian_note"]
    assert saved_info is not None and saved_info["success"] is True
    beat_sheet_file = vault_dir / saved_info["relative_path"]
    assert beat_sheet_file.exists()
    beat_md = beat_sheet_file.read_text(encoding="utf-8")
    assert "## 3-Act Storyboard" in beat_md
    assert "## Blender 3D Set Blueprint" in beat_md
    assert "[[Nova]]" in beat_md


@pytest.mark.asyncio
async def test_upgraded_blender_bpy_mcp_synthesis_and_handshake(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr(hub_mod, "MCP_REGISTRY_PATH", tmp_path / "mcp_servers.json")
    monkeypatch.setattr(hub_mod, "CUSTOM_MCPS_DIR", tmp_path / "custom_mcps")

    bridge = V10MockBridge()
    hub = hub_mod.MCPHub(bridge=bridge)  # type: ignore[arg-type]

    built = await hub.connect_or_build_app_mcp("Blender")
    assert built["success"] is True
    tools = set(built["tools"])
    # Verify real deep `bpy` 3D modeling & scene tools (not just generic UI clicks!)
    assert "blender_inspect_3d_scene" in tools
    assert "blender_execute_bpy_python" in tools
    assert "blender_build_3d_preset" in tools
    assert "blender_render_preview" in tools
    assert (tmp_path / "custom_mcps" / "_blender_live_listener.py").exists()


def test_v10_live_tool_declarations_exposed() -> None:
    tools = build_live_tool_declarations()
    names = {fd.name for t in tools for fd in (t.function_declarations or [])}
    assert "confirm_and_send_draft" in names
    assert "obsidian_vault_action" in names
    assert "creative_studio_director" in names
