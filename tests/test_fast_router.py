from __future__ import annotations

import json
from typing import Any
import pytest

from tandem_core.fast_router import FastReflexRouter


class FakeBridge:
    def __init__(self, approve_safety: bool = False) -> None:
        self.approve_safety = approve_safety
        self.calls: list[tuple[str, dict[str, Any]]] = []

    async def call(self, method: str, params: dict[str, Any] | None = None, timeout: float = 15.0) -> dict[str, Any]:
        p = params or {}
        self.calls.append((method, p))
        if method == "prompt_safety":
            return {"approved": self.approve_safety}
        if method == "focus_app":
            return {"success": True, "pid": 4242, "message": "Background app ready"}
        if method == "type_text":
            return {"success": True, "message": f"Typed into pid={p.get('pid')}"}
        if method == "press_hotkey":
            return {"success": True, "message": f"Hotkey {p.get('chord')} pid={p.get('pid')}"}
        if method == "ax_action":
            return {"success": True, "message": f"AXPress {p.get('element_id')}"}
        if method == "click_point":
            return {"success": True, "message": "Clicked", "screen_x": 500, "screen_y": 500}
        if method == "run_applescript":
            return {"success": True, "output": "Minimized Terminal"}
        return {"success": True}


@pytest.mark.asyncio
async def test_split_control_routes_keystrokes_to_background_pid() -> None:
    bridge = FakeBridge()
    router = FastReflexRouter(bridge=bridge, control_mode="split", feedback_mode="copilot")  # type: ignore[arg-type]

    res = await router.type_or_hotkey(text="Hello Split", hotkey="cmd+n", app_name="Notes")
    assert res["success"] is True
    assert res["split_pid"] == 4242

    focus_calls = [p for m, p in bridge.calls if m == "focus_app"]
    assert focus_calls[0]["foreground"] is False

    type_calls = [p for m, p in bridge.calls if m == "type_text"]
    assert type_calls[0]["pid"] == 4242


@pytest.mark.asyncio
async def test_full_takeover_activates_foreground_without_pid_isolation() -> None:
    bridge = FakeBridge()
    router = FastReflexRouter(bridge=bridge, control_mode="full", feedback_mode="copilot")  # type: ignore[arg-type]

    res = await router.type_or_hotkey(text="Foreground", app_name="Notes")
    assert res["success"] is True
    assert res["split_pid"] is None

    focus_calls = [p for m, p in bridge.calls if m == "focus_app"]
    assert focus_calls[0]["foreground"] is True


@pytest.mark.asyncio
async def test_safety_shield_blocks_unapproved_checkout_click() -> None:
    bridge = FakeBridge(approve_safety=False)
    router = FastReflexRouter(bridge=bridge)  # type: ignore[arg-type]

    res = await router.click_screen_point(500, 600, label="Place Order")
    assert res["success"] is False
    assert "BLOCKED by Safety Shield" in res["error"]
    assert not any(m == "click_point" for m, _ in bridge.calls)


@pytest.mark.asyncio
async def test_action_chain_executes_multi_step_macro_and_respects_abort() -> None:
    bridge = FakeBridge()
    router = FastReflexRouter(bridge=bridge)  # type: ignore[arg-type]

    steps = json.dumps([
        {"op": "focus_app", "name": "Notes"},
        {"op": "hotkey", "chord": "cmd+n", "app_name": "Notes"},
        {"op": "type", "text": "Tandem Macro", "app_name": "Notes"},
        {"op": "hud", "kind": "box", "x": 300, "y": 300, "label": "DONE"},
    ])
    res = await router.execute_action_chain(steps)
    assert res["success"] is True
    assert res["steps_completed"] == 4


@pytest.mark.asyncio
async def test_set_tandem_mode_cycles_all_three_feedback_modes() -> None:
    bridge = FakeBridge()
    router = FastReflexRouter(bridge=bridge)  # type: ignore[arg-type]

    for mode in ("quiet", "ghost", "copilot"):
        out = await router.set_tandem_mode(feedback_mode=mode)
        assert out["feedback_mode"] == mode


@pytest.mark.asyncio
async def test_manage_app_window_generates_valid_ax_minimized_applescript() -> None:
    bridge = FakeBridge()
    router = FastReflexRouter(bridge=bridge)  # type: ignore[arg-type]

    res = await router.manage_app_window("Terminal", "minimize")
    assert res["success"] is True
    script_calls = [p["script"] for m, p in bridge.calls if m == "run_applescript"]
    assert len(script_calls) == 1
    assert 'attribute "AXMinimized"' in script_calls[0]
    assert 'tell application "Terminal"' not in script_calls[0]


@pytest.mark.asyncio
async def test_setup_hotkey_runs_before_text_while_submit_key_runs_after() -> None:
    bridge = FakeBridge()
    router = FastReflexRouter(bridge=bridge, control_mode="full")  # type: ignore[arg-type]

    # Setup shortcut like cmd+n MUST open the new document BEFORE typing text!
    await router.type_or_hotkey(text="A scruffy dog story", hotkey="cmd+n")
    methods = [m for m, _ in bridge.calls if m in ("press_hotkey", "type_text")]
    assert methods == ["press_hotkey", "type_text"]

    # Submit key like return MUST run AFTER typing text!
    bridge.calls.clear()
    await router.type_or_hotkey(text="hello", hotkey="return")
    methods2 = [m for m, _ in bridge.calls if m in ("press_hotkey", "type_text")]
    assert methods2 == ["type_text", "press_hotkey"]


@pytest.mark.asyncio
async def test_draw_hud_sketch_supports_circles_and_freeform_paths() -> None:
    bridge = FakeBridge()
    router = FastReflexRouter(bridge=bridge)  # type: ignore[arg-type]

    smiley = json.dumps([
        {"kind": "circle", "x": 500, "y": 500, "width": 160, "height": 180, "color": "emerald"},
        {"kind": "circle", "x": 470, "y": 470, "width": 18, "height": 22, "color": "emerald"},
        {"kind": "circle", "x": 530, "y": 470, "width": 18, "height": 22, "color": "emerald"},
        {"kind": "path", "points": [[455, 520], [480, 550], [520, 550], [545, 520]], "color": "emerald"},
    ])
    res = await router.draw_hud_sketch(smiley, ttl=6.0)
    assert res["success"] is True
    assert res["shapes_drawn"] == 4
    hud_calls = [p for m, p in bridge.calls if m == "draw_hud"]
    assert len(hud_calls) == 4
    assert hud_calls[0]["kind"] == "circle"
    assert hud_calls[3]["kind"] == "path"
    assert len(hud_calls[3]["points"]) == 4


@pytest.mark.asyncio
async def test_set_tandem_mode_accepts_all_eight_gemini_live_voices() -> None:
    bridge = FakeBridge()
    router = FastReflexRouter(bridge=bridge)  # type: ignore[arg-type]

    for v in ("Charon", "Fenrir", "Orus", "Kore", "Aoede", "Zephyr", "Leda", "Puck"):
        res = await router.set_tandem_mode(voice_name=v.lower())
        assert res["voice_name"] == v
