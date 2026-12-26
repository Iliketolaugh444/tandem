from __future__ import annotations

import asyncio
import subprocess
import time
from typing import Any

import pytest

import tandem_core.builtin_browser_mcp as bmcp
import tandem_core.workspace_context as wctx
from tandem_core.config import TandemConfig
from tandem_core.fast_router import FastReflexRouter
from tandem_core.live_orchestrator import LiveOrchestrator


class BridgeClient:
    """Mock named `BridgeClient` so live-bridge paths execute cleanly in tests."""

    def __init__(self, handler) -> None:
        self._handler = handler
        self.calls: list[tuple[str, dict[str, Any]]] = []

    async def call(self, method: str, params: dict[str, Any] | None = None, timeout: float = 15.0) -> dict[str, Any]:
        payload = dict(params or {})
        self.calls.append((method, payload))
        res = self._handler(method, payload)
        if asyncio.iscoroutine(res):
            return await res
        return res


@pytest.fixture(autouse=True)
def _isolate_browser_state(tmp_path, monkeypatch):
    fake_state = tmp_path / "browser_mcp_state.json"
    monkeypatch.setattr(bmcp, "BROWSER_STATE_FILE", fake_state)
    monkeypatch.setattr(wctx, "save_preferred_browser", lambda b: fake_state.write_text(f'{{"browser": "{b}"}}'))


@pytest.mark.asyncio
async def test_dangling_pause_firewall_blocks_hallucinated_text_but_allows_real_dictation():
    """Regression test for 15:56:23: when user pauses right after 'Okay, type in there in',
    NEVER paste invented text; when user actually dictates content, paste normally."""
    def handle(method: str, params: dict[str, Any]) -> dict[str, Any]:
        if method == "click_by_text":
            return {"success": True, "matched_label": params.get("target_text", ""), "app_name": "Grok Bot"}
        if method == "verified_paste":
            return {"success": True, "verified_paste": True, "verified_sent": False, "composer_coords": [662, 980]}
        if method == "focus_input":
            return {"success": True, "found_input": True, "matched_label": "Prompt"}
        return {"success": True}

    bridge = BridgeClient(handle)
    router = FastReflexRouter(bridge=bridge, control_mode="split", feedback_mode="quiet")

    # 1. Dangling setup pause -> blocks BOTH handoff_to_app_or_agent AND draft_or_edit_text_in_field!
    router.last_user_transcript = "Okay, type in there in"
    res1 = await router.handoff_to_app_or_agent(
        app_name="Grok Bot",
        message="Here are the notes from the Artist regarding the backup failure.",
        target_chat_or_agent="Social Writer",
    )
    assert res1["awaiting_user_dictation"] is True
    assert res1["verified_paste"] is False
    assert [p for m, p in bridge.calls if m == "verified_paste"] == []
    subtitles = [p for m, p in bridge.calls if m == "show_subtitle"]
    assert len(subtitles) == 1

    res2 = await router.draft_or_edit_text_in_field(
        operation="set",
        text="Invented sentence",
        field_hint="Message Social Writer",
        app_name="Grok Bot",
    )
    assert res2["awaiting_user_dictation"] is True
    assert [p for m, p in bridge.calls if m == "press_hotkey"] == []


@pytest.mark.asyncio
async def test_navigation_only_thread_switch_never_pastes_synthetic_message():
    """Regression test for 15:52:04: 'In Grok Bot. Go to Social Writers.' must click the sidebar thread
    without pasting 'Switching to Social Writer.' into the chat input box."""
    def handle(method: str, params: dict[str, Any]) -> dict[str, Any]:
        if method == "click_by_text":
            return {"success": True, "matched_label": "Social Writer", "app_name": "Grok Bot"}
        return {"success": True}

    bridge = BridgeClient(handle)
    router = FastReflexRouter(bridge=bridge, control_mode="full")
    router.last_user_transcript = "In Grok Bot. Go to Social Writers."

    res = await router.handoff_to_app_or_agent(
        app_name="Grok Bot",
        message="Switching to Social Writer.",
        target_chat_or_agent="Social Writer",
    )
    assert res["success"] is True
    assert res["switched_thread_only"] is True
    assert res["selected_chat_match"] == "Social Writer"
    assert [p for m, p in bridge.calls if m == "verified_paste"] == []


@pytest.mark.asyncio
async def test_edit_word_removal_cleans_orphaned_mid_sentence_period():
    """Regression test for 15:57:01: removing ' cut' from 'Let's work on the 15-second cut. clips'
    produces clean 'Let's work on the 15-second clips' without a stray period."""
    box = {"text": "Let's work on the 15-second cut. clips"}

    def handle(method: str, params: dict[str, Any]) -> dict[str, Any]:
        if method == "press_hotkey":
            if params.get("chord") == "cmd+c":
                subprocess.run(["/usr/bin/pbcopy"], input=box["text"].encode("utf-8"), check=True)
            elif params.get("chord") == "cmd+v":
                out = subprocess.run(["/usr/bin/pbpaste"], capture_output=True, check=True).stdout
                box["text"] = out.decode("utf-8", errors="replace")
        return {"success": True}

    bridge = BridgeClient(handle)
    router = FastReflexRouter(bridge=bridge, control_mode="full")
    router.last_user_transcript = "Remove the word cut."

    res = await router.draft_or_edit_text_in_field(
        operation="edit",
        find_text=" cut",
        replace_with="",
        app_name="Grok Bot",
    )
    assert res["success"] is True
    assert box["text"] == "Let's work on the 15-second clips"


@pytest.mark.asyncio
async def test_mouse_grab_latch_halts_queued_scrolls_and_raw_pixel_scroll_coords_pass_through():
    """Regression test for 15:53:42-15:54:08: physical mouse yield halts queued scrolls immediately,
    and raw screen pixel coords (x=1565, y=309) pass normalized=False instead of clamping to 999."""
    bridge = BridgeClient(lambda m, p: {"success": True})
    router = FastReflexRouter(bridge=bridge, control_mode="full")

    # 1. Active human mouse yield cooldown halts scroll immediately
    router.human_mouse_yield_until = time.monotonic() + 1.5
    halted = await router.scroll_screen(direction="down", amount=500, x=500, y=500)
    assert halted["success"] is False
    assert halted["halted_by_user_mouse"] is True
    assert [p for m, p in bridge.calls if m == "scroll"] == []

    # 2. Expired cooldown + raw pixel coordinates (1565, 309) -> normalized=False, exact x=1565 preserved!
    router.human_mouse_yield_until = 0.0
    ok_res = await router.scroll_screen(direction="down", amount=320, x=1565, y=309)
    assert ok_res["success"] is True
    scroll_payload = [p for m, p in bridge.calls if m == "scroll"][-1]
    assert scroll_payload["x"] == 1565.0
    assert scroll_payload["y"] == 309.0
    assert scroll_payload["normalized"] is False


@pytest.mark.asyncio
async def test_case_insensitive_tool_dispatch_and_anti_bluff_failure_banner():
    """Regression test for 15:50:17: 'snap_or_tile_Windows' (capital W) executes cleanly,
    and failed tools inject CRITICAL_GROUND_TRUTH so the voice model never bluffs 'Done'."""
    def handle(method: str, params: dict[str, Any]) -> dict[str, Any]:
        if method == "get_status":
            return {"screen_width": 1920, "screen_height": 1080, "visible_x": 0, "visible_y": 30, "visible_width": 1920, "visible_height": 990}
        if method == "manage_window":
            return {"success": True, "message": "Snapped Grok Bot left"}
        if method == "click_by_text":
            return {"success": False, "error": "Button not visible"}
        return {"success": True}

    bridge = BridgeClient(handle)
    router = FastReflexRouter(bridge=bridge, control_mode="full")
    cfg = TandemConfig(api_key="AIzaSyDummyKeyForUnitTests123")
    orch = LiveOrchestrator(config=cfg, bridge=bridge, router=router)

    # Mixed-case `snap_or_tile_Windows` dispatches cleanly!
    tile_res = await orch._dispatch_tool("snap_or_tile_Windows", {"app_name": "Grok Bot", "layout": "left_half"}, None)
    assert tile_res["success"] is True

    # Failed reflex call injects CRITICAL_GROUND_TRUTH in FunctionResponse
    sent_responses: list[Any] = []

    class DummySession:
        async def send_tool_response(self, function_responses):
            sent_responses.extend(function_responses)

        async def send_realtime_input(self, **kwargs):
            pass

    class DummyFC:
        id = "fc-1"
        name = "click_Element_By_Text"
        args = {"target_text": "NonExistentButton", "app_name": "Finder"}

    await orch._handle_fast_reflex_call(DummySession(), DummyFC())
    assert len(sent_responses) == 1
    resp_payload = sent_responses[0].response["result"]
    assert resp_payload["success"] is False
    assert "ACTION FAILED" in resp_payload["CRITICAL_GROUND_TRUTH"]
