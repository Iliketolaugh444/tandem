from __future__ import annotations

import asyncio
import subprocess
from typing import Any
from unittest.mock import patch

import pytest

import tandem_core.builtin_browser_mcp as bmcp
import tandem_core.workspace_context as wctx
from tandem_core.builtin_browser_mcp import BuiltinBrowserController
from tandem_core.fast_router import FastReflexRouter


class BridgeClient:
    """Mock named `BridgeClient` so live-bridge branches (`type(bridge).__name__ == 'BridgeClient'`) execute in tests."""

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
def _isolate_browser_state_file(tmp_path, monkeypatch):
    fake_state = tmp_path / "browser_mcp_state.json"
    monkeypatch.setattr(bmcp, "BROWSER_STATE_FILE", fake_state)
    monkeypatch.setattr(wctx, "save_preferred_browser", lambda b: fake_state.write_text(f'{{"browser": "{b}"}}'))


@pytest.mark.asyncio
async def test_split_view_open_url_never_leaks_cmd_v_when_other_app_stays_frontmost():
    """Regression test for 15:07-15:08 split-view leak: if `Grok Bot` refuses to yield frontmost focus
    when targeting `Comet`, `open_url` MUST NOT fire `cmd+l`/`cmd+v`/`return` into `Grok Bot`!"""
    frontmost_state = {"app": "Grok Bot", "is_frontmost": False}

    def handle(method: str, params: dict[str, Any]) -> dict[str, Any]:
        if method == "manage_window":
            return {
                "success": True,
                "app_name": params.get("app_name", "Comet"),
                "state": "VISIBLE",
                "visible_window_count": 1,
                "is_frontmost": frontmost_state["is_frontmost"],
            }
        if method == "get_status":
            return {"frontmost_app": frontmost_state["app"], "screen_width": 1920, "screen_height": 1080}
        return {"success": True}

    bridge = BridgeClient(handle)
    ctrl = BuiltinBrowserController(bridge=bridge)

    spawned_cmds: list[tuple[Any, ...]] = []

    class DummyProc:
        returncode = 0

        async def communicate(self, input: bytes | None = None):
            return (b"clipboard_backup", b"")

    async def fake_exec(*args, **kwargs):
        spawned_cmds.append(args)
        return DummyProc()

    # Case A: Grok Bot is still frontmost -> zero hotkeys leaked, safe LaunchServices `open -a Comet` used!
    with patch("asyncio.create_subprocess_exec", side_effect=fake_exec):
        res_leak_blocked = await ctrl.open_url("https://youtube.com", browser="Comet")

    assert res_leak_blocked["success"] is True
    assert res_leak_blocked["navigated_in_current_tab"] is False
    hotkey_calls = [p["chord"] for m, p in bridge.calls if m == "press_hotkey"]
    assert hotkey_calls == [], f"Expected zero hotkeys when Grok Bot held focus, got {hotkey_calls}"
    assert ("/usr/bin/open", "-a", "Comet", "https://youtube.com") in spawned_cmds

    # Case B: Comet IS confirmed frontmost -> fast in-place tab navigation runs cleanly!
    bridge.calls.clear()
    spawned_cmds.clear()
    frontmost_state["app"] = "Comet"
    frontmost_state["is_frontmost"] = True

    with patch("asyncio.create_subprocess_exec", side_effect=fake_exec):
        res_in_tab = await ctrl.open_url("https://youtube.com", browser="Comet")

    assert res_in_tab["success"] is True
    assert res_in_tab["navigated_in_current_tab"] is True
    hotkey_calls_ok = [p["chord"] for m, p in bridge.calls if m == "press_hotkey"]
    assert hotkey_calls_ok == ["cmd+l", "cmd+v", "return"]


@pytest.mark.asyncio
async def test_explicit_browser_override_and_split_view_cross_pane_click_auto_pins():
    """Explicit app/browser names must override stale pins, and an un-scoped click in 50/50 split view
    falls back across visible panes (`allow_cross_app=True`) and auto-pins the matched split-view app."""
    def handle(method: str, params: dict[str, Any]) -> dict[str, Any]:
        if method == "click_by_text":
            if params.get("allow_cross_app"):
                return {
                    "success": True,
                    "matched_label": "Social Writer",
                    "matched_role": "Button",
                    "app_name": "Grok Bot",
                    "cross_pane_switched": True,
                    "norm_x": 596,
                    "norm_y": 743,
                }
            return {"success": False, "error": "Not found in Google Chrome"}
        if method == "get_status":
            return {"screen_x": 0, "screen_y": 0, "screen_width": 1920, "screen_height": 1080}
        if method == "list_windows":
            if params.get("app_name") == "Grok Bot":
                return {"windows": [{"title": "Grok Bot", "x": 960, "y": 30, "width": 960, "height": 1000, "minimized": False}]}
            return {"windows": [{"title": "Chrome", "x": 0, "y": 30, "width": 960, "height": 1000, "minimized": False}]}
        return {"success": True}

    bridge = BridgeClient(handle)
    router = FastReflexRouter(bridge=bridge, control_mode="full")

    await router.workspace.pin_app("Google Chrome")
    assert router.workspace.effective_browser("Comet") == "Comet"
    assert router.workspace.effective_app("Grok Bot") == "Grok Bot"

    click_res = await router.click_element_by_text("Social Writer")
    assert click_res["success"] is True
    assert click_res["app_name"] == "Grok Bot"
    assert router.workspace.pinned_app == "Grok Bot"


@pytest.mark.asyncio
async def test_popup_menu_double_toggle_guard_and_zero_scroll_dropdown_retry():
    """Clicking 'Account menu' twice in <2.4s must NOT toggle the menu closed, and clicking
    'Switch account' while the popup animates open retries without scrolling the page."""
    attempts = {"switch_account": 0}

    def handle(method: str, params: dict[str, Any]) -> dict[str, Any]:
        if method == "click_by_text":
            tgt = params.get("target_text", "")
            if tgt == "Account menu":
                return {"success": True, "matched_label": "Account menu", "app_name": "Comet"}
            if tgt == "Switch account":
                attempts["switch_account"] += 1
                if attempts["switch_account"] == 1:
                    return {"success": False, "error": "Menu still animating"}
                return {"success": True, "matched_label": "Switch account", "app_name": "Comet"}
        return {"success": True}

    bridge = BridgeClient(handle)
    router = FastReflexRouter(bridge=bridge, control_mode="full")
    await router.workspace.pin_app("Comet")

    c1 = await router.click_element_by_text("Account menu", app_name="Comet")
    assert c1["success"] is True
    assert not c1.get("already_toggled_open")

    c2 = await router.click_element_by_text("Account menu", app_name="Comet")
    assert c2["success"] is True
    assert c2.get("already_toggled_open") is True
    account_clicks = [p for m, p in bridge.calls if m == "click_by_text" and p.get("target_text") == "Account menu"]
    assert len(account_clicks) == 1

    # Now click 'Switch account': Try #1 misses, 150ms zero-scroll retry succeeds, 0 scrolls fired!
    c3 = await router.click_element_by_text("Switch account", app_name="Comet")
    assert c3["success"] is True
    assert attempts["switch_account"] == 2
    scroll_calls = [p for m, p in bridge.calls if m == "scroll"]
    assert scroll_calls == []


@pytest.mark.asyncio
async def test_any_monitor_and_secondary_tv_window_tiling_and_scroll_clamping():
    """Verify multi-display / secondary TV (offset X=2560 or negative X=-1280) window tiling and scroll clamping."""
    display_cfg = {
        "screen_x": 2560,
        "screen_y": 0,
        "screen_width": 1920,
        "screen_height": 1080,
        "visible_x": 2560,
        "visible_y": 28,
        "visible_width": 1920,
        "visible_height": 1052,
    }
    placed_bounds: list[dict[str, Any]] = []

    def handle(method: str, params: dict[str, Any]) -> dict[str, Any]:
        if method == "get_status":
            return dict(display_cfg)
        if method == "manage_window":
            placed_bounds.append(params)
            return {"success": True, "message": "Positioned on TV"}
        if method == "list_windows":
            return {
                "windows": [
                    {"title": "Comet", "x": 3520, "y": 28, "width": 960, "height": 1052, "minimized": False}
                ]
            }
        return {"success": True}

    bridge = BridgeClient(handle)
    router = FastReflexRouter(bridge=bridge, control_mode="full")

    tile_res = await router.snap_or_tile_windows("Comet", layout="right_half")
    assert tile_res["success"] is True
    assert placed_bounds[-1]["x"] == 3520.0
    assert placed_bounds[-1]["y"] == 28.0
    assert placed_bounds[-1]["width"] == 960.0
    assert placed_bounds[-1]["height"] == 1052.0

    # Default scroll (500, 500) must clamp into Comet's right-half normalized pane (~750, 513) on the secondary TV!
    await router.scroll_screen(direction="down", amount=320, x=500, y=500)
    scroll_call = [p for m, p in bridge.calls if m == "scroll"][-1]
    assert 720.0 <= scroll_call["x"] <= 780.0

    # Also verify negative-coordinate compact left monitor (-1280x720)
    display_cfg.update({
        "screen_x": -1280,
        "screen_y": 0,
        "screen_width": 1280,
        "screen_height": 720,
        "visible_x": -1280,
        "visible_y": 25,
        "visible_width": 1280,
        "visible_height": 695,
    })
    await router.snap_or_tile_windows("Grok Bot", layout="left_half")
    assert placed_bounds[-1]["x"] == -1280.0
    assert placed_bounds[-1]["width"] == 640.0
    assert placed_bounds[-1]["height"] == 695.0


@pytest.mark.asyncio
async def test_one_shot_delete_after_and_punctuation_tolerant_edit():
    """Verify `operation='delete_after'` trims trailing text in 1 shot and `operation='edit'` tolerates punctuation variance."""
    simulated_box = {
        "text": "Let's lock in option C, but we're going to use this for all the episodes. If you need colors."
    }

    def handle(method: str, params: dict[str, Any]) -> dict[str, Any]:
        if method == "focus_input":
            return {"success": True, "found_input": True, "matched_label": "Prompt"}
        if method == "press_hotkey":
            chord = params.get("chord")
            if chord == "cmd+c":
                subprocess.run(["/usr/bin/pbcopy"], input=simulated_box["text"].encode("utf-8"), check=True)
            elif chord == "cmd+v":
                out = subprocess.run(["/usr/bin/pbpaste"], capture_output=True, check=True).stdout
                simulated_box["text"] = out.decode("utf-8", errors="replace")
        return {"success": True}

    bridge = BridgeClient(handle)
    router = FastReflexRouter(bridge=bridge, control_mode="full")

    res_trim = await router.draft_or_edit_text_in_field(
        operation="delete_after",
        find_text="episodes",
        app_name="Grok Bot",
    )
    assert res_trim["success"] is True
    assert res_trim["resulting_text"] == "Let's lock in option C, but we're going to use this for all the episodes"
    assert simulated_box["text"] == "Let's lock in option C, but we're going to use this for all the episodes"

    # Punctuation-tolerant edit: STT says comma "option C. but" when field actually has "option C, but"
    res_fuzzy = await router.draft_or_edit_text_in_field(
        operation="edit",
        find_text="option C. but",
        replace_with="Option C — and",
        app_name="Grok Bot",
    )
    assert res_fuzzy["success"] is True
    assert simulated_box["text"].startswith("Let's lock in Option C — and we're going to use this")
