from __future__ import annotations

import time
from google.genai import types

from tandem_core.live_orchestrator import IdleParkGate, build_live_tool_declarations


def test_idle_park_gate_parks_after_timeout_when_idle() -> None:
    gate = IdleParkGate(idle_timeout_seconds=0.05)
    gate.is_hot = True
    gate.touch()
    assert not gate.should_park()
    time.sleep(0.07)
    assert gate.should_park()


def test_idle_park_gate_stays_awake_while_antigravity_builder_runs() -> None:
    gate = IdleParkGate(idle_timeout_seconds=0.02)
    gate.is_hot = True
    gate.active_background_jobs = 1
    time.sleep(0.05)
    assert not gate.should_park()
    gate.active_background_jobs = 0
    assert gate.should_park()


def test_live_tool_declarations_configure_non_blocking_antigravity_builder() -> None:
    tools = build_live_tool_declarations()
    assert len(tools) == 1
    decls = {d.name: d for d in (tools[0].function_declarations or [])}
    assert "inspect_desktop" in decls
    assert "click_ui_element" in decls
    assert "execute_action_chain" in decls
    assert "draw_tactical_hud" in decls
    assert "delegate_to_antigravity_builder" in decls
    assert decls["delegate_to_antigravity_builder"].behavior == types.Behavior.NON_BLOCKING
