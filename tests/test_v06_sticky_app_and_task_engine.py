from __future__ import annotations

import json
from pathlib import Path
from typing import Any
import pytest

from google.genai import types

import tandem_core.builtin_browser_mcp as bmcp_mod
from tandem_core.config import TandemConfig
from tandem_core.fast_router import FastReflexRouter
from tandem_core.live_orchestrator import build_live_tool_declarations
from tandem_core.task_engine import TaskEngine, estimate_engagement_score


class V06FakeBridge:
    def __init__(self) -> None:
        self.calls: list[tuple[str, dict[str, Any]]] = []
        self.focus_input_attempts = 0
        self.harvest_calls = 0

    async def call(self, method: str, params: dict[str, Any] | None = None, timeout: float = 10.0) -> dict[str, Any]:
        p = dict(params or {})
        self.calls.append((method, p))

        if method == "focus_app":
            return {"success": True, "pid": 777, "state": "VISIBLE"}

        if method == "focus_input":
            self.focus_input_attempts += 1
            # Simulate X.com: 1st attempt on /home has NO search input box (only 'Search and explore' link);
            # 2nd attempt after clicking 'Search' link finds the mounted AXSearchField!
            if self.focus_input_attempts == 1:
                return {"success": False, "found_input": False}
            return {
                "success": True,
                "found_input": True,
                "matched_label": "Search query",
                "role": "SearchField",
            }

        if method == "click_by_text":
            return {
                "success": True,
                "matched_label": p.get("target_text", ""),
                "app_name": p.get("app_name", ""),
            }

        if method == "harvest_content":
            self.harvest_calls += 1
            vp = self.harvest_calls
            if vp == 1:
                blocks = [
                    {"text": "Morning coffee update | 12 likes | 2 replies", "norm_x": 740, "norm_y": 320},
                ]
            elif vp == 2:
                blocks = [
                    {
                        "text": "Why comedy and storytelling rule 2027 internet culture | 28.4K likes | 4.1K reposts",
                        "norm_x": 745,
                        "norm_y": 410,
                    },
                ]
            else:
                blocks = [
                    {"text": "Sam Tripoli @samtripoli | Comedian & Podcaster | Tin Foil Hat", "norm_x": 740, "norm_y": 290},
                ]
            return {
                "success": True,
                "app_name": p.get("app_name") or "Google Chrome",
                "active_url": "https://x.com/explore",
                "window_center_norm_x": 750,
                "window_center_norm_y": 500,
                "block_count": len(blocks),
                "blocks": blocks,
            }

        if method == "resolve_safety":
            return {"success": True, "approved": p.get("approved", False), "resolved_id": "shld-1"}

        return {"success": True}


@pytest.mark.asyncio
async def test_sticky_working_app_blocks_accidental_rival_browser_and_routes_clicks(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr(bmcp_mod, "BROWSER_STATE_FILE", tmp_path / "browser_state.json")
    bridge = V06FakeBridge()
    router = FastReflexRouter(bridge=bridge)  # type: ignore[arg-type]

    # 1. User opens Google Chrome -> pins workspace to Google Chrome!
    r1 = await router.open_or_focus_app("Google Chrome")
    assert r1["pinned_app"] == "Google Chrome"
    assert router.workspace.pinned_browser == "Google Chrome"

    # 2. STT mishear tries to implicitly launch 'Comet' -> BLOCKED, stays in Google Chrome!
    r2 = await router.open_or_focus_app("Comet")
    assert r2.get("pinned_app_enforced") == "Google Chrome"
    focused_names = [p["name"] for m, p in bridge.calls if m == "focus_app"]
    assert "Comet" not in focused_names

    # 3. Clicking 'Home' with no app_name automatically targets pinned 'Google Chrome' (never Antigravity!)
    c_res = await router.click_element_by_text("Home")
    assert c_res["app_name"] == "Google Chrome"

    # 4. Explicit `switch_working_app('Safari')` cleanly switches the lock!
    sw_res = await router.switch_working_app("Safari")
    assert sw_res["pinned_app"] == "Safari"

    # 5. Unlock clears pin
    un_res = await router.switch_working_app("unlock")
    assert un_res["pinned_app"] == ""


@pytest.mark.asyncio
async def test_two_stage_verified_search_handles_link_then_mounted_input(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr(bmcp_mod, "BROWSER_STATE_FILE", tmp_path / "browser_state.json")
    bridge = V06FakeBridge()
    router = FastReflexRouter(bridge=bridge)  # type: ignore[arg-type]
    await router.open_or_focus_app("Google Chrome")

    cfg = TandemConfig(api_key="")
    engine = TaskEngine(config=cfg, bridge=bridge, router=router)  # type: ignore[arg-type]

    res = await engine.smart_search_in_app("Sam Tripoli", open_top_result=True)
    assert res["success"] is True
    assert bridge.focus_input_attempts == 2
    assert res["focused_input"] == "Search query"
    assert res["opened_top_match"] == "Sam Tripoli"
    # Verify Top-Bar returned cleanly to IDLE (0 tasks) after completion!
    assert engine.ground_truth_status()["is_working"] is False


@pytest.mark.asyncio
async def test_multi_scroll_content_scanner_harvests_and_ranks_viral_post(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr(bmcp_mod, "BROWSER_STATE_FILE", tmp_path / "browser_state.json")
    bridge = V06FakeBridge()
    router = FastReflexRouter(bridge=bridge)  # type: ignore[arg-type]
    await router.open_or_focus_app("Google Chrome")

    # Use empty api_key to also prove zero-downtime M4 local fallback when cloud planner returns 503!
    cfg = TandemConfig(api_key="")
    engine = TaskEngine(config=cfg, bridge=bridge, router=router)  # type: ignore[arg-type]

    scan_res = await engine.scan_and_curate_content(
        goal="Find a viral comedy storytelling post",
        max_scrolls=3,
        click_best_match=False,
    )
    assert scan_res["success"] is True
    assert scan_res["items_analyzed"] == 3
    assert "28.4K likes" in scan_res["best_match"]
    # Verify scrolls targeted Chrome's right-half window center (750, 500), not blind (500, 500)!
    scroll_calls = [p for m, p in bridge.calls if m == "scroll"]
    assert all(p["x"] == 750.0 for p in scroll_calls)
    assert engine.ground_truth_status()["active_task_count"] == 0


@pytest.mark.asyncio
async def test_compound_task_queue_and_hands_free_safety_approval(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr(bmcp_mod, "BROWSER_STATE_FILE", tmp_path / "browser_state.json")
    bridge = V06FakeBridge()
    router = FastReflexRouter(bridge=bridge)  # type: ignore[arg-type]
    cfg = TandemConfig(api_key="")
    engine = TaskEngine(config=cfg, bridge=bridge, router=router)  # type: ignore[arg-type]

    q_res = await engine.run_task_queue(
        title="Setup & Click",
        steps_json=json.dumps([
            {"op": "switch_app", "app_name": "Google Chrome"},
            {"op": "click_text", "target_text": "Home"},
            {"op": "scroll", "direction": "down", "amount": 400},
        ]),
    )
    assert q_res["success"] is True
    assert q_res["steps_completed"] == 3

    shld = await router.authorize_safety_shield(approved=True)
    assert shld["success"] is True and shld["approved"] is True


def test_engagement_score_prioritizes_viral_metrics_and_keywords() -> None:
    low_post = estimate_engagement_score("Just eating lunch today 3 likes", ["comedy", "storytelling"])
    viral_post = estimate_engagement_score("Storytelling in comedy is wild 42.5K likes 6.1K reposts", ["comedy", "storytelling"])
    assert viral_post > low_post + 300


def test_v06_live_declarations_include_search_scanner_queue_and_anti_bluff() -> None:
    tools = build_live_tool_declarations()
    decls = {d.name: d for d in (tools[0].function_declarations or [])}
    for name in (
        "switch_working_app",
        "smart_search_in_app",
        "scan_and_curate_content",
        "run_task_queue",
        "check_active_tasks",
        "authorize_safety_shield",
    ):
        assert name in decls
    assert decls["scan_and_curate_content"].behavior == types.Behavior.NON_BLOCKING
    assert decls["run_task_queue"].behavior == types.Behavior.NON_BLOCKING
