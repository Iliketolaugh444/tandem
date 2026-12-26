from __future__ import annotations

import json
from pathlib import Path
from typing import Any
import pytest

from google.genai import types

from tandem_core.fast_router import FastReflexRouter
from tandem_core.live_orchestrator import build_live_tool_declarations
from tandem_core.skills_vault import SkillsVault
from tandem_core.software_manager import SoftwareManager


class MockBridge:
    def __init__(self, approve_safety: bool = False) -> None:
        self.calls: list[tuple[str, dict[str, Any]]] = []
        self.approve_safety = approve_safety

    async def call(self, method: str, params: dict[str, Any] | None = None, timeout: float = 10.0) -> dict[str, Any]:
        p = dict(params or {})
        self.calls.append((method, p))
        if method == "prompt_safety":
            return {"approved": self.approve_safety, "id": p.get("id", "s1")}
        if method == "focus_app":
            if p.get("launch_if_missing") is False:
                return {"success": False, "message": "App not running"}
            return {"success": True, "pid": 4242}
        if method == "drag_mouse":
            return {"success": True, "message": f"Dragged {p.get('button')}"}
        if method == "move_cursor":
            return {"success": True, "screen_x": 100, "screen_y": 200}
        if method == "list_menus":
            return {"success": True, "app_name": p.get("app_name") or "Blender", "menus": [{"menu": "Render", "items": ["Render > Render Image"]}]}
        if method == "trigger_menu":
            return {"success": True, "message": f"Triggered {p.get('menu_path')}"}
        if method == "skyshot_context":
            return {
                "frontmost_app": "Blender",
                "focused_window_title": "Blender",
                "selected_text": "Cube.001",
                "mouse_x": 512,
                "mouse_y": 420,
                "element_under_mouse": {"role": "Button", "title": "Render Image"},
            }
        return {"success": True}


@pytest.mark.asyncio
async def test_drag_hover_menu_coach_and_skyshot_routing() -> None:
    bridge = MockBridge()
    router = FastReflexRouter(bridge=bridge, control_mode="full", feedback_mode="copilot")  # type: ignore[arg-type]

    # 1. Middle-mouse + Shift 3D viewport pan drag
    drag_res = await router.drag_mouse_on_screen(
        from_x=400, from_y=450, to_x=650, to_y=380, button="middle", modifiers=["shift"], label="3D Pan"
    )
    assert drag_res["success"] is True
    drag_calls = [p for m, p in bridge.calls if m == "drag_mouse"]
    assert len(drag_calls) == 1
    assert drag_calls[0]["button"] == "middle"
    assert drag_calls[0]["modifiers"] == ["shift"]

    # 2. Hover + Pin annotation
    hov_res = await router.hover_mouse_on_screen(300, 220, label="Inspect Tool")
    assert hov_res["success"] is True
    assert any(m == "move_cursor" for m, _ in bridge.calls)

    # 3. Universal Menu Bar inspection & trigger
    menus = await router.inspect_app_menus("Blender")
    assert menus["menus"][0]["menu"] == "Render"
    trig = await router.trigger_app_menu("Render > Render Image", app_name="Blender")
    assert trig["success"] is True

    # 4. Skyshot cursor & selection context
    sky = await router.capture_skyshot_context()
    assert sky["selected_text"] == "Cube.001"
    assert sky["element_under_mouse"]["title"] == "Render Image"

    # 5. Skydive-style Visual Coach / Teaching callouts
    coach = await router.guide_user_on_screen(
        steps_json=json.dumps([
            {"kind": "pin", "x": 120, "y": 40, "label": "Open Render Menu", "color": "cyan"},
            {"kind": "circle", "x": 500, "y": 500, "width": 120, "height": 120, "label": "3D Viewport", "color": "emerald"},
        ]),
        caption="Click Render -> Render Image or press F12.",
    )
    assert coach["success"] is True
    assert coach["callouts_drawn"] == 2

    # 6. Cursor speed tier switching
    spd = await router.set_tandem_mode(cursor_speed="teach")
    assert spd["updated"]["cursor_speed"] == "teach"


@pytest.mark.asyncio
async def test_cmd_q_never_relaunches_already_closed_app() -> None:
    bridge = MockBridge()
    router = FastReflexRouter(bridge=bridge, control_mode="split")  # type: ignore[arg-type]
    res = await router.type_or_hotkey(hotkey="cmd+q", app_name="Google Chrome")
    assert res["success"] is True
    assert "already closed" in res["summary"]
    assert not any(m == "press_hotkey" for m, _ in bridge.calls)


@pytest.mark.asyncio
async def test_filesystem_operations_and_destructive_delete_shield(tmp_path: Path) -> None:
    bridge = MockBridge(approve_safety=False)
    router = FastReflexRouter(bridge=bridge)  # type: ignore[arg-type]

    test_file = tmp_path / "notes" / "plan.txt"
    w_res = await router.filesystem_action("write_file", str(test_file), content="Hello Tandem")
    assert w_res["success"] is True

    a_res = await router.filesystem_action("append_file", str(test_file), content="\nLine 2")
    assert a_res["success"] is True

    r_res = await router.filesystem_action("read_file", str(test_file))
    assert r_res["success"] is True
    assert "Hello Tandem\nLine 2" in r_res["content"]

    l_res = await router.filesystem_action("list_dir", str(test_file.parent))
    assert l_res["count"] == 1

    copied = tmp_path / "notes" / "plan_copy.txt"
    c_res = await router.filesystem_action("copy", str(test_file), destination=str(copied))
    assert c_res["success"] is True and copied.exists()

    # Destructive delete MUST be blocked when user declines Safety Shield!
    del_res = await router.filesystem_action("delete", str(copied))
    assert del_res["success"] is False
    assert "BLOCKED by Safety Shield" in del_res["error"]
    assert copied.exists()


@pytest.mark.asyncio
async def test_custom_skills_vault_persistence_and_execution(tmp_path: Path) -> None:
    vault_file = tmp_path / "skills.json"
    vault = SkillsVault(vault_path=vault_file)

    saved = vault.save_skill(
        name="Studio Prep",
        description="Focuses Notes and types header",
        steps_json=json.dumps([{"op": "wait_ms", "ms": 20}]),
    )
    assert saved["success"] is True
    assert "studio_prep" in vault.format_for_prompt()

    bridge = MockBridge()
    router = FastReflexRouter(bridge=bridge)  # type: ignore[arg-type]
    router.skills = vault

    ran = await router.manage_custom_skill("run", name="Studio Prep")
    assert ran["success"] is True
    assert ran["steps_result"]["success"] is True


def test_software_manager_locates_system_applications() -> None:
    finder_path = SoftwareManager.find_installed_app("Finder") or SoftwareManager.find_installed_app("Calculator") or SoftwareManager.find_installed_app("TextEdit")
    assert finder_path is not None and finder_path.exists()


def test_live_declarations_include_skydive_parity_and_non_blocking_installer() -> None:
    tools = build_live_tool_declarations()
    decls = {d.name: d for d in (tools[0].function_declarations or [])}
    required = {
        "install_or_manage_app",
        "filesystem_action",
        "list_open_apps_and_windows",
        "inspect_app_menus",
        "trigger_app_menu",
        "drag_mouse_on_screen",
        "hover_mouse_on_screen",
        "capture_skyshot_context",
        "guide_user_on_screen",
        "apple_ecosystem_action",
        "manage_custom_skill",
    }
    assert required.issubset(set(decls.keys()))
    assert decls["install_or_manage_app"].behavior == types.Behavior.NON_BLOCKING
