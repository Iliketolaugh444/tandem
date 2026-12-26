from __future__ import annotations

import asyncio
import json
from typing import Any
from unittest.mock import patch

import pytest

import tandem_core.model_providers as mp
from tandem_core.config import TandemConfig
from tandem_core.fast_router import FastReflexRouter
from tandem_core.model_providers import ModelProviderHarness, describe_capabilities_for_key
from tandem_core.navigator_agent import AutonomousNavigator, NAVIGATOR_MODEL_PRIORITY


class BridgeClient:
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


def test_navigator_prioritizes_free_tier_friendly_helium_first():
    assert NAVIGATOR_MODEL_PRIORITY[0] == "gemini-4-helium"


def test_auto_discovers_local_m4_ollama_vision_model_for_hybrid_and_pure_local(monkeypatch):
    for var in ("TANDEM_PLANNER_PROVIDER", "TANDEM_OLLAMA_MODEL", "OPENAI_API_KEY", "ANTHROPIC_API_KEY", "XAI_API_KEY", "OPENROUTER_API_KEY"):
        monkeypatch.delenv(var, raising=False)
    monkeypatch.setattr(mp, "load_provider_key_from_keychain", lambda p: "")
    fake_tags = json.dumps({
        "models": [
            {"name": "llama3.2:3b"},
            {"name": "qwen3-vl:8b-instruct"},
        ]
    }).encode("utf-8")

    class FakeHTTPResp:
        def __enter__(self):
            return self

        def __exit__(self, *args):
            return False

        def read(self):
            return fake_tags

    with patch("urllib.request.urlopen", return_value=FakeHTTPResp()):
        discovered = mp.discover_local_ollama_vision_model()
        assert discovered == "qwen3-vl:8b-instruct"

        # Hybrid mode: Gemini key active + local Ollama running -> secondary failover auto-wired!
        harness = ModelProviderHarness(primary_gemini_key="AIzaSyDummyFreeTierKey123")
        sec = harness.active_secondary_provider()
        assert sec == ("ollama", "", "qwen3-vl:8b-instruct")

        caps = describe_capabilities_for_key("AIzaSyDummyFreeTierKey123", live_model="gemini-4-live", voice_name="Aoede")
        assert caps["provider"] == "GEMINI"
        assert "M4(qwen3-vl:8b-instruct)" in caps["navigator_model"]

        # Pure offline mode: `ollama:auto` or `ollama:` resolves automatically to installed M4 model!
        pure_caps = describe_capabilities_for_key("ollama:auto")
        assert pure_caps["provider"] == "LOCAL OLLAMA"
        assert pure_caps["navigator_model"] == "ollama:qwen3-vl:8b-instruct"


@pytest.mark.asyncio
async def test_window_title_forwarded_for_targeted_popup_close_and_focus():
    """Regression test for 16:36:37 & 16:38:10: closing 'profile picker' or bringing 'Choose an account'
    to the front passes `window_title` directly to `manage_window` / `focus_app`."""
    bridge = BridgeClient(lambda m, p: {"success": True, "state": "VISIBLE", "message": "OK"})
    router = FastReflexRouter(bridge=bridge, control_mode="full")

    await router.manage_app_window(app_name="Google Chrome", action="close_window", window_title="profile")
    mw_call = [p for m, p in bridge.calls if m == "manage_window"][-1]
    assert mw_call["action"] == "close_window"
    assert mw_call["window_title"] == "profile"

    await router.open_or_focus_app(app_name="Google Chrome", force_foreground=True, window_title="Choose an account")
    foc_call = [p for m, p in bridge.calls if m == "focus_app"][-1]
    assert foc_call["window_title"] == "Choose an account"
