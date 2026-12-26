from __future__ import annotations

import json
from pathlib import Path
from typing import Any

import pytest

from tandem_core.config import TandemConfig
from tandem_core.fast_router import FastReflexRouter
from tandem_core.live_orchestrator import build_live_tool_declarations
from tandem_core.model_providers import ModelProviderHarness, detect_provider_from_api_key
from tandem_core.skills_vault import SkillsVault
from tandem_core.task_engine import TaskEngine


class V07MockBridge:
    def __init__(self, paste_ok: bool = True, sent_ok: bool = True, click_text_ok: bool = True) -> None:
        self.paste_ok = paste_ok
        self.sent_ok = sent_ok
        self.click_text_ok = click_text_ok
        self.calls: list[tuple[str, dict[str, Any]]] = []
        self.recorder_active = False
        self.recorded_steps: list[dict[str, Any]] = []

    async def call(self, method: str, params: dict[str, Any] | None = None, timeout: float = 10.0) -> dict[str, Any]:
        p = dict(params or {})
        self.calls.append((method, p))

        if method == "verified_paste":
            return {
                "success": self.paste_ok and (self.sent_ok or not p.get("submit", True)),
                "verified_paste": self.paste_ok,
                "verified_sent": self.sent_ok if self.paste_ok else False,
                "app_name": p.get("app_name", "Antigravity"),
                "composer_coords": [443, 1258],
                "message": "Verified paste & send" if (self.paste_ok and self.sent_ok) else "",
                "error": "" if self.paste_ok else "Post-paste AXValue readback was empty",
            }

        if method == "click_by_text":
            target = str(p.get("target_text", ""))
            if target == "Chief of Staff":
                return {"success": True, "matched_label": "Chief of Staff", "app_name": p.get("app_name", "Grok Bot")}
            if not self.click_text_ok:
                return {"success": False, "error": f"'{target}' is inside an image, not DOM text"}
            return {"success": True, "matched_label": target, "app_name": p.get("app_name", "Google Chrome")}

        if method == "click_point":
            return {"success": True, "screen_x": int(p.get("x", 500)), "screen_y": int(p.get("y", 500))}

        if method == "workflow_recorder":
            op = str(p.get("operation", "status"))
            if op == "start":
                self.recorder_active = True
                if p.get("clear", True):
                    self.recorded_steps = [
                        {"op": "click_text", "app_name": "Google Chrome", "target_text": "Trending", "label": "Click Trending"}
                    ]
                return {"success": True, "recording": True}
            if op == "append":
                if self.recorder_active and isinstance(p.get("step"), dict):
                    self.recorded_steps.append(p["step"])
                return {"success": True, "recording": self.recorder_active, "step_count": len(self.recorded_steps)}
            if op == "stop":
                self.recorder_active = False
                out = list(self.recorded_steps)
                return {"success": True, "recording": False, "step_count": len(out), "steps": out}
            return {"success": True, "recording": self.recorder_active, "step_count": len(self.recorded_steps), "steps": list(self.recorded_steps)}

        if method == "harvest_content":
            return {
                "success": True,
                "app_name": "Google Chrome",
                "window_center_norm_x": 750,
                "window_center_norm_y": 520,
                "blocks": [
                    {"text": "@SimpsonsMemes | 4h | [Image Meme] | 28.4K likes 4.1K reposts", "norm_x": 740, "norm_y": 480},
                    {"text": "@TechNews | 1h | Regular post about cloud servers | 12 likes", "norm_x": 740, "norm_y": 720},
                ],
            }

        if method == "get_status":
            return {"frontmost_app": "Google Chrome", "screen_width": 2560, "screen_height": 1440}

        if method == "list_windows":
            return {"apps": [{"app_name": "Google Chrome", "state": "VISIBLE", "windows": [{"x": 1280, "y": 30, "width": 1280, "height": 1336, "minimized": False}]}]}

        return {"success": True}


@pytest.mark.asyncio
async def test_universal_verified_handoff_grokbot_chief_of_staff_and_honesty_failure() -> None:
    # 1. Verified success: spoken 'grokbot' + 'cos' -> 'Grok Bot' -> clicks 'Chief of Staff' -> verified_paste & verified_sent!
    bridge_ok = V07MockBridge(paste_ok=True, sent_ok=True)
    router_ok = FastReflexRouter(bridge=bridge_ok, control_mode="full")  # type: ignore[arg-type]

    res = await router_ok.handoff_to_app_or_agent(
        app_name="grokbot",
        message="Draft Q1 comedy upload schedule for our YouTube shorts.",
        target_chat_or_agent="cos",
        auto_submit=True,
    )
    assert res["success"] is True
    assert res["delivered_to"] == "Grok Bot"
    assert res["selected_chat_match"] == "Chief of Staff"
    assert res["verified_paste"] is True
    assert res["verified_sent"] is True
    assert Path(res["handoff_record"]).exists()

    # 2. Honest failure: when AX readback cannot confirm paste, NEVER claim message was sent!
    bridge_fail = V07MockBridge(paste_ok=False, sent_ok=False)
    router_fail = FastReflexRouter(bridge=bridge_fail, control_mode="full")  # type: ignore[arg-type]

    fail_res = await router_fail.handoff_to_antigravity_app(
        prompt="Fix planner latency and desync.",
        auto_submit=True,
    )
    assert fail_res["success"] is False
    assert fail_res["verified_paste"] is False
    assert fail_res["verified_sent"] is False
    assert "empty" in fail_res["error"].lower()


@pytest.mark.asyncio
async def test_teach_mode_workflow_recording_extending_and_semantic_replay(tmp_path: Path) -> None:
    bridge = V07MockBridge()
    router = FastReflexRouter(bridge=bridge, control_mode="full")  # type: ignore[arg-type]
    router.skills = SkillsVault(vault_path=tmp_path / "skills.json")

    # Start teaching mode
    arm = await router.manage_custom_skill(operation="start_teaching")
    assert arm["success"] is True
    assert arm["recording"] is True

    # Perform programmatic actions while teaching (appended automatically behind the scenes alongside human clicks!)
    await router.open_or_focus_app("Google Chrome")
    await router.click_element_by_text("Explore", app_name="Google Chrome")

    # Stop & save taught workflow
    saved = await router.manage_custom_skill(
        operation="stop_and_save_taught",
        name="Morning X Pulse",
        description="Opens Chrome, clicks Trending and Explore",
    )
    assert saved["success"] is True
    assert saved["version"] == 1
    assert saved["total_saved_steps"] == 3

    # Build on top of the taught skill later via `extend`!
    ext = await router.manage_custom_skill(
        operation="extend",
        name="Morning X Pulse",
        description="Also focuses Notes for ideas",
        steps_json=json.dumps([{"op": "switch_app", "app_name": "Notes"}]),
    )
    assert ext["success"] is True
    assert ext["extended"] is True
    assert ext["version"] == 2
    assert ext["total_steps"] == 4

    # Replay the composed v2 skill!
    ran = await router.manage_custom_skill(operation="run", name="Morning X Pulse")
    assert ran["success"] is True
    assert ran["version"] == 2
    assert ran["steps_result"]["steps_completed"] == 4


def test_multi_provider_byok_harness_detection_and_payloads() -> None:
    assert detect_provider_from_api_key("AIzaSyDummyGeminiKey12345") == "gemini"
    assert detect_provider_from_api_key("sk-ant-api03-dummy") == "anthropic"
    assert detect_provider_from_api_key("xai-dummy-grok-key") == "xai"
    assert detect_provider_from_api_key("sk-or-v1-dummy") == "openrouter"
    assert detect_provider_from_api_key("sk-proj-dummyopenai") == "openai"
    assert detect_provider_from_api_key("ollama:qwen2.5vl:7b") == "ollama"

    img = b"\xff\xd8\xff\xe0fakejpeg"
    oa = ModelProviderHarness.build_openai_compatible_payload("gpt-4.1-mini", "Pick best", "SYS", img)
    assert oa["response_format"] == {"type": "json_object"}
    assert oa["messages"][1]["content"][0]["type"] == "image_url"

    ant = ModelProviderHarness.build_anthropic_payload("claude-sonnet-4-5", "Pick best", "SYS", img)
    assert ant["system"] == "SYS"
    assert ant["messages"][0]["content"][0]["source"]["media_type"] == "image/jpeg"

    oll = ModelProviderHarness.build_ollama_payload("qwen2.5vl:7b", "Pick best", "SYS", img)
    assert oll["format"] == "json"
    assert len(oll["messages"][1]["images"]) == 1


@pytest.mark.asyncio
async def test_open_last_curated_match_clicks_meme_card_coordinates_without_planner() -> None:
    # Simulate an image-meme post whose caption text isn't clickable by DOM text, requiring cached card coordinates!
    bridge = V07MockBridge(click_text_ok=False)
    router = FastReflexRouter(bridge=bridge, control_mode="full")  # type: ignore[arg-type]
    cfg = TandemConfig(api_key="")  # No cloud call — exercises instant M4 local ranker + coordinate cache
    engine = TaskEngine(config=cfg, bridge=bridge, router=router)  # type: ignore[arg-type]

    scan_res = await engine.scan_and_curate_content(goal="Find a funny viral meme", max_scrolls=2)
    assert scan_res["success"] is True
    assert scan_res["ranked_via"] == "m4_local_ranker"
    assert engine.last_curated_match is not None
    assert engine.last_curated_match["norm_x"] == 740.0

    open_res = await engine.open_last_curated_match()
    assert open_res["success"] is True
    assert open_res["opened_via"] == "cached_card_coordinates"
    assert open_res["coords"] == [740, 480]


def test_v07_live_tool_declarations_include_universal_handoff_and_scanned_opener() -> None:
    tools = build_live_tool_declarations()
    names = {fd.name for t in tools for fd in (t.function_declarations or [])}
    assert "handoff_to_app_or_agent" in names
    assert "handoff_to_antigravity_app" in names
    assert "open_last_scanned_item" in names
    assert "manage_custom_skill" in names
