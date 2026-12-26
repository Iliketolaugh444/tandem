from __future__ import annotations

from pathlib import Path
from typing import Any

import pytest

import tandem_core.builtin_browser_mcp as bmcp_mod
import tandem_core.mcp_hub as hub_mod
from tandem_core.config import TandemConfig
from tandem_core.fast_router import FastReflexRouter
from tandem_core.live_orchestrator import build_live_tool_declarations
from tandem_core.skills_vault import SkillsVault
from tandem_core.task_engine import TaskEngine


class V09MockBridge:
    def __init__(self) -> None:
        self.calls: list[tuple[str, dict[str, Any]]] = []
        self.opened_urls: list[str] = []

    async def call(self, method: str, params: dict[str, Any] | None = None, timeout: float = 10.0) -> dict[str, Any]:
        p = dict(params or {})
        self.calls.append((method, p))

        if method == "click_by_text":
            return {
                "success": True,
                "matched_label": f"{p.get('target_text')} @{p.get('near_text') or 'target'}",
                "app_name": p.get("app_name", "Google Chrome"),
                "web_content_only_used": bool(p.get("web_content_only", False)),
            }

        if method == "harvest_content":
            return {
                "success": True,
                "app_name": "Google Chrome",
                "active_url": "https://x.com/home",
                "window_center_norm_x": 750,
                "window_center_norm_y": 520,
                "window_rect": [1280, 25, 1280, 1320],
                "blocks": [
                    {
                        "text": "Who to follow | Random Account 1 | Follow | Random Account 2",
                        "permalink_url": "",
                        "norm_x": 920,
                        "norm_y": 300,
                    },
                    {
                        "text": "Trending now · AI Agents · 2,499 posts",
                        "permalink_url": "https://x.com/explore/tabs/trending",
                        "norm_x": 740,
                        "norm_y": 350,
                    },
                    {
                        "text": "ComedyGold | @comedygold | My dog just stared at my Roomba like it owes him rent | 48.2K likes 6.3K reposts",
                        "permalink_url": "https://x.com/comedygold/status/1928374655647382910",
                        "norm_x": 740,
                        "norm_y": 540,
                    },
                ],
            }

        if method == "workflow_recorder":
            if p.get("operation") == "stop":
                return {
                    "success": True,
                    "recording": False,
                    "steps": [
                        {"op": "click_text", "app_name": "Google Chrome", "target_text": "Home"},
                        {"op": "click_text", "app_name": "Google Chrome", "target_text": "Home"},
                        {"op": "click_text", "app_name": "Google Chrome", "target_text": "Search and explore"},
                        {"op": "click_text", "app_name": "Google Chrome", "target_text": "(1) Explore / X"},
                    ],
                }
            return {"success": True, "recording": True}

        return {"success": True}


@pytest.mark.asyncio
async def test_browser_mcp_defaults_on_with_web_scoping_and_cpu_saver_toggle(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr(bmcp_mod, "BROWSER_STATE_FILE", tmp_path / "browser_state.json")
    monkeypatch.setattr(hub_mod, "MCP_REGISTRY_PATH", tmp_path / "mcp_servers.json")

    bridge = V09MockBridge()
    router = FastReflexRouter(bridge=bridge, control_mode="full")  # type: ignore[arg-type]
    await router.open_or_focus_app("Google Chrome")

    # 1. Default click in Chrome routes automatically through `tandem-browser` MCP with `web_content_only=True`!
    res = await router.click_element_by_text("Follow", near_text="alex_dev")
    assert res["success"] is True
    assert res.get("via_mcp") == "tandem-browser"
    assert res.get("web_content_only_used") is True

    # 2. Turning `tandem-browser` OFF (CPU Saver) disables MCP calls cleanly, and turning ON restores it!
    off = await router.mcp_hub.set_server_enabled("tandem-browser", False)
    assert off["enabled"] is False
    assert router.mcp_hub.is_server_enabled("tandem-browser") is False
    blocked = await router.mcp_hub.call_tool("tandem-browser", "browser_get_state")
    assert blocked["success"] is False and "CPU Saver" in blocked["error"]

    on = await router.mcp_hub.set_server_enabled("tandem-browser", True)
    assert on["enabled"] is True
    assert router.mcp_hub.is_server_enabled("tandem-browser") is True


@pytest.mark.asyncio
async def test_blocks_hallucinated_status_urls_and_auto_opens_verified_viral_post(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr(bmcp_mod, "BROWSER_STATE_FILE", tmp_path / "browser_state.json")
    monkeypatch.setattr(hub_mod, "MCP_REGISTRY_PATH", tmp_path / "mcp_servers.json")

    bridge = V09MockBridge()
    router = FastReflexRouter(bridge=bridge, control_mode="full")  # type: ignore[arg-type]
    await router.open_or_focus_app("Google Chrome")

    # 1. Unverified hallucinated `/status/<digits>` URL MUST be blocked before opening a dead "This post doesn't exist" tab!
    fake_nav = await router.mcp_hub.browser_ctrl.open_url("https://x.com/random_person/status/213572033524670958")
    assert fake_nav["success"] is False
    assert "BLOCKED" in fake_nav["error"]

    # 2. `scan_and_curate_content` on vague "find me a viral post on X that we can respond to with a comical reply":
    #    - Strips "Who to follow" sidebar noise
    #    - Filters out non-status trend headers in favor of real `/status/` posts
    #    - AUTOMATICALLY opens the winning post on screen (`opened_on_screen_now=True`)!
    async def _hermetic_browser_mcp(action: str, target_or_url: str = "", **_: Any) -> dict[str, Any]:
        if action == "open_url":
            assert target_or_url.rstrip("/") in bmcp_mod.VERIFIED_HARVESTED_URLS
            bridge.opened_urls.append(target_or_url)
        return {"success": True, "opened_url": target_or_url}

    router.browser_mcp_action = _hermetic_browser_mcp  # type: ignore[method-assign]
    engine = TaskEngine(config=TandemConfig(api_key=""), bridge=bridge, router=router)  # type: ignore[arg-type]

    scan = await engine.scan_and_curate_content(
        goal="Find me a viral post on X that we can respond to with a comical reply",
        max_scrolls=2,
    )
    assert scan["success"] is True
    assert "comedygold" in scan["best_match"].lower()
    assert scan["opened_on_screen_now"] is True
    assert "https://x.com/comedygold/status/1928374655647382910" in bridge.opened_urls


@pytest.mark.asyncio
async def test_dejanked_teach_recorder_dedupes_strips_tab_noise_and_runs_hybrid_scan(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr(bmcp_mod, "BROWSER_STATE_FILE", tmp_path / "browser_state.json")
    monkeypatch.setattr(hub_mod, "MCP_REGISTRY_PATH", tmp_path / "mcp_servers.json")

    bridge = V09MockBridge()
    router = FastReflexRouter(bridge=bridge, control_mode="full")  # type: ignore[arg-type]
    router.skills = SkillsVault(vault_path=tmp_path / "skills.json")

    async def _hermetic_browser_mcp(action: str, target_or_url: str = "", **_: Any) -> dict[str, Any]:
        if action == "open_url":
            bridge.opened_urls.append(target_or_url)
        return {"success": True, "opened_url": target_or_url}

    router.browser_mcp_action = _hermetic_browser_mcp  # type: ignore[method-assign]
    _ = TaskEngine(config=TandemConfig(api_key=""), bridge=bridge, router=router)  # type: ignore[arg-type]

    saved = await router.manage_custom_skill(
        operation="stop_and_save_taught",
        name="X Viral Trend Curation and Reply",
        description="Navigate X and find a viral post we can reply to",
    )
    assert saved["success"] is True
    sk = router.skills.get_skill("X Viral Trend Curation and Reply")
    assert sk is not None
    steps = sk["steps"]
    # Duplicate 'Home' collapsed to 1, '(1) Explore / X' stripped, and intelligent `scan_content` appended!
    assert len(steps) == 3
    assert steps[0]["target_text"] == "Home"
    assert steps[1]["target_text"] == "Search and explore"
    assert steps[2]["op"] == "scan_content"

    # Replaying the skill runs BOTH navigation clicks AND the viral post curation + auto-open!
    ran = await router.manage_custom_skill(operation="run", name="X Viral Trend Curation and Reply")
    assert ran["success"] is True
    assert "https://x.com/comedygold/status/1928374655647382910" in bridge.opened_urls


@pytest.mark.asyncio
async def test_surgical_voice_text_editing_tool_and_declaration() -> None:
    bridge = V09MockBridge()
    router = FastReflexRouter(bridge=bridge, control_mode="full")  # type: ignore[arg-type]

    ed = await router.draft_or_edit_text_in_field(
        operation="edit",
        text="Wait, do you see what I got cooking? called Tandem.",
        find_text="cooking?",
        replace_with="cooking!",
    )
    assert ed["success"] is True
    assert ed["resulting_text"] == "Wait, do you see what I got cooking! called Tandem."

    tools = build_live_tool_declarations()
    names = {fd.name for t in tools for fd in (t.function_declarations or [])}
    assert "draft_or_edit_text_in_field" in names
