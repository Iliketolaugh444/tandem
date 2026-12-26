from __future__ import annotations

import asyncio
import base64
import io
import json
import time
import urllib.parse
import uuid
from typing import Any

from google import genai
from google.genai import types
from PIL import Image, ImageDraw

from .bridge_client import BridgeClient
from .config import TandemConfig
from .fast_router import FastReflexRouter
from .memory_vault import MemoryVault
from .model_providers import ModelProviderHarness, detect_provider_from_api_key
from .web_lookup import lookup_youtube_videos, search_web_zero_quota


NAVIGATOR_MODEL_PRIORITY = [
    "gemini-4-helium",
    "gemini-4-hydrogen",
    "gemini-3.8-flash",
]

PAID_TIER_UPGRADE_MODELS = [
    "gemini-4-carbon",
    "gemini-4-neon",
]


NAVIGATOR_SYSTEM_PROMPT = """You are TANDEM NAVIGATOR, an autonomous human-level macOS & web computer-use planner.
Unlike a 1-turn voice assistant, you execute a closed-loop OBSERVE -> THINK -> ACT -> VERIFY cycle until the user's complex goal is VISUALLY VERIFIED complete on screen across ANY macOS application.

HOW TO OPERATE ANY MACOS APP LIKE A HUMAN:
1. You receive:
   - A live 1600px desktop screenshot stamped with Set-of-Marks badges (`B1`, `L4`, `C2`, `T1`),
   - The structured Accessibility element list (`0..999` coordinates),
   - The live **5-State Desktop Window Inventory** (`VISIBLE`, `MINIMIZED_IN_DOCK`, `HIDDEN_CMD_H`, `RUNNING_NO_WINDOWS`),
   - The active application's top-level **macOS Menu Bar** (`File`, `Edit`, `View`, `Window`, `Add`, `Render`, etc.).
2. ZERO-MISS CLICKING & BROWSER MCP PRECISION (FASTEST):
   - Whenever you want to click ANY button, link, tab, or field with visible text (such as `"Follow"`, `"Reply"`, `"Subscribe"`, `"Home"`, `"Profile"`), PREFER `action: "click_by_text"` with `target_text: "Follow"` and optional `near_text: "@alex_dev"`! It searches 14,000 live DOM/AX nodes and clicks the exact mathematical hitbox center in <35ms with 0-pixel error!
   - Or use `click_element` (`element_id`) when a badge (`B1`, `L4`, `W3`) is stamped directly on your target.
   - If a target app says `MINIMIZED_IN_DOCK` or `RUNNING_NO_WINDOWS` (running in Dock with 0 windows!), call `action: "manage_window"` with `window_action: "open_or_focus"` first!
   - To close a single browser tab without closing the whole browser, use `action: "manage_window"`, `window_action: "close_tab"`.
3. FULL HUMAN MOUSE, MENU & CANVAS CONTROL (ANY CREATIVE, 3D, PRO, OR WEB APP):
   - Prefer `click_element` (`element_id`) when a badge exists on your target.
   - For canvas apps, 3D viewports (like Blender), image/video editors, sliders, or unlabelled icons:
     * `click_point`: supports `button` (`"left"`, `"right"`, `"middle"`), `clicks` (`1` or `2`), and `modifiers` (`["shift"]`, `["cmd"]`, `["alt"]`).
     * `drag_mouse`: smoothly drags from `(from_x, from_y)` to `(to_x, to_y)`! Use `button: "left"` for sliders, drag-and-drop, canvas strokes, or box-select; use `button: "middle"` to orbit 3D viewports; use `button: "middle"` with `modifiers: ["shift"]` to pan 3D viewports!
     * `hover_mouse`: moves cursor to `(x, y)` to reveal dropdowns or tooltips.
     * `trigger_menu`: clicks any macOS menu-bar command directly (e.g. `menu_path: "File > New Window"`, `"Render > Render Image"`, `"Window > Zoom"`).
4. INSTALLING & RUNNING SOFTWARE:
   - You have full user-authorized permission to install free/requested apps via `action: "install_app"` (`query: "blender"`, etc.) or run safe terminal commands via `action: "run_shell"`.
5. Never declare `"done"` until the current screenshot VISUALLY PROVES the final goal state is on screen!

OUTPUT FORMAT (STRICT JSON OBJECT ONLY):
Return ONLY a single JSON object matching this schema:
{
  "thought": "1 short sentence explaining what you see on the current screen and the exact next step.",
  "action": "click_by_text" | "open_url" | "youtube_lookup" | "web_search" | "manage_window" | "trigger_menu" | "click_element" | "click_point" | "drag_mouse" | "hover_mouse" | "type_or_hotkey" | "scroll" | "find_file" | "install_app" | "run_shell" | "wait" | "done" | "fail",
  "target_text": "exact visible button/link text to click (for click_by_text, e.g. 'Follow' or 'Reply')",
  "near_text": "optional nearby anchor text on screen to disambiguate duplicates (for click_by_text, e.g. '@alex_dev')",
  "url": "https://... (for open_url)",
  "app_name": "target app name (for manage_window / trigger_menu / type_or_hotkey)",
  "window_action": "open_or_focus | restore | new_window | minimize | maximize | close_tab | reopen_closed_tab | close_window | quit",
  "menu_path": "Menu > Submenu > Item (for trigger_menu)",
  "element_id": "B1 / L4 / C2 / T1 (for click_element)",
  "x": 500,
  "y": 500,
  "from_x": 400,
  "from_y": 500,
  "to_x": 620,
  "to_y": 440,
  "button": "left | right | middle",
  "clicks": 1,
  "modifiers": ["shift"],
  "text": "text to type (for type_or_hotkey)",
  "hotkey": "cmd+l / shift+a / return / etc. (for type_or_hotkey)",
  "direction": "down" | "up" | "left" | "right",
  "query": "search query, app name, or channel name (for youtube_lookup / web_search / find_file / install_app)",
  "within_folder": "optional parent folder (for find_file)",
  "shell_command": "zsh command (for run_shell)",
  "summary": "Final factual result for the user once visually verified (for done/fail)"
}
"""


class AutonomousNavigator:
    """Closed-loop multi-step Set-of-Marks visual & Accessibility navigator.
    Pairs `gemini-4-live` (instant voice front-end) with `gemini-4-hydrogen` (or `gemini-4-carbon` on Paid Tier)
    so complex multi-step browser and cross-app workflows run autonomously step-by-step with visual verification."""

    def __init__(self, config: TandemConfig, bridge: BridgeClient, router: FastReflexRouter, task_engine: Any = None) -> None:
        self.config = config
        self.bridge = bridge
        self.router = router
        self.task_engine = task_engine
        self.memory = MemoryVault()
        self.provider_harness = ModelProviderHarness(primary_gemini_key=self.config.api_key)
        self._client: genai.Client | None = None
        self._resolved_planner_model: str = ""
        self._cancel_requested: bool = False
        self._steering_notes: list[str] = []
        self._is_running: bool = False

    @property
    def is_running(self) -> bool:
        return self._is_running

    def cancel(self) -> None:
        self._cancel_requested = True

    def add_steering_note(self, note: str) -> None:
        if note.strip():
            self._steering_notes.append(note.strip())

    def _ensure_client(self) -> genai.Client:
        if self._client is None:
            self._client = genai.Client(
                api_key=self.config.api_key,
                http_options={"api_version": "v1beta"},
            )
        return self._client

    async def _pick_working_planner_model(self) -> str:
        if self._resolved_planner_model:
            return self._resolved_planner_model

        if self.config.builder_model:
            self._resolved_planner_model = self.config.builder_model
            return self._resolved_planner_model

        client = self._ensure_client()
        # Probe frontier Paid-Tier models with a tight 2.2s timeout (avoids 35s SDK 429 retry stalls on Free Tier)
        for frontier in PAID_TIER_UPGRADE_MODELS:
            try:
                await asyncio.wait_for(
                    client.aio.models.generate_content(
                        model=frontier,
                        contents="OK",
                        config=types.GenerateContentConfig(max_output_tokens=4),
                    ),
                    timeout=2.2,
                )
                self._resolved_planner_model = frontier
                await self.bridge.call(
                    "append_log",
                    {"category": "AGY", "message": f"Navigator Planner locked onto Frontier [{frontier}]."},
                )
                return frontier
            except Exception:
                continue

        for candidate in NAVIGATOR_MODEL_PRIORITY:
            try:
                await asyncio.wait_for(
                    client.aio.models.generate_content(
                        model=candidate,
                        contents="OK",
                        config=types.GenerateContentConfig(max_output_tokens=4),
                    ),
                    timeout=4.0,
                )
                self._resolved_planner_model = candidate
                await self.bridge.call("set_modes", {"navigator_model": candidate})
                await self.bridge.call(
                    "append_log",
                    {"category": "AGY", "message": f"Navigator Planner locked onto [{candidate}]."},
                )
                return candidate
            except Exception:
                continue

        self._resolved_planner_model = "gemini-4-helium"
        return self._resolved_planner_model

    async def _capture_som_observation(self, app_hint: str = "") -> tuple[bytes | None, str, dict[str, dict[str, Any]]]:
        """Captures a fast 1280px desktop screenshot + deduplicated Accessibility UI tree + 5-State Window Map + Active Menu Bar,
        and stamps crisp Set-of-Marks `[ID]` visual tags onto the image for low-latency, 0-desync planning."""
        frame_task = asyncio.create_task(
            self.bridge.call(
                "capture_frame",
                {"force": True, "max_dimension": 1280, "jpeg_quality": 0.72},
            )
        )
        tree_task = asyncio.create_task(
            self.bridge.call("inspect_ui_tree", {"app_name": app_hint, "max_nodes": 95})
        )
        frame, tree = await asyncio.gather(frame_task, tree_task)

        # Optional 5-state window & menu bar enrichment when connected to live Swift host
        win_block = ""
        menu_block = ""
        if type(self.bridge).__name__ == "BridgeClient":
            try:
                wins_res, menus_res = await asyncio.gather(
                    self.bridge.call("list_windows", {}),
                    self.bridge.call("list_menus", {"app_name": app_hint, "max_items": 16}),
                )
                w_lines = []
                for a in (wins_res.get("apps") or [])[:12]:
                    front_tag = " [FRONTMOST]" if a.get("is_frontmost") else ""
                    titles = ", ".join((a.get("window_titles") or [])[:2])
                    t_part = f" — \"{titles[:70]}\"" if titles else ""
                    w_lines.append(
                        f"- {a.get('app_name')}: {a.get('state')} "
                        f"(visible={a.get('visible_window_count')}, minimized={a.get('minimized_window_count')}){front_tag}{t_part}"
                    )
                if w_lines:
                    win_block = "LIVE 5-STATE DESKTOP WINDOWS:\n" + "\n".join(w_lines) + "\n\n"
                menus = menus_res.get("menus") or []
                if menus:
                    m_names = [f"{m.get('menu')} ({len(m.get('items') or [])})" for m in menus[:12]]
                    menu_block = f"ACTIVE APP MENU BAR ({menus_res.get('app_name', '')}): " + " | ".join(m_names) + "\n\n"
            except Exception:
                pass

        elements_list = tree.get("elements") or []
        elem_lookup: dict[str, dict[str, Any]] = {}
        ui_lines: list[str] = []

        for el in elements_list:
            eid = str(el.get("id", ""))
            if not eid:
                continue
            elem_lookup[eid.upper()] = el
            title = (str(el.get("title", "")) or str(el.get("value", ""))).strip()
            role = str(el.get("role", ""))
            nx, ny = int(el.get("norm_x", 500)), int(el.get("norm_y", 500))
            ui_lines.append(f"[{eid}] {role}: \"{title}\" @(x={nx}, y={ny})")

        b64 = frame.get("jpeg_base64")
        if not b64:
            return None, "\n".join(ui_lines), elem_lookup

        raw_jpeg = base64.b64decode(b64)
        try:
            img = Image.open(io.BytesIO(raw_jpeg)).convert("RGB")
            draw = ImageDraw.Draw(img)
            iw, ih = img.size
            sw = max(1, int(frame.get("screen_width") or iw))
            sh = max(1, int(frame.get("screen_height") or ih))
            sx = iw / float(sw)
            sy = ih / float(sh)

            # Stamp Set-of-Marks boxes & ID tags onto actionable UI elements so the vision planner sees exact targets!
            for el in elements_list[:75]:
                eid = str(el.get("id", ""))
                ex = int(float(el.get("x", 0)) * sx)
                ey = int(float(el.get("y", 0)) * sy)
                ew = max(8, int(float(el.get("width", 16)) * sx))
                eh = max(8, int(float(el.get("height", 16)) * sy))
                if ex < 0 or ey < 0 or ex >= iw or ey >= ih:
                    continue

                draw.rectangle([ex, ey, min(iw - 1, ex + ew), min(ih - 1, ey + eh)], outline=(0, 255, 157), width=2)
                tag_w = max(24, len(eid) * 8 + 8)
                tag_y = max(0, ey - 15)
                draw.rectangle([ex, tag_y, min(iw - 1, ex + tag_w), tag_y + 15], fill=(8, 10, 18), outline=(173, 88, 252), width=1)
                draw.text((ex + 4, tag_y + 2), eid, fill=(0, 255, 157))

            out_buf = io.BytesIO()
            img.save(out_buf, format="JPEG", quality=80)
            annotated_jpeg = out_buf.getvalue()
        except Exception:
            annotated_jpeg = raw_jpeg

        ui_summary = (
            win_block
            + menu_block
            + ("\n".join(ui_lines) if ui_lines else "(No Accessibility nodes indexed; rely on visual coordinates 0..999)")
        )
        return annotated_jpeg, ui_summary, elem_lookup

    async def execute_goal(self, goal: str, max_steps: int = 10) -> dict[str, Any]:
        if not self.config.api_key:
            return {"success": False, "error": "GEMINI_API_KEY not configured."}

        self._is_running = True
        self._cancel_requested = False
        self._steering_notes.clear()

        client = self._ensure_client()
        planner_model = await self._pick_working_planner_model()

        tid = ""
        if self.task_engine is not None:
            tid = await self.task_engine.begin_task(f"Navigator: {goal[:44]}", total_steps=max_steps)

        await self.bridge.call(
            "set_modes",
            {"brain_status": "building", "builder_task": f"NAV // {goal[:64]}"},
        )
        await self.bridge.call(
            "append_log",
            {"category": "AGY", "message": f"Autonomous Navigator [{planner_model}] starting goal: {goal}"},
        )

        history_log: list[str] = []
        last_action_sig: str = ""
        desync_alert: str = ""

        try:
            for step_num in range(1, max_steps + 1):
                if self._cancel_requested or self.router.aborted:
                    if tid and self.task_engine is not None:
                        await self.task_engine.finish_task(tid, "Navigator halted by user.")
                    return {
                        "success": False,
                        "steps_taken": step_num - 1,
                        "summary": "Goal halted by user override.",
                        "history": history_log,
                    }

                if tid and self.task_engine is not None:
                    await self.task_engine.update_task(tid, step_num, f"Observing screen (step {step_num}/{max_steps})...")

                target_hint = self.router.workspace.pinned_app
                annotated_jpeg, ui_map, elem_lookup = await self._capture_som_observation(app_hint=target_hint)

                steering_block = ""
                if self._steering_notes:
                    joined_notes = " | ".join(self._steering_notes)
                    self._steering_notes.clear()
                    steering_block = f"\nLIVE USER STEERING UPDATE (HIGHEST PRIORITY): {joined_notes}\n"
                    history_log.append(f"User steered: {joined_notes}")

                nonce = f"{int(time.time() * 1000)}-{uuid.uuid4().hex[:6]}"
                prev_steps_text = "\n".join(history_log[-6:]) if history_log else "(None yet — Step 1)"
                mem_context = self.memory.format_for_prompt() + "\n" + self.router.workspace.format_for_prompt()
                prompt_text = (
                    f"[STEP_SYNC_NONCE: {nonce} // STEP {step_num}/{max_steps}]\n"
                    f"{mem_context}\n\n"
                    f"USER GOAL: {goal}\n"
                    f"CURRENT STEP: {step_num} of {max_steps}\n"
                    f"{steering_block}"
                    f"{desync_alert}"
                    f"PREVIOUS STEPS TAKEN:\n{prev_steps_text}\n\n"
                    f"INDEXED ACCESSIBILITY ELEMENTS ON CURRENT SCREEN:\n{ui_map}\n\n"
                    f"Inspect the attached Set-of-Marks screenshot carefully and output the single JSON object for the next action."
                )

                contents: list[Any] = []
                if annotated_jpeg:
                    contents.append(types.Part.from_bytes(data=annotated_jpeg, mime_type="image/jpeg"))
                contents.append(prompt_text)

                # Fast 6.5s timeout + multi-provider BYOK failover so planner calls NEVER hang 14s+ or replay cached plans!
                plan: dict[str, Any] | None = None
                last_api_err: Exception | None = None
                sec_provider = self.provider_harness.active_secondary_provider()

                if sec_provider is not None and detect_provider_from_api_key(self.config.api_key) != "gemini":
                    prov, p_key, p_model = sec_provider
                    r = await self.provider_harness.generate_json(
                        provider=prov,
                        api_key=p_key,
                        model=p_model,
                        prompt=prompt_text,
                        system_instruction=NAVIGATOR_SYSTEM_PROMPT,
                        image_jpeg=annotated_jpeg,
                        temperature=0.15,
                        timeout=7.0,
                    )
                    plan = r.parsed_json
                    planner_model = f"{prov}:{p_model}"
                else:
                    alt_model = "gemini-4-helium" if planner_model != "gemini-4-helium" else "gemini-4-hydrogen"
                    for attempt_idx, (try_model, delay_s) in enumerate(
                        ((planner_model, 0.0), (alt_model, 0.20)),
                        start=1,
                    ):
                        if delay_s > 0:
                            if tid and self.task_engine is not None:
                                await self.task_engine.update_task(tid, step_num, f"Planner retry ({attempt_idx}/2) on {try_model}...")
                            await asyncio.sleep(delay_s)
                        try:
                            resp = await asyncio.wait_for(
                                client.aio.models.generate_content(
                                    model=try_model,
                                    contents=contents,
                                    config=types.GenerateContentConfig(
                                        system_instruction=NAVIGATOR_SYSTEM_PROMPT,
                                        response_mime_type="application/json",
                                        temperature=0.18 if attempt_idx == 1 else 0.28,
                                    ),
                                ),
                                timeout=4.2,
                            )
                            raw_json = (resp.text or "{}").strip()
                            try:
                                plan = json.loads(raw_json)
                            except Exception:
                                cleaned = raw_json.strip("`").removeprefix("json").strip()
                                plan = json.loads(cleaned)
                            break
                        except Exception as step_err:
                            last_api_err = step_err
                            err_desc = f"{type(step_err).__name__}: {step_err}".strip(": ")
                            await self.bridge.call(
                                "append_log",
                                {"category": "AGY", "message": f"Step {step_num} attempt {attempt_idx}/2 ({try_model}): {err_desc[:76]}"},
                            )

                    # Automatic $0 Local M4 Ollama (or configured secondary BYOK) Failover whenever cloud endpoints return 429/timeout!
                    if plan is None and sec_provider is not None:
                        prov, p_key, p_model = sec_provider
                        try:
                            await self.bridge.call(
                                "append_log",
                                {"category": "AGY", "message": f"Cloud quota/timeout -> failing over to local/secondary brain [{prov}:{p_model}]..."},
                            )
                            r = await self.provider_harness.generate_json(
                                provider=prov,
                                api_key=p_key,
                                model=p_model,
                                prompt=prompt_text,
                                system_instruction=NAVIGATOR_SYSTEM_PROMPT,
                                image_jpeg=annotated_jpeg,
                                temperature=0.15,
                                timeout=22.0 if prov == "ollama" else 7.0,
                            )
                            plan = r.parsed_json
                            planner_model = f"{prov}:{p_model}"
                        except Exception as sec_err:
                            last_api_err = sec_err

                if plan is None:
                    err_label = f"{type(last_api_err).__name__}: {last_api_err}".strip(": ")
                    raise RuntimeError(f"Planner timed out / busy after retries ({err_label})")

                thought = str(plan.get("thought", ""))
                action = str(plan.get("action", "fail")).lower().strip()
                cur_sig = (
                    f"{action}:{plan.get('target_text','')}:{plan.get('element_id','')}:"
                    f"{plan.get('x','')}:{plan.get('y','')}:{plan.get('text','')}:{plan.get('hotkey','')}"
                )

                if tid and self.task_engine is not None:
                    await self.task_engine.update_task(tid, step_num, f"[{action}] {thought[:64]}")

                await self.bridge.call(
                    "append_log",
                    {"category": "AGY", "message": f"Step {step_num}/{max_steps} [{action}]: {thought}"},
                )
                await self.bridge.call(
                    "show_subtitle",
                    {"speaker": f"NAV {step_num}/{max_steps}", "text": thought[:220], "duration": 3.5},
                )

                if action == "done":
                    summary = str(plan.get("summary") or thought or "Goal completed and verified on screen.")
                    if tid and self.task_engine is not None:
                        await self.task_engine.finish_task(tid, summary)
                    await self.bridge.call(
                        "append_log",
                        {"category": "AGY", "message": f"Navigator Verified DONE: {summary}"},
                    )
                    return {
                        "success": True,
                        "steps_taken": step_num,
                        "planner_model": planner_model,
                        "summary": summary,
                        "history": history_log,
                    }

                if action == "fail":
                    reason = str(plan.get("summary") or thought or "Could not complete goal.")
                    if tid and self.task_engine is not None:
                        await self.task_engine.finish_task(tid, f"Stopped: {reason}")
                    return {
                        "success": False,
                        "steps_taken": step_num,
                        "planner_model": planner_model,
                        "summary": reason,
                        "history": history_log,
                    }

                step_outcome = await self._execute_planned_step(plan, elem_lookup)
                history_log.append(f"Step {step_num}: {action} ({thought}) -> {step_outcome}")

                # Closed-Loop Desync & Stale-Action Loop Guard:
                if cur_sig == last_action_sig or "verified_screen_change=False" in step_outcome or "ok=False" in step_outcome:
                    desync_alert = (
                        f"\n⚠️ LOCAL-CLOUD SYNC ALERT: Previous action `{cur_sig}` resulted in `{step_outcome}` "
                        "and did NOT advance the UI. DO NOT repeat that exact same action/coordinate — pick a different "
                        "strategy (`click_by_text` with a different label, `scroll`, `open_url`, or `manage_window`)!\n"
                    )
                else:
                    desync_alert = ""
                last_action_sig = cur_sig

                # Snappy adaptive settle so local execution and next observation stay tightly locked
                settle = 1.6 if action == "open_url" else 0.55
                await asyncio.sleep(settle)

            if tid and self.task_engine is not None:
                await self.task_engine.finish_task(tid, f"Reached {max_steps}-step budget.")
            return {
                "success": False,
                "steps_taken": max_steps,
                "planner_model": planner_model,
                "summary": f"Reached {max_steps}-step budget; last state: {history_log[-1] if history_log else 'unknown'}",
                "history": history_log,
            }
        except Exception as exc:
            if tid and self.task_engine is not None:
                await self.task_engine.finish_task(tid, f"Error: {str(exc)[:64]}")
            await self.bridge.call("append_log", {"category": "SHLD", "message": f"Navigator error: {exc}"})
            return {"success": False, "error": str(exc), "history": history_log}
        finally:
            self._is_running = False
            await self.bridge.call("set_modes", {"builder_task": ""})

    async def _execute_planned_step(
        self,
        plan: dict[str, Any],
        elem_lookup: dict[str, dict[str, Any]],
    ) -> str:
        action = str(plan.get("action", "")).lower().strip()

        if action == "open_url":
            url = str(plan.get("url", "")).strip()
            if not url:
                return "Missing url"
            if not url.startswith(("http://", "https://")):
                url = "https://" + url
            proc = await asyncio.create_subprocess_exec("/usr/bin/open", url)
            await proc.communicate()
            return f"Opened URL {url}"

        if action == "click_by_text":
            tt = str(plan.get("target_text") or plan.get("query") or "").strip()
            nt = str(plan.get("near_text", "")).strip()
            ap = str(plan.get("app_name", "")).strip()
            res = await self.router.click_element_by_text(target_text=tt, near_text=nt, app_name=ap)
            chg = res.get("verified_screen_change")
            chg_tag = f" verified_screen_change={chg}" if chg is not None else ""
            return f"click_by_text('{tt}', near='{nt}') -> ok={res.get('success')}{chg_tag} {res.get('message') or res.get('error')}"

        if action == "youtube_lookup":
            q = str(plan.get("query", "")).strip()
            yt = await lookup_youtube_videos(q, mode="channel_most_viewed", include_shorts=True, open_top_in_browser=True)
            top = (yt.get("top_videos") or [{}])[0]
            return f"Opened #1 video '{top.get('title')}' ({top.get('views_text')}) at {top.get('url')}"

        if action == "web_search":
            q = str(plan.get("query", "")).strip()
            ws = await search_web_zero_quota(q, open_top_in_browser=True)
            top = (ws.get("results") or [{}])[0]
            return f"Searched '{q}' -> opened '{top.get('title')}' ({top.get('url')})"

        if action == "click_element":
            eid = str(plan.get("element_id", "")).strip().upper().strip("[]")
            el = elem_lookup.get(eid)
            if el is not None:
                # Draw cyber-violet target highlight around exact element
                await self.bridge.call(
                    "draw_hud",
                    {
                        "id": f"nav-{uuid.uuid4().hex[:6]}",
                        "kind": "box",
                        "x": float(el.get("x", 0)),
                        "y": float(el.get("y", 0)),
                        "width": float(el.get("width", 40)),
                        "height": float(el.get("height", 28)),
                        "label": f"NAV -> {eid} {str(el.get('title', ''))[:24]}",
                        "color": "violet",
                        "normalized": False,
                        "ttl": 2.0,
                    },
                )
                # Try zero-focus AXPress first; for Chrome web elements where AXPress occasionally no-ops,
                # click exact element center coordinates in Full Takeover or fallback!
                if self.router.control_mode == "split":
                    ax_res = await self.router.click_ui_element(eid, element_label_hint=str(el.get("title", "")))
                    if ax_res.get("success"):
                        return f"AX-pressed {eid} ('{el.get('title', '')}')"
                nx = float(el.get("norm_x", 500))
                ny = float(el.get("norm_y", 500))
                c_res = await self.router.click_screen_point(nx, ny, label=f"{eid} {str(el.get('title', ''))[:24]}")
                return f"Clicked exact center of {eid} at ({int(nx)},{int(ny)}): {c_res.get('message', '')}"
            return f"Element {eid} not in current UI map; pick a visible ID or use click_point."

        if action == "click_point":
            x = float(plan.get("x", 500))
            y = float(plan.get("y", 500))
            btn = str(plan.get("button", "left"))
            clicks = int(plan.get("clicks", 1))
            mods = plan.get("modifiers") if isinstance(plan.get("modifiers"), list) else None
            res = await self.router.click_screen_point(x, y, button=btn, clicks=clicks, modifiers=mods, label="NAV TARGET")
            return f"Clicked point ({int(x)},{int(y)}) [{btn} x{clicks}]: {res.get('message', '')}"

        if action == "drag_mouse":
            fx = float(plan.get("from_x", plan.get("x", 400)))
            fy = float(plan.get("from_y", plan.get("y", 400)))
            tx = float(plan.get("to_x", 600))
            ty = float(plan.get("to_y", 400))
            btn = str(plan.get("button", "left"))
            mods = plan.get("modifiers") if isinstance(plan.get("modifiers"), list) else None
            res = await self.router.drag_mouse_on_screen(fx, fy, tx, ty, button=btn, modifiers=mods, label="NAV DRAG")
            return f"Dragged [{btn}] ({int(fx)},{int(fy)})->({int(tx)},{int(ty)}): {res.get('message', '')}"

        if action == "hover_mouse":
            x = float(plan.get("x", 500))
            y = float(plan.get("y", 500))
            await self.router.hover_mouse_on_screen(x, y, label="NAV HOVER")
            return f"Hovered at ({int(x)},{int(y)})"

        if action == "manage_window":
            app = str(plan.get("app_name", "Finder"))
            wact = str(plan.get("window_action", "open_or_focus"))
            res = await self.router.manage_app_window(app_name=app, action=wact)
            return f"Window '{app}' [{wact}] -> state={res.get('state')} msg={res.get('output')}"

        if action == "trigger_menu":
            app = str(plan.get("app_name", ""))
            mpath = str(plan.get("menu_path", ""))
            res = await self.router.trigger_app_menu(menu_path=mpath, app_name=app)
            return f"Menu '{mpath}' in '{app or 'Frontmost'}' -> {res.get('message') or res.get('error')}"

        if action == "install_app":
            pkg = str(plan.get("query") or plan.get("app_name") or "")
            res = await self.router.install_or_manage_app(action="install", app_or_package=pkg, launch_after_install=True)
            return f"Install '{pkg}' -> {res.get('message') or res.get('error')}"

        if action == "run_shell":
            cmd = str(plan.get("shell_command", ""))
            res = await self.router.run_macos_automation(shell_command=cmd)
            sh = res.get("shell") or {}
            return f"Shell rc={sh.get('returncode')}: {str(sh.get('stdout') or sh.get('stderr') or res.get('error'))[:220]}"

        if action == "type_or_hotkey":
            txt = str(plan.get("text", ""))
            hk = str(plan.get("hotkey", ""))
            app = str(plan.get("app_name", ""))
            res = await self.router.type_or_hotkey(text=txt, hotkey=hk, app_name=app)
            return str(res.get("summary", "Sent input"))

        if action == "scroll":
            direction = str(plan.get("direction", "down"))
            await self.router.scroll_screen(direction=direction, amount=460)
            return f"Scrolled {direction}"

        if action == "find_file":
            q = str(plan.get("query", ""))
            wf = str(plan.get("within_folder", ""))
            res = await self.router.find_and_open_on_mac(query=q, within_folder=wf, action="open")
            return f"Finder search '{q}': opened={res.get('opened_path')} matches={len(res.get('top_matches', []))}"

        if action == "wait":
            await asyncio.sleep(1.5)
            return "Waited 1.5s for UI load"

        return f"Unhandled action '{action}'"
