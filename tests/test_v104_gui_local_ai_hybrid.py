from __future__ import annotations

import os
from pathlib import Path

from tandem_core import config
from tandem_core.model_providers import (
    ModelProviderHarness,
    describe_capabilities_for_key,
    discover_local_ollama_vision_model,
)


def test_gui_ollama_model_env_override_and_cloud_only_disable(monkeypatch) -> None:
    """Verifies the 3 GUI modes written to `~/.tandem/.env` (`TANDEM_OLLAMA_MODEL`):
    1. Explicit Hybrid model (`qwen3-vl:8b-instruct`) shows in `NAV` and acts as $0 secondary failover.
    2. `TANDEM_OLLAMA_MODEL=off` cleanly disables local Ollama failover (Cloud-Only Mode).
    3. `ollama:<model>` in Keychain runs 100% Pure Offline Mode."""
    for var in ("OPENAI_API_KEY", "ANTHROPIC_API_KEY", "XAI_API_KEY", "OPENROUTER_API_KEY", "TANDEM_PLANNER_PROVIDER"):
        monkeypatch.delenv(var, raising=False)

    # 1. $0 Hybrid Mode (`TANDEM_OLLAMA_MODEL=qwen3-vl:8b-instruct`)
    monkeypatch.setenv("TANDEM_OLLAMA_MODEL", "qwen3-vl:8b-instruct")
    assert discover_local_ollama_vision_model() == "qwen3-vl:8b-instruct"

    caps = describe_capabilities_for_key("AIza_test_free_tier_placeholder")
    assert caps["provider"] == "GEMINI"
    assert "M4(qwen3-vl:8b-instruct)" in caps["navigator_model"]

    harness = ModelProviderHarness(primary_gemini_key="AIza_test_free_tier_placeholder")
    assert harness.active_secondary_provider() == ("ollama", "", "qwen3-vl:8b-instruct")

    # 2. Cloud-Only Mode (`TANDEM_OLLAMA_MODEL=off`)
    monkeypatch.setenv("TANDEM_OLLAMA_MODEL", "off")
    assert discover_local_ollama_vision_model() == ""
    caps_cloud = describe_capabilities_for_key("AIza_test_paid_tier_placeholder")
    assert "M4(" not in caps_cloud["navigator_model"]

    # 3. 100% Pure Offline Mode (`ollama:qwen3-vl:4b-instruct`)
    caps_offline = describe_capabilities_for_key("ollama:qwen3-vl:4b-instruct")
    assert caps_offline["provider"] == "LOCAL OLLAMA"
    assert caps_offline["navigator_model"] == "ollama:qwen3-vl:4b-instruct"


def test_vault_env_takes_precedence_over_repo_env(monkeypatch, tmp_path: Path) -> None:
    """GUI settings written to `~/.tandem/.env` must take precedence over any default `REPO_ROOT/.env`."""
    fake_vault = tmp_path / "vault"
    fake_repo = tmp_path / "repo"
    fake_vault.mkdir()
    fake_repo.mkdir()

    (fake_vault / ".env").write_text("TANDEM_OLLAMA_MODEL=qwen3-vl:8b-instruct\n", encoding="utf-8")
    (fake_repo / ".env").write_text("TANDEM_OLLAMA_MODEL=qwen2.5vl:7b\n", encoding="utf-8")

    monkeypatch.delenv("TANDEM_OLLAMA_MODEL", raising=False)
    monkeypatch.setattr(config, "USER_TANDEM_DIR", fake_vault)
    monkeypatch.setattr(config, "REPO_ROOT", fake_repo)

    config.load_all_env_files()
    assert os.environ.get("TANDEM_OLLAMA_MODEL") == "qwen3-vl:8b-instruct"
