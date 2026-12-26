from __future__ import annotations

import asyncio
import base64
import json
import os
import subprocess
import urllib.error
import urllib.request
from dataclasses import dataclass
from typing import Any

from google import genai
from google.genai import types

from .config import KEYCHAIN_SERVICE


SUPPORTED_PROVIDERS: dict[str, dict[str, str]] = {
    "gemini": {
        "env_var": "GEMINI_API_KEY",
        "default_model": "gemini-4-hydrogen",
        "endpoint": "google-genai://v1beta",
        "capabilities": "Full-Duplex Native Voice (Gemini Live) + Multimodal Vision + JSON Planner (Flagship Default)",
    },
    "openai": {
        "env_var": "OPENAI_API_KEY",
        "default_model": "gpt-4.1-mini",
        "endpoint": "https://api.openai.com/v1/chat/completions",
        "capabilities": "Multimodal Vision + JSON Planner / Curation",
    },
    "anthropic": {
        "env_var": "ANTHROPIC_API_KEY",
        "default_model": "claude-sonnet-4-5",
        "endpoint": "https://api.anthropic.com/v1/messages",
        "capabilities": "Multimodal Vision + JSON Planner / Curation",
    },
    "xai": {
        "env_var": "XAI_API_KEY",
        "default_model": "grok-3-mini",
        "endpoint": "https://api.x.ai/v1/chat/completions",
        "capabilities": "Multimodal Vision + JSON Planner / Curation (Grok)",
    },
    "openrouter": {
        "env_var": "OPENROUTER_API_KEY",
        "default_model": "google/gemini-2.5-flash",
        "endpoint": "https://openrouter.ai/api/v1/chat/completions",
        "capabilities": "300+ Cloud & Open-Weight Models via Unified OpenAI-Compatible API",
    },
    "ollama": {
        "env_var": "TANDEM_OLLAMA_MODEL",
        "default_model": "qwen3-vl:8b-instruct",
        "endpoint": "http://127.0.0.1:11434/api/chat",
        "capabilities": "100% Free Local Apple Silicon (M4) On-Device Vision & JSON Planner",
    },
}


def discover_local_ollama_vision_model(timeout: float = 0.35) -> str:
    """Auto-discovers the best installed local Apple Silicon Ollama vision/GUI model on `127.0.0.1:11434`
    (preferring `qwen3-vl:8b-instruct` > `qwen3-vl` > `qwen2.5vl` > `gemma3` > `llama3.2-vision`).
    Setting `TANDEM_OLLAMA_MODEL=off` cleanly disables local Hybrid failover (Cloud-Only mode)."""
    explicit = os.environ.get("TANDEM_OLLAMA_MODEL", "").strip()
    if explicit.lower() in {"off", "none", "disabled", "false", "0"}:
        return ""
    if explicit and explicit.lower() != "auto":
        return explicit
    tags_url = os.environ.get("TANDEM_OLLAMA_TAGS_URL", "http://127.0.0.1:11434/api/tags").strip()
    try:
        with urllib.request.urlopen(tags_url, timeout=timeout) as r:
            data = json.loads(r.read().decode("utf-8", errors="replace"))
            names = [str(m.get("name", "")).strip() for m in (data.get("models") or []) if m.get("name")]
            if not names:
                return ""
            priority = ("qwen3-vl:8b-instruct", "qwen3-vl", "qwen2.5vl", "gemma3", "llama3.2-vision", "qwen")
            for pref in priority:
                for nm in names:
                    if nm.lower() == pref or nm.lower().startswith(pref):
                        return nm
            return names[0]
    except Exception:
        return ""


def detect_provider_from_api_key(api_key: str) -> str:
    """Auto-detects the AI provider from a pasted BYOK API key prefix."""
    k = api_key.strip()
    if not k:
        return "none"
    if k.startswith("AIza"):
        return "gemini"
    if k.startswith("sk-ant-"):
        return "anthropic"
    if k.startswith("xai-"):
        return "xai"
    if k.startswith("sk-or-"):
        return "openrouter"
    if k.startswith("sk-"):
        return "openai"
    if k.lower().startswith("ollama:"):
        return "ollama"
    return "gemini"


def describe_capabilities_for_key(api_key: str, live_model: str = "", voice_name: str = "Puck") -> dict[str, str]:
    """Computes the exact real-time `LIVE`, `NAV`, `PROVIDER`, and `VOICE` capabilities available
    for whatever API key is currently stored in the macOS Keychain Vault."""
    clean = api_key.strip()
    if not clean:
        return {
            "provider": "NONE",
            "live_model": "NO API KEY",
            "navigator_model": "STANDBY",
            "voice_display": "STANDBY",
        }
    prov = detect_provider_from_api_key(clean)
    if prov == "gemini":
        nav_base = os.environ.get("TANDEM_BUILDER_MODEL", "").strip() or "gemini-4-helium"
        local_ollama = discover_local_ollama_vision_model()
        nav_label = f"{nav_base} + M4({local_ollama})" if local_ollama else nav_base
        return {
            "provider": "GEMINI",
            "live_model": live_model or "gemini-4-live",
            "navigator_model": nav_label,
            "voice_display": f"{voice_name.upper()} (8 HD VOICES)",
        }
    if prov == "ollama":
        raw_m = clean.split(":", 1)[1].strip()
        m = (
            (discover_local_ollama_vision_model() or SUPPORTED_PROVIDERS["ollama"]["default_model"])
            if (not raw_m or raw_m.lower() == "auto")
            else raw_m
        )
        return {
            "provider": "LOCAL OLLAMA",
            "live_model": "CONSOLE + M4 LOCAL",
            "navigator_model": f"ollama:{m}",
            "voice_display": "MACOS SYSTEM TTS",
        }
    meta = SUPPORTED_PROVIDERS.get(prov, SUPPORTED_PROVIDERS["openai"])
    m = os.environ.get(f"TANDEM_{prov.upper()}_MODEL", "").strip() or meta["default_model"]
    label_map = {
        "openai": "OPENAI",
        "anthropic": "ANTHROPIC",
        "xai": "XAI GROK",
        "openrouter": "OPENROUTER",
    }
    p_label = label_map.get(prov, prov.upper())
    return {
        "provider": p_label,
        "live_model": f"CONSOLE ({p_label} KEY)",
        "navigator_model": f"{prov}:{m}",
        "voice_display": "MACOS SYSTEM TTS",
    }


def save_provider_key_to_keychain(provider: str, api_key: str) -> bool:
    """Stores any provider's API key encrypted in the macOS Login Keychain (`dev.openskydive.tandem`)."""
    prov = provider.strip().lower()
    info = SUPPORTED_PROVIDERS.get(prov)
    if not info or not api_key.strip():
        return False
    account = info["env_var"]
    res = subprocess.run(
        [
            "/usr/bin/security",
            "add-generic-password",
            "-U",
            "-s",
            KEYCHAIN_SERVICE,
            "-a",
            account,
            "-l",
            f"Tandem {prov.upper()} API Key",
            "-w",
            api_key.strip(),
        ],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        check=False,
    )
    return res.returncode == 0


def load_provider_key_from_keychain(provider: str) -> str:
    prov = provider.strip().lower()
    info = SUPPORTED_PROVIDERS.get(prov)
    if not info:
        return ""
    env_name = info["env_var"]
    if os.environ.get(env_name, "").strip():
        return os.environ[env_name].strip()
    res = subprocess.run(
        [
            "/usr/bin/security",
            "find-generic-password",
            "-s",
            KEYCHAIN_SERVICE,
            "-a",
            env_name,
            "-w",
        ],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        check=False,
    )
    if res.returncode == 0:
        return res.stdout.decode("utf-8", errors="replace").strip()
    return ""


@dataclass
class ProviderCallResult:
    provider: str
    model: str
    raw_text: str
    parsed_json: dict[str, Any]


class ModelProviderHarness:
    """Universal BYOK Multi-Provider Model Harness for Tandem:
    Tandem's macOS Accessibility, ScreenCaptureKit, Split/Full InputDriver, MCP Hub, SkillsVault,
    and Verified Handoff engine are completely model-agnostic. While Gemini Live + Antigravity
    is the flagship default, this harness lets the planner/curator seamlessly run on OpenAI,
    Anthropic Claude, xAI Grok, OpenRouter, or 100%-local Apple Silicon Ollama models (and even
    fail over automatically if a cloud endpoint returns 503/429!)."""

    def __init__(self, primary_gemini_key: str = "") -> None:
        self.primary_gemini_key = primary_gemini_key.strip()
        self._gemini_client: genai.Client | None = None

    def available_providers(self) -> list[dict[str, Any]]:
        out: list[dict[str, Any]] = []
        for prov, meta in SUPPORTED_PROVIDERS.items():
            if prov == "gemini":
                key = self.primary_gemini_key or load_provider_key_from_keychain("gemini")
                configured = bool(key and key.startswith("AIza")) or (
                    bool(key) and detect_provider_from_api_key(key) == "gemini"
                )
            elif prov == "ollama":
                local_m = discover_local_ollama_vision_model()
                configured = bool(local_m)
            else:
                key = load_provider_key_from_keychain(prov)
                if not key and self.primary_gemini_key and detect_provider_from_api_key(self.primary_gemini_key) == prov:
                    key = self.primary_gemini_key
                configured = bool(key)
            model_override = os.environ.get(f"TANDEM_{prov.upper()}_MODEL", "").strip()
            out.append({
                "provider": prov,
                "configured": configured,
                "model": model_override or meta["default_model"],
                "capabilities": meta["capabilities"],
            })
        return out

    def active_secondary_provider(self) -> tuple[str, str, str] | None:
        """Returns `(provider, api_key, model)` if the user configured an explicit `TANDEM_PLANNER_PROVIDER`
        or pasted a non-Gemini BYOK key (OpenAI, Anthropic, xAI Grok, OpenRouter, or local Ollama)."""
        preferred = os.environ.get("TANDEM_PLANNER_PROVIDER", "").strip().lower()
        if preferred and preferred in SUPPORTED_PROVIDERS and preferred != "gemini":
            key = load_provider_key_from_keychain(preferred)
            if not key and detect_provider_from_api_key(self.primary_gemini_key) == preferred:
                key = self.primary_gemini_key
            model = os.environ.get(f"TANDEM_{preferred.upper()}_MODEL", "").strip() or SUPPORTED_PROVIDERS[preferred]["default_model"]
            if preferred == "ollama" or key:
                return (preferred, key, model)

        # Auto-detect if a non-Gemini key was pasted directly into the main API Key field!
        if self.primary_gemini_key:
            detected = detect_provider_from_api_key(self.primary_gemini_key)
            if detected != "gemini":
                raw_k = self.primary_gemini_key
                if detected == "ollama":
                    raw_m = raw_k.split(":", 1)[1].strip()
                    model = (
                        (discover_local_ollama_vision_model() or SUPPORTED_PROVIDERS["ollama"]["default_model"])
                        if (not raw_m or raw_m.lower() == "auto")
                        else raw_m
                    )
                    return ("ollama", "", model)
                model = os.environ.get(f"TANDEM_{detected.upper()}_MODEL", "").strip() or SUPPORTED_PROVIDERS[detected]["default_model"]
                return (detected, raw_k, model)

        # Prefer $0 local M4 Ollama first for automatic 429/503 failover whenever an active session key (e.g. Free-Tier Gemini)
        # or explicit `TANDEM_OLLAMA_MODEL` is configured (keeps `api_key=""` unit tests deterministic & fast)!
        for backup in ("ollama", "xai", "openai", "anthropic", "openrouter"):
            if backup == "ollama":
                if not (self.primary_gemini_key or os.environ.get("TANDEM_OLLAMA_MODEL", "").strip()):
                    continue
                m = discover_local_ollama_vision_model()
                if m:
                    return ("ollama", "", m)
            else:
                k = load_provider_key_from_keychain(backup)
                if k:
                    m = os.environ.get(f"TANDEM_{backup.upper()}_MODEL", "").strip() or SUPPORTED_PROVIDERS[backup]["default_model"]
                    return (backup, k, m)
        return None

    @staticmethod
    def build_openai_compatible_payload(
        model: str,
        prompt: str,
        system_instruction: str = "",
        image_jpeg: bytes | None = None,
        temperature: float = 0.2,
    ) -> dict[str, Any]:
        messages: list[dict[str, Any]] = []
        if system_instruction:
            messages.append({"role": "system", "content": system_instruction})
        if image_jpeg:
            b64 = base64.b64encode(image_jpeg).decode("ascii")
            messages.append({
                "role": "user",
                "content": [
                    {"type": "image_url", "image_url": {"url": f"data:image/jpeg;base64,{b64}"}},
                    {"type": "text", "text": prompt},
                ],
            })
        else:
            messages.append({"role": "user", "content": prompt})
        return {
            "model": model,
            "messages": messages,
            "temperature": temperature,
            "response_format": {"type": "json_object"},
        }

    @staticmethod
    def build_anthropic_payload(
        model: str,
        prompt: str,
        system_instruction: str = "",
        image_jpeg: bytes | None = None,
        temperature: float = 0.2,
    ) -> dict[str, Any]:
        content: list[dict[str, Any]] = []
        if image_jpeg:
            b64 = base64.b64encode(image_jpeg).decode("ascii")
            content.append({
                "type": "image",
                "source": {"type": "base64", "media_type": "image/jpeg", "data": b64},
            })
        content.append({"type": "text", "text": prompt})
        payload: dict[str, Any] = {
            "model": model,
            "max_tokens": 1024,
            "temperature": temperature,
            "messages": [{"role": "user", "content": content}],
        }
        if system_instruction:
            payload["system"] = system_instruction
        return payload

    @staticmethod
    def build_ollama_payload(
        model: str,
        prompt: str,
        system_instruction: str = "",
        image_jpeg: bytes | None = None,
    ) -> dict[str, Any]:
        messages: list[dict[str, Any]] = []
        if system_instruction:
            messages.append({"role": "system", "content": system_instruction})
        user_msg: dict[str, Any] = {"role": "user", "content": prompt}
        if image_jpeg:
            user_msg["images"] = [base64.b64encode(image_jpeg).decode("ascii")]
        messages.append(user_msg)
        return {
            "model": model,
            "messages": messages,
            "format": "json",
            "stream": False,
        }

    @staticmethod
    def _parse_json_object(raw_text: str) -> dict[str, Any]:
        cleaned = raw_text.strip()
        if cleaned.startswith("```"):
            cleaned = cleaned.strip("`").removeprefix("json").strip()
        return json.loads(cleaned)

    async def generate_json(
        self,
        provider: str,
        api_key: str,
        model: str,
        prompt: str,
        system_instruction: str = "",
        image_jpeg: bytes | None = None,
        temperature: float = 0.2,
        timeout: float = 7.0,
    ) -> ProviderCallResult:
        prov = provider.strip().lower()
        if prov == "gemini":
            if self._gemini_client is None:
                self._gemini_client = genai.Client(api_key=api_key, http_options={"api_version": "v1beta"})
            contents: list[Any] = []
            if image_jpeg:
                contents.append(types.Part.from_bytes(data=image_jpeg, mime_type="image/jpeg"))
            contents.append(prompt)
            cfg = types.GenerateContentConfig(
                system_instruction=system_instruction or None,
                response_mime_type="application/json",
                temperature=temperature,
            )
            resp = await asyncio.wait_for(
                self._gemini_client.aio.models.generate_content(model=model, contents=contents, config=cfg),
                timeout=timeout,
            )
            txt = (resp.text or "{}").strip()
            return ProviderCallResult(provider="gemini", model=model, raw_text=txt, parsed_json=self._parse_json_object(txt))

        endpoint = SUPPORTED_PROVIDERS[prov]["endpoint"]
        headers = {"Content-Type": "application/json", "User-Agent": "Tandem-macOS/0.7"}

        if prov in ("openai", "xai", "openrouter"):
            headers["Authorization"] = f"Bearer {api_key}"
            body = self.build_openai_compatible_payload(model, prompt, system_instruction, image_jpeg, temperature)
        elif prov == "anthropic":
            headers["x-api-key"] = api_key
            headers["anthropic-version"] = "2023-06-01"
            body = self.build_anthropic_payload(model, prompt, system_instruction, image_jpeg, temperature)
        elif prov == "ollama":
            endpoint = os.environ.get("TANDEM_OLLAMA_ENDPOINT", endpoint).strip()
            body = self.build_ollama_payload(model, prompt, system_instruction, image_jpeg)
        else:
            raise ValueError(f"Unsupported provider '{provider}'")

        raw_bytes = json.dumps(body).encode("utf-8")

        def _sync_post() -> str:
            req = urllib.request.Request(endpoint, data=raw_bytes, headers=headers, method="POST")
            with urllib.request.urlopen(req, timeout=timeout) as r:
                return r.read().decode("utf-8", errors="replace")

        resp_body = await asyncio.wait_for(asyncio.to_thread(_sync_post), timeout=timeout + 0.5)
        envelope = json.loads(resp_body)

        if prov in ("openai", "xai", "openrouter"):
            txt = str(envelope["choices"][0]["message"]["content"]).strip()
        elif prov == "anthropic":
            blocks = envelope.get("content") or []
            txt = "".join(str(b.get("text", "")) for b in blocks if b.get("type") == "text").strip()
        else:
            txt = str((envelope.get("message") or {}).get("content", "{}")).strip()

        return ProviderCallResult(provider=prov, model=model, raw_text=txt, parsed_json=self._parse_json_object(txt))
