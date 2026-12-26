from __future__ import annotations

import json
from typing import Any

from mcp.server.mcpserver import MCPServer
import mcp.types as mcp_types

from .bridge_client import BridgeClient
from .config import TandemConfig
from .fast_router import FastReflexRouter


mcp = MCPServer(
    name="tandem-macos",
    title="Tandem Neural macOS Desktop & HUD Server",
    description="Zero-focus-stealing Split Control, Full Cursor/Keyboard Takeover, ScreenCaptureKit vision, and Cyberpunk HUD overlays for macOS.",
    version="0.1.0",
)

_bridge: BridgeClient | None = None
_router: FastReflexRouter | None = None


async def _get_router() -> tuple[BridgeClient, FastReflexRouter]:
    global _bridge, _router
    if _bridge is None:
        cfg = TandemConfig.from_env()
        _bridge = BridgeClient(host=cfg.bridge_host, port=cfg.bridge_port)
        _router = FastReflexRouter(
            bridge=_bridge,
            control_mode=cfg.default_control_mode,
            feedback_mode=cfg.default_feedback_mode,
        )
    if not _bridge.is_connected:
        await _bridge.ensure_host_running_and_connect(subscribe_events=False, auto_launch_host=True)
    assert _router is not None
    return _bridge, _router


@mcp.tool(
    name="tandem_status",
    description="Get Tandem macOS Host connection status, active modes (Co-Pilot/Quiet/Ghost, Split/Full), permissions, and zero-idle-burn telemetry.",
)
async def tandem_status() -> str:
    bridge, _ = await _get_router()
    status = await bridge.call("get_status")
    status["bridge_connected"] = bridge.is_connected
    return json.dumps(status, indent=2)


@mcp.tool(
    name="tandem_capture_screen",
    description="Capture the live macOS screen (or a 2x Retina crop when crop_width > 0) via ScreenCaptureKit.",
)
async def tandem_capture_screen(
    force: bool = True,
    crop_x: float = -1,
    crop_y: float = -1,
    crop_width: float = 0,
    crop_height: float = 0,
) -> list[mcp_types.TextContent | mcp_types.ImageContent]:
    bridge, router = await _get_router()
    if crop_width > 0 and crop_height > 0 and crop_x >= 0 and crop_y >= 0:
        res = await router.capture_foveated_crop(crop_x, crop_y, crop_width, crop_height)
    else:
        res = await bridge.call("capture_frame", {"force": force, "max_dimension": 1280, "jpeg_quality": 0.76})

    b64 = res.get("jpeg_base64")
    meta = {k: v for k, v in res.items() if k != "jpeg_base64"}
    blocks: list[mcp_types.TextContent | mcp_types.ImageContent] = [
        mcp_types.TextContent(type="text", text=json.dumps(meta, indent=2))
    ]
    if b64:
        blocks.append(mcp_types.ImageContent(type="image", data=b64, mimeType="image/jpeg"))
    return blocks


@mcp.tool(
    name="tandem_inspect_ui",
    description="Scan the macOS Accessibility UI tree of the frontmost app or any named background app (`app_name`) to retrieve element IDs (B1, T1, M1) and 0..999 coordinates.",
)
async def tandem_inspect_ui(app_name: str = "", max_nodes: int = 85) -> str:
    _, router = await _get_router()
    res = await router.inspect_desktop(app_name=app_name, max_nodes=max_nodes)
    return json.dumps(res, indent=2)


@mcp.tool(
    name="tandem_split_action",
    description="Zero-Focus-Stealing Split Control: press/fill an Accessibility element ID (e.g. 'B1', 'T1') or send text/hotkeys directly to a background macOS app without moving the user's cursor!",
)
async def tandem_split_action(
    element_id: str = "",
    action: str = "press",
    value: str = "",
    text: str = "",
    hotkey: str = "",
    app_name: str = "",
) -> str:
    _, router = await _get_router()
    results: dict[str, Any] = {}
    if element_id:
        results["ax"] = await router.click_ui_element(
            element_id=element_id,
            action=action,
            value=value,
        )
    if text or hotkey:
        prev_mode = router.control_mode
        router.control_mode = "split"
        try:
            results["keys"] = await router.type_or_hotkey(text=text, hotkey=hotkey, app_name=app_name)
        finally:
            router.control_mode = prev_mode
    return json.dumps(results, indent=2)


@mcp.tool(
    name="tandem_full_click",
    description="Click a normalized 0..999 coordinate on the macOS screen with a glowing HUD reticle and <10ms human cursor-move override.",
)
async def tandem_full_click(
    x: float,
    y: float,
    button: str = "left",
    clicks: int = 1,
    label: str = "",
) -> str:
    _, router = await _get_router()
    res = await router.click_screen_point(x=x, y=y, button=button, clicks=clicks, label=label)
    return json.dumps(res, indent=2)


@mcp.tool(
    name="tandem_draw_hud",
    description="Draw a glowing cyberpunk tactical annotation (`box`, `circle`, `arrow`, `reticle`, `pin`, or freeform Bezier `path`) on the user's macOS display using 0..999 coordinates.",
)
async def tandem_draw_hud(
    kind: str = "box",
    x: float = 400,
    y: float = 300,
    width: float = 180,
    height: float = 80,
    to_x: float = -1,
    to_y: float = -1,
    points_json: str = "",
    smooth: bool = True,
    label: str = "",
    color: str = "emerald",
    ttl: float = 5.0,
) -> str:
    _, router = await _get_router()
    pts: list[list[float]] | None = None
    if points_json.strip():
        parsed = json.loads(points_json)
        if isinstance(parsed, list):
            pts = parsed
    res = await router.draw_tactical_hud(
        kind=kind,
        x=x,
        y=y,
        width=width,
        height=height,
        to_x=to_x if to_x >= 0 else None,
        to_y=to_y if to_y >= 0 else None,
        points=pts,
        smooth=smooth,
        label=label,
        color=color,
        ttl=ttl,
    )
    return json.dumps(res, indent=2)


@mcp.tool(
    name="tandem_tile_windows",
    description="Snap a macOS app window (`left_half`, `right_half`, `top_half`, `bottom_half`, `center`) or tile two apps side-by-side (`second_app_name`).",
)
async def tandem_tile_windows(
    app_name: str,
    layout: str = "left_half",
    second_app_name: str = "",
) -> str:
    _, router = await _get_router()
    res = await router.snap_or_tile_windows(
        app_name=app_name,
        layout=layout,
        second_app_name=second_app_name,
    )
    return json.dumps(res, indent=2)


@mcp.tool(
    name="tandem_youtube_or_web",
    description="Zero-quota YouTube channel/video ranker (`/videos` + `/shorts` + InnerTube Popular chip numeric view-count sort) and web lookup, optionally opening #1 in Chrome.",
)
async def tandem_youtube_or_web(
    query: str,
    target: str = "youtube_most_viewed",
    open_in_browser: bool = False,
) -> str:
    _, router = await _get_router()
    res = await router.lookup_youtube_or_web(
        query=query,
        target=target,
        open_in_browser=open_in_browser,
    )
    return json.dumps(res, indent=2)


@mcp.tool(
    name="tandem_list_windows",
    description="Inspect exact 5-state macOS window telemetry (`VISIBLE`, `MINIMIZED_IN_DOCK`, `HIDDEN_CMD_H`, `RUNNING_NO_WINDOWS`, `NOT_RUNNING`) across running apps.",
)
async def tandem_list_windows(app_name: str = "") -> str:
    _, router = await _get_router()
    res = await router.list_open_apps_and_windows(app_name=app_name)
    return json.dumps(res, indent=2)


@mcp.tool(
    name="tandem_manage_window",
    description="Manage any macOS app window or browser tab (`open_or_focus`, `restore`, `new_window`, `minimize`, `maximize`, `close_tab`, `reopen_closed_tab`, `close_window`, `quit`).",
)
async def tandem_manage_window(app_name: str, action: str = "open_or_focus") -> str:
    _, router = await _get_router()
    res = await router.manage_app_window(app_name=app_name, action=action)
    return json.dumps(res, indent=2)


@mcp.tool(
    name="tandem_drag_mouse",
    description="Smoothly drag mouse from (from_x, from_y) to (to_x, to_y) on 0..999 grid supporting `left`, `middle` (3D orbit), or `right` buttons and modifier keys.",
)
async def tandem_drag_mouse(
    from_x: float,
    from_y: float,
    to_x: float,
    to_y: float,
    button: str = "left",
    modifiers_csv: str = "",
    label: str = "",
) -> str:
    _, router = await _get_router()
    mods = [m.strip() for m in modifiers_csv.split(",") if m.strip()] if modifiers_csv.strip() else None
    res = await router.drag_mouse_on_screen(from_x, from_y, to_x, to_y, button=button, modifiers=mods, label=label)
    return json.dumps(res, indent=2)


@mcp.tool(
    name="tandem_menu_action",
    description="Inspect (`menu_path=''`) or trigger (`menu_path='File > New Window'`) any macOS Menu Bar item in any running application.",
)
async def tandem_menu_action(app_name: str = "", menu_path: str = "") -> str:
    _, router = await _get_router()
    if not menu_path.strip():
        res = await router.inspect_app_menus(app_name=app_name)
    else:
        res = await router.trigger_app_menu(menu_path=menu_path, app_name=app_name)
    return json.dumps(res, indent=2)


@mcp.tool(
    name="tandem_install_app",
    description="Check, search, or install any macOS application or CLI package via Homebrew Cask/Formula or direct `.dmg`/`.zip` URL.",
)
async def tandem_install_app(
    app_or_package: str,
    action: str = "install",
    download_url: str = "",
    launch_after_install: bool = True,
) -> str:
    _, router = await _get_router()
    res = await router.install_or_manage_app(
        action=action,
        app_or_package=app_or_package,
        download_url=download_url,
        launch_after_install=launch_after_install,
    )
    return json.dumps(res, indent=2)


@mcp.tool(
    name="tandem_click_by_text",
    description="Dead-on <35ms semantic button/link/tab clicker across ANY browser (Chrome, Comet, Safari, Edge, Brave, Arc) or native app, with optional `near_text` spatial disambiguation.",
)
async def tandem_click_by_text(
    target_text: str,
    near_text: str = "",
    app_name: str = "",
    role_filter: str = "",
) -> str:
    _, router = await _get_router()
    res = await router.click_element_by_text(
        target_text=target_text,
        near_text=near_text,
        app_name=app_name,
        role_filter=role_filter,
    )
    return json.dumps(res, indent=2)


@mcp.tool(
    name="tandem_browser_mcp",
    description="Control any open browser (Chrome, Comet, Safari, Edge, Brave, Arc) via Tandem's packaged Browser MCP: `set_browser`, `get_state`, `open_url`, `switch_tab`, `query_dom`, `click`, `fill`, `back`, `forward`, `reload`, `close_tab`.",
)
async def tandem_browser_mcp(
    action: str = "get_state",
    target_or_url: str = "",
    near_or_value: str = "",
    browser: str = "",
    submit: bool = False,
) -> str:
    _, router = await _get_router()
    res = await router.browser_mcp_action(
        action=action,
        target_or_url=target_or_url,
        near_or_value=near_or_value,
        browser=browser,
        submit=submit,
    )
    return json.dumps(res, indent=2)


@mcp.tool(
    name="tandem_show_subtitle",
    description="Display a high-contrast cyberpunk glass HUD message/subtitle on the user's macOS screen.",
)
async def tandem_show_subtitle(text: str, speaker: str = "ANTIGRAVITY", duration: float = 5.5) -> str:
    bridge, _ = await _get_router()
    res = await bridge.call("show_subtitle", {"text": text, "speaker": speaker, "duration": duration})
    return json.dumps(res)


@mcp.tool(
    name="tandem_set_mode",
    description="Switch Tandem's feedback mode ('copilot', 'quiet', 'ghost'), control mode ('split', 'full'), or mic mode ('always_listening', 'push_to_talk', 'muted').",
)
async def tandem_set_mode(
    feedback_mode: str = "",
    control_mode: str = "",
    mic_mode: str = "",
) -> str:
    _, router = await _get_router()
    res = await router.set_tandem_mode(
        feedback_mode=feedback_mode,
        control_mode=control_mode,
        mic_mode=mic_mode,
    )
    return json.dumps(res, indent=2)


def run_mcp_stdio() -> None:
    mcp.run(transport="stdio")


if __name__ == "__main__":
    run_mcp_stdio()
