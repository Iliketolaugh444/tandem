from __future__ import annotations

import asyncio
from pathlib import Path
from typing import Any

from google.antigravity import Agent, BuiltinTools, CapabilitiesConfig, LocalAgentConfig

from .bridge_client import BridgeClient
from .config import TandemConfig


BUILDER_SYSTEM_PROMPT = """You are TANDEM's embedded Google Antigravity Co-Builder Agent running on an M4 Mac Mini.
The user and Tandem's live voice co-pilot have delegated an asynchronous engineering or system task to you.
Work autonomously, cleanly, and thoroughly within the target workspace, verify your work, and return a concise tactical summary of what you built, changed, and verified."""


class AgyBuilder:
    """Milestone 3: Official `google-antigravity` Python SDK background co-builder.
    Runs 100% ToS-compliantly using the user's `GEMINI_API_KEY` (AI Studio Prepay / Ultra monthly developer credits).
    Streams live tool executions and thoughts directly into Tandem's Hacker Control Deck terminal
    while Gemini Live stays responsive to voice commands (`NON_BLOCKING`)."""

    def __init__(self, config: TandemConfig, bridge: BridgeClient) -> None:
        self.config = config
        self.bridge = bridge
        self._active_responses: set[Any] = set()

    def cancel_all(self) -> None:
        """Triggered on Double-ESC emergency kill-switch to halt background SDK jobs too."""
        for resp in list(self._active_responses):
            try:
                resp.cancel()
            except Exception:
                pass
        self._active_responses.clear()

    async def execute_task(self, task_prompt: str, workspace_dir: str = "") -> dict[str, Any]:
        if not self.config.api_key:
            return {
                "success": False,
                "error": "GEMINI_API_KEY is required to run the Google Antigravity Python SDK builder.",
            }

        target_ws = str(Path(workspace_dir or self.config.default_workspace).expanduser().resolve())
        Path(target_ws).mkdir(parents=True, exist_ok=True)

        # Expose custom desktop HUD notification tool directly inside the Antigravity SDK agent!
        async def notify_hud(status_text: str) -> str:
            """Display a live build milestone update on Tandem's macOS Hacker HUD."""
            await self.bridge.call("append_log", {"category": "AGY", "message": status_text})
            await self.bridge.call(
                "show_subtitle",
                {"speaker": "AGY", "text": status_text[:260], "duration": 4.0},
            )
            return "HUD updated."

        caps = CapabilitiesConfig(
            enable_subagents=True,
            enabled_tools=[
                BuiltinTools.LIST_DIR,
                BuiltinTools.SEARCH_DIR,
                BuiltinTools.FIND_FILE,
                BuiltinTools.VIEW_FILE,
                BuiltinTools.CREATE_FILE,
                BuiltinTools.EDIT_FILE,
                BuiltinTools.RUN_COMMAND,
                BuiltinTools.SEARCH_WEB,
                BuiltinTools.READ_URL_CONTENT,
                BuiltinTools.INVOKE_SUBAGENT,
                BuiltinTools.FINISH,
            ],
        )

        agent_kwargs: dict[str, Any] = {
            "system_instructions": BUILDER_SYSTEM_PROMPT,
            "capabilities": caps,
            "tools": [notify_hud],
            "workspaces": [target_ws],
            "api_key": self.config.api_key,
        }
        if self.config.builder_model:
            agent_kwargs["model"] = self.config.builder_model

        agent_cfg = LocalAgentConfig(**agent_kwargs)

        await self.bridge.call(
            "append_log",
            {"category": "AGY", "message": f"Starting Antigravity SDK Agent in {target_ws}"},
        )

        final_chunks: list[str] = []
        tools_used: list[str] = []

        async with Agent(agent_cfg) as agent:
            response = await agent.chat(task_prompt)
            self._active_responses.add(response)

            async def _watch_tool_calls() -> None:
                try:
                    async for call in response.tool_calls:
                        t_name = getattr(call, "name", "tool")
                        tools_used.append(t_name)
                        await self.bridge.call(
                            "append_log",
                            {"category": "AGY", "message": f"Tool -> {t_name}"},
                        )
                except Exception:
                    pass

            tool_watcher = asyncio.create_task(_watch_tool_calls())
            try:
                async for token in response:
                    final_chunks.append(str(token))
            finally:
                self._active_responses.discard(response)
                tool_watcher.cancel()

        summary = "".join(final_chunks).strip()
        await self.bridge.call(
            "append_log",
            {"category": "AGY", "message": f"Completed task ({len(tools_used)} tools): {summary[:180]}"},
        )
        return {
            "success": True,
            "workspace": target_ws,
            "tools_executed": tools_used,
            "summary": summary[:3000],
        }
