from __future__ import annotations

import json
import os
from pathlib import Path
import sys
from typing import Any
import pytest

from google.genai import types
from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client

import tandem_core.mcp_hub as mcp_hub_mod
from tandem_core.config import REPO_ROOT
from tandem_core.fast_router import FastReflexRouter
from tandem_core.live_orchestrator import build_live_tool_declarations
from tandem_core.mcp_hub import MCPHub


class PrecisionFakeBridge:
    def __init__(self) -> None:
        self.calls: list[tuple[str, dict[str, Any]]] = []

    async def call(self, method: str, params: dict[str, Any] | None = None, timeout: float = 10.0) -> dict[str, Any]:
        p = dict(params or {})
        self.calls.append((method, p))
        if method == "click_by_text":
            return {
                "success": True,
                "matched_label": p.get("target_text"),
                "near_text": p.get("near_text"),
                "screen_x": 1405,
                "screen_y": 188,
                "message": "Dead-on center click",
            }
        if method == "inspect_browser_dom":
            return {
                "success": True,
                "browser": p.get("browser") if p.get("browser") not in (None, "", "auto") else "Comet",
                "active_url": "https://x.com/home",
                "tab_count": 2,
                "tabs": [{"title": "Home / X", "selected": True, "norm_x": 180, "norm_y": 42}],
                "dom_element_count": 14,
                "elements": [{"id": "W1", "role": "Button", "title": "Follow", "norm_x": 549, "norm_y": 131}],
            }
        return {"success": True}


@pytest.mark.asyncio
async def test_packaged_builtin_browser_mcp_stdio_handshake() -> None:
    params = StdioServerParameters(
        command=sys.executable,
        args=["-m", "tandem_core.builtin_browser_mcp"],
        env={**os.environ, "PYTHONPATH": str(REPO_ROOT)},
    )
    async with stdio_client(params) as (r, w):
        async with ClientSession(r, w) as session:
            await session.initialize()
            listed = await session.list_tools()
            tool_names = {t.name for t in listed.tools}
            expected = {
                "browser_set_target",
                "browser_get_state",
                "browser_open_url",
                "browser_switch_tab",
                "browser_query_dom",
                "browser_click",
                "browser_fill",
                "browser_navigate",
            }
            assert expected.issubset(tool_names)


@pytest.mark.asyncio
async def test_dynamic_mcp_hub_synthesizes_and_verifies_davinci_resolve_mcp(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr(mcp_hub_mod, "MCP_REGISTRY_PATH", tmp_path / "mcp_servers.json")
    monkeypatch.setattr(mcp_hub_mod, "CUSTOM_MCPS_DIR", tmp_path / "custom_mcps")

    bridge = PrecisionFakeBridge()
    hub = MCPHub(bridge=bridge)  # type: ignore[arg-type]

    # Build & live-handshake verify a custom DaVinci Resolve MCP server on the fly!
    res = await hub.connect_or_build_app_mcp("DaVinci Resolve")
    assert res["success"] is True, f"Failed to synthesize DaVinci Resolve MCP: {res}"
    assert res["server_id"] == "davinci_resolve-mcp"
    assert "davinci_resolve_project_status" in res["tools"]
    assert "davinci_resolve_switch_page" in res["tools"]
    assert "davinci_resolve_run_menu_command" in res["tools"]

    all_srv = await hub.list_servers_and_tools()
    assert "tandem-browser" in all_srv["servers"]
    assert "davinci_resolve-mcp" in all_srv["servers"]


@pytest.mark.asyncio
async def test_click_by_text_browser_switch_and_visible_antigravity_handoff() -> None:
    bridge = PrecisionFakeBridge()
    router = FastReflexRouter(bridge=bridge)  # type: ignore[arg-type]

    # 1. Dead-on semantic click with `near_text` spatial anchor
    click_res = await router.click_element_by_text(target_text="Follow", near_text="@alex_dev")
    assert click_res["success"] is True
    assert click_res["screen_x"] == 1405
    assert click_res["screen_y"] == 188

    # 2. Browser MCP tab switching
    tab_res = await router.browser_mcp_action(action="switch_tab", target_or_url="Home / X")
    assert tab_res["success"] is True
    assert tab_res["switched_to_tab"] == "Home / X"

    # 3. Visible Antigravity Desktop App handoff record
    hoff = await router.handoff_to_antigravity_app(
        prompt="Add a Safari extension export button to Tandem.",
        auto_submit=True,
    )
    assert hoff["success"] is True
    assert Path(hoff["handoff_record"]).exists()


def test_live_declarations_expose_click_by_text_mcp_hub_and_visible_handoff() -> None:
    tools = build_live_tool_declarations()
    decls = {d.name: d for d in (tools[0].function_declarations or [])}
    for name in (
        "click_element_by_text",
        "browser_mcp_action",
        "connect_or_build_app_mcp",
        "call_connected_mcp_tool",
        "list_connected_mcps",
        "handoff_to_antigravity_app",
    ):
        assert name in decls
    assert decls["connect_or_build_app_mcp"].behavior == types.Behavior.NON_BLOCKING
