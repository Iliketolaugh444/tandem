from __future__ import annotations

import json
from pathlib import Path
from typing import Any

import pytest

from tandem_core.config import TandemConfig
from tandem_core.fast_router import FastReflexRouter
from tandem_core.model_providers import describe_capabilities_for_key
from tandem_core.skills_vault import SkillsVault
from tandem_core.task_engine import TaskEngine


class V08MockBridge:
    def __init__(self) -> None:
        self.opened_urls: list[str] = []
        self.scroll_points: list[tuple[float, float]] = []

    async def call(self, method: str, params: dict[str, Any] | None = None, timeout: float = 10.0) -> dict[str, Any]:
        p = dict(params or {})

        if method == "focus_input":
            # Simulate heavy React SPA where editable Search box hasn't mounted yet
            return {"success": False, "found_input": False}

        if method == "click_by_text":
            return {"success": True, "matched_label": p.get("target_text", "")}

        if method == "harvest_content":
            return {
                "success": True,
                "app_name": "Google Chrome",
                "active_url": "https://x.com/explore/tabs/trending",
                "window_center_norm_x": 750,
                "window_center_norm_y": 520,
                "window_rect": [1280, 25, 1280, 1320],
                "blocks": [
                    {
                        "text": "Claire Fry | @clairefrywx | Didn't get a flurry? Don't worry yall | 28.4K likes",
                        "permalink_url": "https://x.com/clairefrywx/status/2134303819194634687",
                        "norm_x": 745,
                        "norm_y": 410,
                        "box_x": 1340,
                        "box_y": 360,
                        "box_w": 580,
                        "box_h": 140,
                    },
                    {
                        "text": "Twilight Sparkle | @twilight | Best McFlurry take of the decade | 19.2K likes",
                        "permalink_url": "https://x.com/twilight/status/998877665544332211",
                        "norm_x": 745,
                        "norm_y": 660,
                        "box_x": 1340,
                        "box_y": 610,
                        "box_w": 580,
                        "box_h": 140,
                    },
                ],
            }

        if method == "run_applescript":
            script = str(p.get("script", ""))
            for token in script.split('"'):
                if token.startswith("http"):
                    self.opened_urls.append(token)
            return {"success": True, "output": "OK"}

        if method == "scroll":
            self.scroll_points.append((float(p.get("x", 500)), float(p.get("y", 500))))
            return {"success": True}

        if method == "workflow_recorder":
            op = p.get("operation")
            if op == "stop":
                return {
                    "success": True,
                    "recording": False,
                    "steps": [{"op": "click_text", "app_name": "Google Chrome", "target_text": "Trending"}],
                }
            return {"success": True, "recording": True}

        return {"success": True}


def test_split_screen_50_50_clamps_points_strictly_inside_pinned_right_window() -> None:
    bridge = V08MockBridge()
    router = FastReflexRouter(bridge=bridge, control_mode="full")  # type: ignore[arg-type]
    ws = router.workspace
    ws.pinned_app = "Google Chrome"
    ws.win_min_x, ws.win_min_y = 500.0, 18.0
    ws.win_max_x, ws.win_max_y = 1000.0, 950.0
    ws.window_center_x, ws.window_center_y = 750.0, 484.0

    # Default (500, 500) OR left-half Antigravity point (220, 500) must clamp strictly into Chrome (x=750)!
    cx1, _ = ws.clamp_point_to_pinned_window(500.0, 500.0)
    cx2, _ = ws.clamp_point_to_pinned_window(220.0, 500.0)
    cx3, _ = ws.clamp_point_to_pinned_window(820.0, 500.0)
    assert cx1 == 750.0
    assert cx2 == 750.0
    assert cx3 == 820.0


@pytest.mark.asyncio
async def test_scan_excludes_previous_winners_and_opens_exact_post_permalink() -> None:
    bridge = V08MockBridge()
    router = FastReflexRouter(bridge=bridge, control_mode="full")  # type: ignore[arg-type]
    await router.workspace.pin_app("Google Chrome")

    async def _fake_browser_mcp(action: str, target_or_url: str = "", **_: Any) -> dict[str, Any]:
        if action == "open_url":
            bridge.opened_urls.append(target_or_url)
        return {"success": True, "url": target_or_url}

    router.browser_mcp_action = _fake_browser_mcp  # type: ignore[method-assign]
    engine = TaskEngine(config=TandemConfig(api_key=""), bridge=bridge, router=router)  # type: ignore[arg-type]

    # Scan 1 picks #1 viral post (@clairefrywx)
    r1 = await engine.scan_and_curate_content(goal="Find a funny post about Flurry", max_scrolls=2)
    assert r1["success"] is True
    assert "clairefrywx" in r1["best_match"]
    assert r1["best_match_permalink"] == "https://x.com/clairefrywx/status/2134303819194634687"

    # Scan 2 ("Find a different one") MUST exclude @clairefrywx and select @twilight!
    r2 = await engine.scan_and_curate_content(goal="Find a different funny post about Flurry", max_scrolls=2)
    assert r2["success"] is True
    assert "twilight" in r2["best_match"].lower()
    assert r2["best_match_permalink"] == "https://x.com/twilight/status/998877665544332211"

    # `open_last_curated_match` MUST open the exact `/status/` permalink (never a `/photo/1` hover bubble!)
    opened = await engine.open_last_curated_match()
    assert opened["success"] is True
    assert opened["opened_via"] == "exact_post_permalink"
    assert opened["opened_url"] == "https://x.com/twilight/status/998877665544332211"
    assert "https://x.com/twilight/status/998877665544332211" in bridge.opened_urls


@pytest.mark.asyncio
async def test_smart_search_direct_url_fallback_when_spa_input_unmounted() -> None:
    bridge = V08MockBridge()
    router = FastReflexRouter(bridge=bridge, control_mode="full")  # type: ignore[arg-type]
    await router.workspace.pin_app("Google Chrome")

    async def _fake_browser_mcp(action: str, target_or_url: str = "", **_: Any) -> dict[str, Any]:
        if action == "open_url":
            bridge.opened_urls.append(target_or_url)
        return {"success": True, "url": target_or_url}

    router.browser_mcp_action = _fake_browser_mcp  # type: ignore[method-assign]
    engine = TaskEngine(config=TandemConfig(api_key=""), bridge=bridge, router=router)  # type: ignore[arg-type]

    res = await engine.smart_search_in_app(query="Flurry", app_name="Google Chrome")
    assert res["success"] is True
    assert res["search_method"] == "direct_site_search_url"
    assert "x.com/search?q=Flurry" in res["direct_search_url"]
    assert any("x.com/search?q=Flurry" in u for u in bridge.opened_urls)


@pytest.mark.asyncio
async def test_versioned_dated_skills_approval_upgrade_and_rollback(tmp_path: Path) -> None:
    bridge = V08MockBridge()
    router = FastReflexRouter(bridge=bridge, control_mode="full")  # type: ignore[arg-type]
    router.skills = SkillsVault(vault_path=tmp_path / "skills.json")

    # 1. Recording via TEACH creates V1 (<YYYY-MM-DD>) in PENDING APPROVAL state
    s1 = await router.manage_custom_skill(
        operation="stop_and_save_taught",
        name="Daily X Scout",
        description="Opens Trending tab",
    )
    assert s1["success"] is True
    assert s1["version"] == 1
    assert s1["approved"] is False
    assert "Daily X Scout V1 (" in s1["display_title"]

    # 2. Approve V1
    ap = await router.manage_custom_skill(operation="approve", name="Daily X Scout")
    assert ap["success"] is True
    assert ap["approved"] is True

    # 3. Upgrade to V2 — preserves V1 in dated chronological history!
    s2 = await router.manage_custom_skill(
        operation="extend",
        name="Daily X Scout",
        description="Also focuses Notes",
        steps_json=json.dumps([{"op": "switch_app", "app_name": "Notes"}]),
    )
    assert s2["success"] is True
    assert s2["version"] == 2
    assert "Daily X Scout V2 (" in s2["display_title"]
    assert s2["history_count"] == 2

    # 4. Rollback to V1
    rb = router.skills.rollback_skill("Daily X Scout", target_version=1)
    assert rb["success"] is True
    assert rb["restored_version"] == 1
    loaded = router.skills.get_skill("Daily X Scout")
    assert loaded is not None and len(loaded["steps"]) == 1


def test_dynamic_capabilities_header_for_all_provider_keys() -> None:
    none_caps = describe_capabilities_for_key("")
    assert none_caps["live_model"] == "NO API KEY"
    assert none_caps["navigator_model"] == "STANDBY"

    gem_caps = describe_capabilities_for_key("AIzaSyDummy123456", live_model="gemini-4-live", voice_name="Aoede")
    assert gem_caps["provider"] == "GEMINI"
    assert gem_caps["live_model"] == "gemini-4-live"
    assert "AOEDE" in gem_caps["voice_display"]

    xai_caps = describe_capabilities_for_key("xai-dummy-key-12345")
    assert xai_caps["provider"] == "XAI GROK"
    assert "XAI GROK" in xai_caps["live_model"]
    assert xai_caps["navigator_model"].startswith("xai:")
    assert xai_caps["voice_display"] == "MACOS SYSTEM TTS"

    oll_caps = describe_capabilities_for_key("ollama:qwen2.5vl:7b")
    assert oll_caps["provider"] == "LOCAL OLLAMA"
    assert oll_caps["navigator_model"] == "ollama:qwen2.5vl:7b"
