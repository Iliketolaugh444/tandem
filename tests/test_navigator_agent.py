from __future__ import annotations

import base64
import io
from typing import Any
from PIL import Image
import pytest

from google.genai import types
from tandem_core.config import TandemConfig
from tandem_core.fast_router import FastReflexRouter
from tandem_core.live_orchestrator import build_live_tool_declarations
from tandem_core.navigator_agent import AutonomousNavigator


class DummyBridge:
    def __init__(self) -> None:
        img = Image.new("RGB", (800, 500), (20, 24, 36))
        buf = io.BytesIO()
        img.save(buf, format="JPEG")
        self._b64 = base64.b64encode(buf.getvalue()).decode("ascii")
        self.calls: list[tuple[str, dict[str, Any]]] = []

    async def call(self, method: str, params: dict[str, Any] | None = None, timeout: float = 15.0) -> dict[str, Any]:
        self.calls.append((method, params or {}))
        if method == "capture_frame":
            return {
                "skipped": False,
                "jpeg_base64": self._b64,
                "width": 800,
                "height": 500,
                "screen_width": 2560,
                "screen_height": 1440,
            }
        if method == "inspect_ui_tree":
            return {
                "count": 2,
                "elements": [
                    {
                        "id": "B1",
                        "role": "Button",
                        "title": "Popular",
                        "value": "",
                        "x": 640,
                        "y": 280,
                        "width": 88,
                        "height": 34,
                        "norm_x": 267,
                        "norm_y": 206,
                    }
                ],
            }
        return {"success": True}


def test_live_declarations_include_non_blocking_complex_goal_navigator() -> None:
    tools = build_live_tool_declarations()
    decls = {d.name: d for d in (tools[0].function_declarations or [])}
    assert "execute_complex_goal" in decls
    assert decls["execute_complex_goal"].behavior == types.Behavior.NON_BLOCKING
    assert "steer_active_goal" in decls


@pytest.mark.asyncio
async def test_navigator_som_observation_stamps_element_badges_and_executes_element_click() -> None:
    bridge = DummyBridge()
    router = FastReflexRouter(bridge=bridge, control_mode="full")  # type: ignore[arg-type]
    nav = AutonomousNavigator(config=TandemConfig(api_key="test"), bridge=bridge, router=router)  # type: ignore[arg-type]

    jpeg, ui_map, lookup = await nav._capture_som_observation()
    assert jpeg is not None and len(jpeg) > 500
    assert '[B1] Button: "Popular"' in ui_map
    assert "B1" in lookup

    outcome = await nav._execute_planned_step({"action": "click_element", "element_id": "B1"}, lookup)
    assert "Clicked exact center of B1 at (267,206)" in outcome
