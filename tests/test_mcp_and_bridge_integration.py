from __future__ import annotations

import asyncio
import subprocess
from pathlib import Path
import pytest

from tandem_core.bridge_client import BridgeClient
from tandem_core.config import REPO_ROOT
from tandem_core.mcp_server import mcp


@pytest.mark.asyncio
async def test_mcp_server_registers_all_desktop_and_hud_tools() -> None:
    tools = await mcp.list_tools()
    names = {t.name for t in tools}
    expected = {
        "tandem_status",
        "tandem_capture_screen",
        "tandem_inspect_ui",
        "tandem_split_action",
        "tandem_full_click",
        "tandem_draw_hud",
        "tandem_tile_windows",
        "tandem_youtube_or_web",
        "tandem_list_windows",
        "tandem_manage_window",
        "tandem_drag_mouse",
        "tandem_menu_action",
        "tandem_install_app",
        "tandem_show_subtitle",
        "tandem_set_mode",
    }
    assert expected.issubset(names)


@pytest.mark.asyncio
async def test_live_swift_host_ndjson_bridge_roundtrip() -> None:
    app_bin = REPO_ROOT / "dist" / "Tandem.app" / "Contents" / "MacOS" / "TandemHost"
    spm_bin = REPO_ROOT / "macos-host" / ".build" / "release" / "TandemHost"
    binary = app_bin if app_bin.exists() else spm_bin
    assert binary.exists(), f"Compiled Swift binary not found at {binary}"

    test_port = 47789
    meta_file = Path.home() / ".tandem" / "bridge.json"
    saved_meta = meta_file.read_bytes() if meta_file.exists() else None
    proc = subprocess.Popen(
        [str(binary), "--headless-hud", "--port", str(test_port)],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    bridge = BridgeClient(host="127.0.0.1", port=test_port)
    try:
        connected = False
        for _ in range(25):
            await asyncio.sleep(0.15)
            # Connect directly to test_port using stored token
            token_file = Path.home() / ".tandem" / "bridge.token"
            if token_file.exists():
                bridge.port = test_port
                if await bridge._try_connect(subscribe_events=True):
                    connected = True
                    break
        assert connected, "Failed to authenticate with live Swift TandemHost IPC bridge"

        status = await bridge.call("get_status")
        assert status["feedback_mode"] in ("copilot", "quiet", "ghost")
        assert status["screen_width"] > 0

        # Test cycling all 3 feedback modes + Split/Full control over live Swift IPC
        await bridge.call("set_modes", {"feedback_mode": "quiet", "control_mode": "split"})
        s2 = await bridge.call("get_status")
        assert s2["feedback_mode"] == "quiet"
        assert s2["control_mode"] == "split"

        await bridge.call("set_modes", {"feedback_mode": "ghost", "control_mode": "full"})
        s3 = await bridge.call("get_status")
        assert s3["feedback_mode"] == "ghost"
        assert s3["control_mode"] == "full"

        # Test drawing & clearing cyberpunk HUD overlays
        hud_res = await bridge.call(
            "draw_hud",
            {"kind": "box", "x": 500, "y": 500, "width": 200, "height": 100, "label": "TEST", "color": "emerald"},
        )
        assert hud_res["success"] is True

        clear_res = await bridge.call("clear_hud")
        assert clear_res["success"] is True

        # Test 5-state window engine & Skyshot cursor context over live Swift IPC
        win_res = await bridge.call("list_windows", {})
        assert win_res["success"] is True
        assert isinstance(win_res["apps"], list)

        missing_res = await bridge.call("list_windows", {"app_name": "DefinitelyNotRunningApp123"})
        assert missing_res["state"] == "NOT_RUNNING"

        sky_res = await bridge.call("skyshot_context", {})
        assert 0 <= sky_res["mouse_x"] <= 999
    finally:
        await bridge.close()
        proc.terminate()
        try:
            proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            proc.kill()
        if saved_meta is not None:
            meta_file.write_bytes(saved_meta)
