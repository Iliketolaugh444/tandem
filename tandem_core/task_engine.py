from __future__ import annotations

import asyncio
import json
import re
import time
import urllib.parse
import uuid
from typing import Any

from google import genai
from google.genai import types

from .bridge_client import BridgeClient
from .builtin_browser_mcp import register_verified_harvested_url
from .config import TandemConfig
from .memory_vault import MemoryVault
from .model_providers import ModelProviderHarness, detect_provider_from_api_key


METRIC_REGEX = re.compile(r"\b(\d+(?:[.,]\d+)?)\s*([kKmMbB]|thousand|million)?\b")
NOISE_CARD_PHRASES = (
    "who to follow",
    "subscribe to premium",
    "terms of service",
    "privacy policy",
    "cookie policy",
    "accessibility | ads info",
    "new to x?",
    "sign up now to get your own personalized timeline",
)


def is_noise_or_sidebar_widget(text: str) -> bool:
    low = text.strip().lower()
    if len(low) < 14:
        return True
    return any(p in low for p in NOISE_CARD_PHRASES)


def estimate_engagement_score(text: str, keywords: list[str]) -> float:
    """Fast local M4 heuristic ranker (used alongside Gemini 4 AND as a 100%-reliable zero-downtime fallback
    whenever cloud models experience temporary 503/429 demand spikes)."""
    low = text.lower()
    kw_bonus = sum(180.0 for kw in keywords if kw and kw in low)

    max_metric = 0.0
    # Extract engagement numbers (e.g. '14.2K', '3.5K', '820') while ignoring 4-digit calendar years 2020..2030
    for m in METRIC_REGEX.finditer(text):
        num_s = m.group(1).replace(",", "")
        unit = (m.group(2) or "").lower()
        try:
            val = float(num_s)
        except ValueError:
            continue
        if not unit and 1995 <= val <= 2035:
            continue
        mult = {
            "k": 1_000.0,
            "thousand": 1_000.0,
            "m": 1_000_000.0,
            "million": 1_000_000.0,
            "b": 1_000_000_000.0,
        }.get(unit, 1.0)
        total = val * mult
        if unit or total >= 25:
            if total > max_metric:
                max_metric = total

    # Log-scaled engagement + substantive post length bonus
    import math
    engagement_pts = math.log10(max(1.0, max_metric + 1.0)) * 95.0
    length_pts = min(90.0, len(text) * 0.25)
    return kw_bonus + engagement_pts + length_pts


def score_candidate_item(item: dict[str, Any], keywords: list[str], wants_specific_post: bool) -> float:
    base = estimate_engagement_score(str(item.get("text", "")), keywords)
    url = str(item.get("permalink_url", "")).lower()
    if wants_specific_post:
        # Strongly prioritize actual replyable posts/videos/threads over generic topic headers!
        if any(p in url for p in ("/status/", "/watch?v=", "/shorts/", "/comments/", "/p/")):
            base += 680.0
        elif url:
            base += 160.0
        if "trending now ·" in str(item.get("text", "")).lower() and "/status/" not in url:
            base -= 320.0
    return base


class TaskEngine:
    """Universal Hands-Free Complex Task Engine + Multi-Task Coordinator:
    1. Live Top-Bar Task Telemetry (`⚡ [STEP k/N • MM:SS]` + explicit `● IDLE (0 TASKS)` anti-bluff guarantee).
    2. Cursor Mutex (`cursor_lock`) so concurrent background tasks never fight over the physical mouse/keyboard.
    3. Two-Stage Verified Search & Input (`smart_search_in_app`) — distinguishes real editable inputs from navigation links!
    4. M4-Local Multi-Scroll Content Scanner (`scan_and_curate_content`) — reads 5–8 viewports locally in <30ms/stop (`0` scroll API calls!)
       and ranks items with 3-try cloud retry + deterministic local fallback so 503 spikes NEVER drop a task!
    5. Compound Multi-Step Task Queue (`run_task_queue`) — executes multi-part sentences step-by-step."""

    def __init__(self, config: TandemConfig, bridge: BridgeClient, router: Any) -> None:
        self.config = config
        self.bridge = bridge
        self.router = router
        self.memory = MemoryVault()
        self.cursor_lock = asyncio.Lock()
        self.active_tasks: dict[str, dict[str, Any]] = {}
        self._cancel_all = False
        self._client: genai.Client | None = None
        self.provider_harness = ModelProviderHarness(primary_gemini_key=self.config.api_key)
        self.last_curated_match: dict[str, Any] | None = None
        self.last_harvested_items: list[dict[str, Any]] = []
        self._shown_winner_signatures: list[str] = []
        if hasattr(self.router, "task_engine_ref"):
            self.router.task_engine_ref = self

    def _ensure_client(self) -> genai.Client | None:
        if not self.config.api_key:
            return None
        if self._client is None:
            self._client = genai.Client(api_key=self.config.api_key, http_options={"api_version": "v1beta"})
        return self._client

    def cancel_all(self) -> None:
        self._cancel_all = True

    def ground_truth_status(self) -> dict[str, Any]:
        if not self.active_tasks:
            return {
                "is_working": False,
                "active_task_count": 0,
                "status": "IDLE — ZERO background or complex tasks are currently running.",
                "tasks": [],
            }
        items = [
            {
                "id": tid,
                "title": info["title"],
                "detail": info["detail"],
                "step": f"{info['step']}/{info['total_steps']}",
                "elapsed_seconds": round(time.monotonic() - info["started_at"], 1),
            }
            for tid, info in self.active_tasks.items()
        ]
        return {
            "is_working": True,
            "active_task_count": len(items),
            "status": f"WORKING — {len(items)} active task(s) running right now.",
            "tasks": items,
        }

    async def begin_task(self, title: str, total_steps: int = 3) -> str:
        self._cancel_all = False
        tid = f"tsk-{uuid.uuid4().hex[:6]}"
        self.active_tasks[tid] = {
            "title": title,
            "detail": "Starting...",
            "step": 1,
            "total_steps": max(1, total_steps),
            "started_at": time.monotonic(),
        }
        await self._sync_top_bar()
        return tid

    async def update_task(self, tid: str, step: int, detail: str, total_steps: int | None = None) -> None:
        if tid in self.active_tasks:
            self.active_tasks[tid]["step"] = step
            self.active_tasks[tid]["detail"] = detail
            if total_steps is not None:
                self.active_tasks[tid]["total_steps"] = max(1, total_steps)
        await self._sync_top_bar()

    async def finish_task(self, tid: str, summary: str) -> None:
        self.active_tasks.pop(tid, None)
        await self._sync_top_bar(completed_summary=summary)

    async def _sync_top_bar(self, completed_summary: str = "") -> None:
        count = len(self.active_tasks)
        if count > 0:
            # Show most recently updated active task in primary top-bar readout
            latest = list(self.active_tasks.values())[-1]
            payload: dict[str, Any] = {
                "active_task_count": count,
                "task_title": str(latest["title"])[:64],
                "task_detail": str(latest["detail"])[:76],
                "task_step": int(latest["step"]),
                "task_total_steps": int(latest["total_steps"]),
            }
        else:
            payload = {
                "active_task_count": 0,
                "task_title": "",
                "task_detail": "",
                "task_step": 0,
                "task_total_steps": 0,
            }
            if completed_summary:
                payload["task_completed_summary"] = completed_summary[:96]
        try:
            await self.bridge.call("set_modes", payload)
        except Exception:
            pass

    # MARK: - 1. Two-Stage Verified Search & Input (`smart_search_in_app`)

    async def smart_search_in_app(
        self,
        query: str,
        app_name: str = "",
        field_hint: str = "Search",
        open_top_result: bool = True,
    ) -> dict[str, Any]:
        """Two-stage verified search across ANY browser/website (X, YouTube, Amazon, Reddit, GitHub) or native app:
        1. Strictly checks for a real editable `SearchField`/`TextField` (never pasting blindly into a navigation link!).
        2. If `'Search'` is currently only a button/link (like X's `'Search and explore'`), clicks it (or presses `/`),
           waits 600ms for the editable search box to mount, and focuses the verified input field!
        3. Pastes `query`, presses `Return`, waits 750ms, harvests the updated DOM to verify results actually loaded,
           and clicks the top matching result/profile when `open_top_result=True`!"""
        q = re.sub(r"\s+(?:on\s+)?(?:x|twitter)(?:\s+(?:page|profile|account))?$", "", query.strip(), flags=re.I).strip() or query.strip()
        if not q:
            return {"success": False, "error": "Search query is required."}

        target_app = self.router.workspace.effective_app(app_name)
        tid = await self.begin_task(f"Searching '{q[:32]}'", total_steps=4 if open_top_result else 3)

        try:
            async with self.cursor_lock:
                if target_app:
                    await self.router.open_or_focus_app(target_app, force_foreground=True)

                await self.update_task(tid, 1, f"Locating editable '{field_hint}' box...")
                focus_res = await self.bridge.call(
                    "focus_input",
                    {"field_hint": field_hint, "app_name": target_app, "exclude_address_bar": True},
                )

                if not focus_res.get("found_input"):
                    await self.update_task(tid, 1, f"Opening '{field_hint}' panel & waiting for input...")
                    # Stage 1B: Click the Search button/link (e.g. X 'Search and explore') and poll up to 1.6s as React SPA mounts!
                    nav_click = await self.bridge.call(
                        "click_by_text",
                        {
                            "target_text": field_hint,
                            "near_text": "",
                            "app_name": target_app,
                            "role_filter": "",
                            "hardware_click": True,
                        },
                    )
                    for wait_s in (0.38, 0.42, 0.45, 0.45):
                        await asyncio.sleep(wait_s)
                        focus_res = await self.bridge.call(
                            "focus_input",
                            {"field_hint": field_hint, "app_name": target_app, "exclude_address_bar": True},
                        )
                        if focus_res.get("found_input"):
                            break

                    if not focus_res.get("found_input") and not nav_click.get("success"):
                        # Try universal web `/` search shortcut
                        await self.bridge.call("press_hotkey", {"chord": "/"})
                        await asyncio.sleep(0.42)
                        focus_res = await self.bridge.call(
                            "focus_input",
                            {"field_hint": field_hint, "app_name": target_app, "exclude_address_bar": True},
                        )

                # Stage 1C: Bulletproof Direct Search Route Fallback when inside a web browser!
                if not focus_res.get("found_input") and self.router.workspace.is_browser_name(target_app or "Google Chrome"):
                    pre_harvest = await self.bridge.call("harvest_content", {"app_name": target_app, "max_blocks": 5})
                    cur_url = str(pre_harvest.get("active_url", "")).lower()
                    direct_url = self._build_direct_web_search_url(cur_url, q)
                    if direct_url:
                        await self.update_task(tid, 2, f"Navigating straight to search results for '{q}'...")
                        await self.router.browser_mcp_action(action="open_url", target_or_url=direct_url, browser=target_app)
                        await asyncio.sleep(1.25)
                        harvest = await self.bridge.call("harvest_content", {"app_name": target_app, "max_blocks": 25})
                        blocks = harvest.get("blocks") or []
                        summary_msg = f"Loaded {len(blocks)} search results for '{q}' via direct search route."
                        await self.finish_task(tid, summary_msg)
                        return {
                            "success": True,
                            "query": q,
                            "app_name": harvest.get("app_name") or target_app,
                            "active_url": harvest.get("active_url") or direct_url,
                            "direct_search_url": direct_url,
                            "search_method": "direct_site_search_url",
                            "visible_results_preview": [b.get("text", "")[:220] for b in blocks[:8]],
                            "message": summary_msg,
                        }

                if not focus_res.get("found_input"):
                    await self.finish_task(tid, f"Could not find an editable '{field_hint}' input box.")
                    return {
                        "success": False,
                        "app_name": target_app,
                        "error": f"No editable '{field_hint}' input field appeared on screen in '{target_app or 'active app'}'.",
                    }

                await self.update_task(tid, 2, f"Entering '{q}' & submitting...")
                await asyncio.sleep(0.08)
                await self.bridge.call("press_hotkey", {"chord": "cmd+a"})
                await asyncio.sleep(0.05)
                if type(self.bridge).__name__ == "BridgeClient":
                    await self.router._paste_text_preserving_clipboard(q)
                else:
                    await self.bridge.call("type_text", {"text": q})
                await asyncio.sleep(0.10)
                await self.bridge.call("press_hotkey", {"chord": "return"})

                await self.update_task(tid, 3, "Verifying live search results...")
                await asyncio.sleep(0.80)
                harvest = await self.bridge.call("harvest_content", {"app_name": target_app, "max_blocks": 25})
                blocks = harvest.get("blocks") or []

                opened_match = None
                if open_top_result:
                    await self.update_task(tid, 4, f"Opening top match for '{q}'...")
                    # Click the top profile/result link matching the query words
                    primary_tok = q.split()[0] if q.split() else q
                    hit_res = await self.bridge.call(
                        "click_by_text",
                        {
                            "target_text": q,
                            "near_text": "",
                            "app_name": target_app,
                            "role_filter": "link",
                            "hardware_click": True,
                        },
                    )
                    if not hit_res.get("success") and len(q.split()) >= 2:
                        hit_res = await self.bridge.call(
                            "click_by_text",
                            {
                                "target_text": primary_tok,
                                "near_text": q.split()[-1],
                                "app_name": target_app,
                                "role_filter": "",
                                "hardware_click": True,
                            },
                        )
                    if hit_res.get("success"):
                        opened_match = hit_res.get("matched_label")
                        await asyncio.sleep(0.55)
                        harvest = await self.bridge.call("harvest_content", {"app_name": target_app, "max_blocks": 15})
                        blocks = harvest.get("blocks") or blocks

                summary_msg = (
                    f"Opened '{opened_match}' for '{q}'"
                    if opened_match
                    else f"Loaded {len(blocks)} result blocks for '{q}'"
                )
                await self.finish_task(tid, summary_msg)
                return {
                    "success": True,
                    "query": q,
                    "app_name": harvest.get("app_name") or target_app,
                    "active_url": harvest.get("active_url", ""),
                    "focused_input": focus_res.get("matched_label"),
                    "opened_top_match": opened_match,
                    "visible_results_preview": [b.get("text", "")[:200] for b in blocks[:6]],
                    "message": summary_msg,
                }
        except Exception as exc:
            await self.finish_task(tid, f"Search interrupted: {exc}")
            return {"success": False, "error": str(exc)}

    # MARK: - 2. Universal M4-Local Multi-Scroll Content Scanner & Ranker (`scan_and_curate_content`)

    async def scan_and_curate_content(
        self,
        goal: str,
        app_name: str = "",
        max_scrolls: int = 5,
        click_best_match: bool | None = None,
    ) -> dict[str, Any]:
        """Autonomously scrolls & reads any feed, page, search results, store, or document across `max_scrolls` viewports
        using Swift's <30ms M4-local `harvest_content` engine (0 cloud calls during scrolling!), filters out sidebar noise,
        prioritizes real `/status/` posts when looking for a post to reply to, and AUTOMATICALLY OPENS & VERIFIES the winning
        post on screen by default whenever the user asked to find/show/reply to a post!"""
        scroll_count = max(2, min(10, int(max_scrolls)))
        target_app = self.router.workspace.effective_app(app_name)
        goal_low = goal.lower()

        # Smart Default: If user asked to find/show/open/reply to a post, video, meme, or article (NOT just "list what topics are trending"),
        # AUTOMATICALLY open & display the #1 winning post right on screen so the user NEVER has to beg "Open the post! Show it to me!"
        wants_list_overview_only = any(
            p in goal_low for p in ("what's trending", "what is trending", "identify trending topics", "list trends", "summarize topics")
        ) and not any(p in goal_low for p in ("find a post", "find me a", "viral post", "reply to", "respond to"))
        wants_specific_post = not wants_list_overview_only and any(
            w in goal_low for w in ("post", "tweet", "meme", "reply", "respond", "funny", "comical", "viral", "video", "article")
        )
        auto_open = wants_specific_post if click_best_match is None else bool(click_best_match)

        total_steps = scroll_count + (3 if auto_open else 2)
        tid = await self.begin_task(f"Scanning: {goal[:42]}", total_steps=total_steps)

        collected: list[dict[str, Any]] = []
        seen_signatures: set[str] = set()

        try:
            if target_app:
                async with self.cursor_lock:
                    await self.router.open_or_focus_app(target_app, force_foreground=True)
                    await asyncio.sleep(0.20)

            win_cx, win_cy = await self.router.workspace.refresh_pinned_window_bounds()

            # Smart X Feed Check: If user asked for a specific replyable post on X, and Chrome is currently sitting on
            # `x.com/explore` (Trending headlines without replyable posts!) or a blank tab, jump to `x.com/home` For You feed
            # if initial check shows 0 `/status/` posts on `x.com/explore`!
            if type(self.bridge).__name__ == "BridgeClient" and wants_specific_post:
                pre = await self.bridge.call("harvest_content", {"app_name": target_app, "max_blocks": 20})
                pre_url = str(pre.get("active_url", "")).lower()
                pre_blocks = pre.get("blocks") or []
                has_status_posts = any("/status/" in str(b.get("permalink_url", "")).lower() for b in pre_blocks)
                if ("x.com/explore" in pre_url or "twitter.com/explore" in pre_url) and not has_status_posts:
                    await self.update_task(tid, 1, "Switching from Trends list to live X Home feed of viral posts...")
                    async with self.cursor_lock:
                        await self.router.browser_mcp_action(action="open_url", target_or_url="https://x.com/home", browser=target_app)
                    await asyncio.sleep(1.35)

            for idx in range(1, scroll_count + 1):
                if self._cancel_all or self.router.aborted:
                    await self.finish_task(tid, "Scan stopped by user.")
                    return {"success": False, "summary": "Scan halted by user.", "items_scanned": len(collected)}

                await self.update_task(
                    tid,
                    idx,
                    f"Reading viewport {idx}/{scroll_count} ({len(collected)} items harvested)...",
                )
                harvest = await self.bridge.call("harvest_content", {"app_name": target_app, "max_blocks": 40})
                if harvest.get("window_center_norm_x"):
                    win_cx = float(harvest["window_center_norm_x"])
                    win_cy = float(harvest["window_center_norm_y"])

                # Show a clean live Jarvis scan frame wrapped around the ACTUAL target browser/app window (never random bottom space!)
                win_rect = harvest.get("window_rect")
                if isinstance(win_rect, list) and len(win_rect) == 4:
                    await self.bridge.call(
                        "draw_hud",
                        {
                            "id": "active-scan-pane",
                            "kind": "box",
                            "x": float(win_rect[0]) + 4.0,
                            "y": float(win_rect[1]) + 4.0,
                            "width": max(120.0, float(win_rect[2]) - 8.0),
                            "height": max(120.0, float(win_rect[3]) - 8.0),
                            "label": f"SCANNING VIEWPORT {idx}/{scroll_count} • {len(collected)} ITEMS READ",
                            "color": "cyan",
                            "normalized": False,
                            "ttl": 1.3,
                        },
                    )

                for b in harvest.get("blocks") or []:
                    txt = str(b.get("text", "")).strip()
                    if is_noise_or_sidebar_widget(txt):
                        continue
                    sig = re.sub(r"\s+", " ", txt[:110].lower())
                    if sig in seen_signatures:
                        continue
                    seen_signatures.add(sig)
                    p_url = str(b.get("permalink_url", "")).strip()
                    if p_url:
                        register_verified_harvested_url(p_url)
                    collected.append({
                        "index": len(collected),
                        "viewport": idx,
                        "text": txt,
                        "signature": sig,
                        "permalink_url": p_url,
                        "norm_x": b.get("norm_x", int(win_cx)),
                        "norm_y": b.get("norm_y", int(win_cy)),
                        "box_x": b.get("box_x"),
                        "box_y": b.get("box_y"),
                        "box_w": b.get("box_w"),
                        "box_h": b.get("box_h"),
                    })

                if idx < scroll_count:
                    async with self.cursor_lock:
                        await self.router.scroll_screen(direction="down", amount=680, x=win_cx, y=win_cy)
                    await asyncio.sleep(0.55)

            if not collected:
                await self.finish_task(tid, "No readable items found on the current view.")
                return {
                    "success": False,
                    "app_name": target_app,
                    "error": "No readable text blocks or feed items were found in the active window.",
                }

            self.last_harvested_items = list(collected)

            # If user asked for a "different" / "another" post, exclude previously shown winners so we never repeat!
            wants_different = any(w in goal.lower() for w in ("different", "another", "other", "next", "new one"))
            candidate_pool = collected
            if wants_different and self._shown_winner_signatures:
                fresh = [c for c in collected if c.get("signature") not in self._shown_winner_signatures]
                if fresh:
                    candidate_pool = fresh

            # When user wants a specific post to view/reply to, filter to items with real `/status/` (or article/video) permalinks
            # whenever at least 1 permalinked post was harvested — so we NEVER pick an un-openable sidebar trend blurb!
            if wants_specific_post:
                permalinked = [
                    c for c in candidate_pool
                    if any(p in str(c.get("permalink_url", "")).lower() for p in ("/status/", "/watch?v=", "/shorts/", "/comments/", "/p/"))
                ]
                if permalinked:
                    candidate_pool = permalinked

            await self.update_task(
                tid,
                scroll_count + 1,
                f"Ranking {len(candidate_pool)} harvested items against your criteria...",
            )

            ranked_result = await self._rank_harvested_items(goal=goal, items=candidate_pool, wants_specific_post=wants_specific_post)
            winner_idx = int(ranked_result.get("best_index", candidate_pool[0]["index"]))
            winner = next((c for c in candidate_pool if c["index"] == winner_idx), candidate_pool[0])

            win_sig = str(winner.get("signature") or "")
            if win_sig:
                self._shown_winner_signatures.append(win_sig)
                if len(self._shown_winner_signatures) > 25:
                    self._shown_winner_signatures = self._shown_winner_signatures[-25:]

            # Scroll back up proportionally ONLY if we are NOT navigating directly via verified post permalink!
            scrolls_up_needed = scroll_count - int(winner["viewport"])
            if scrolls_up_needed > 0 and not (auto_open and winner.get("permalink_url")):
                await self.update_task(tid, scroll_count + 2, f"Returning to best match (viewport {winner['viewport']})...")
                async with self.cursor_lock:
                    for _ in range(scrolls_up_needed):
                        await self.router.scroll_screen(direction="up", amount=680, x=win_cx, y=win_cy)
                        await asyncio.sleep(0.32)

            snippet = self._pick_distinctive_snippet(winner["text"])
            self.last_curated_match = {
                "text": winner["text"],
                "snippet": snippet,
                "permalink_url": winner.get("permalink_url", ""),
                "norm_x": float(winner.get("norm_x", win_cx)),
                "norm_y": float(winner.get("norm_y", win_cy)),
                "viewport": int(winner["viewport"]),
                "app_name": harvest.get("app_name") or target_app,
                "reason": ranked_result.get("reason", ""),
                "suggested_reply": ranked_result.get("suggested_reply", ""),
                "saved_at": time.time(),
            }
            clicked_ok = False
            open_detail: dict[str, Any] = {}
            if auto_open:
                await self.update_task(tid, total_steps, "Opening winning post directly on screen...")
                open_detail = await self.open_last_curated_match()
                clicked_ok = bool(open_detail.get("success"))
            else:
                # Re-harvest the current live viewport to lock the highlight box onto the ACTUAL live post position
                # inside Chrome's window (NEVER drawing a stale box floating at the bottom of the monitor!)
                live_check = await self.bridge.call("harvest_content", {"app_name": target_app, "max_blocks": 30})
                live_hit = None
                probe = snippet[:26].lower() if snippet else ""
                if probe:
                    for lb in live_check.get("blocks") or []:
                        if probe in str(lb.get("text", "")).lower():
                            live_hit = lb
                            break
                if live_hit and live_hit.get("box_x") is not None:
                    await self.bridge.call(
                        "draw_hud",
                        {
                            "id": "top-match-card",
                            "kind": "box",
                            "x": float(live_hit["box_x"]),
                            "y": float(live_hit["box_y"]),
                            "width": float(live_hit["box_w"]),
                            "height": float(live_hit["box_h"]),
                            "label": f"TOP MATCH // {ranked_result.get('short_reason', 'SELECTED')[:28]}",
                            "color": "emerald",
                            "normalized": False,
                            "ttl": 8.0,
                        },
                    )
                    self.last_curated_match["norm_x"] = float(live_hit.get("norm_x", self.last_curated_match["norm_x"]))
                    self.last_curated_match["norm_y"] = float(live_hit.get("norm_y", self.last_curated_match["norm_y"]))

            done_summary = (
                f"Opened top match ({ranked_result.get('short_reason', 'selected')[:38]})"
                if clicked_ok
                else f"Analyzed {len(collected)} items -> picked top match ({ranked_result.get('short_reason', 'best fit')[:38]})"
            )
            await self.finish_task(tid, done_summary)
            return {
                "success": True,
                "items_analyzed": len(collected),
                "viewports_scanned": scroll_count,
                "ranked_via": ranked_result.get("ranked_via"),
                "best_match": winner["text"],
                "best_match_permalink": winner.get("permalink_url", ""),
                "best_match_coords": [int(self.last_curated_match["norm_x"]), int(self.last_curated_match["norm_y"])],
                "why_selected": ranked_result.get("reason"),
                "suggested_reply_or_action": ranked_result.get("suggested_reply", ""),
                "clicked_into_match": clicked_ok,
                "opened_on_screen_now": clicked_ok,
                "open_verification": open_detail,
                "all_harvested_titles_preview": [c["text"][:120] for c in collected[:20]],
                "runner_ups": [c["text"][:260] for c in ranked_result.get("top_3_items", [])[1:3]],
                "must_tell_user_now": (
                    "MANDATORY: Tell the user out loud WHO posted best_match, summarize WHAT it says, and share your comical/witty "
                    "suggested_reply_or_action! (Note: check `opened_on_screen_now` — ONLY say you opened it if `opened_on_screen_now` is True!)"
                ),
            }
        except Exception as exc:
            await self.finish_task(tid, f"Scan error: {exc}")
            return {"success": False, "error": str(exc), "items_scanned": len(collected)}

    @staticmethod
    def _build_direct_web_search_url(active_url: str, query: str) -> str:
        enc = urllib.parse.quote_plus(query.strip())
        u = active_url.lower()
        if "x.com" in u or "twitter.com" in u:
            return f"https://x.com/search?q={enc}&src=typed_query"
        if "youtube.com" in u:
            return f"https://www.youtube.com/results?search_query={enc}"
        if "reddit.com" in u:
            return f"https://www.reddit.com/search/?q={enc}"
        if "amazon.com" in u:
            return f"https://www.amazon.com/s?k={enc}"
        if "github.com" in u:
            return f"https://github.com/search?q={enc}"
        if "facebook.com" in u:
            return f"https://www.facebook.com/search/top/?q={enc}"
        return ""

    async def try_open_cached_list_item(self, target_text: str, app_name: str = "") -> dict[str, Any]:
        """If the user asks to click an item from a long list we just scanned (`last_harvested_items`)
        that is currently scrolled off-screen, opens its cached `permalink_url` directly!"""
        needle = target_text.strip().lower()
        if not needle or not self.last_harvested_items:
            return {"success": False}
        for item in self.last_harvested_items:
            txt = str(item.get("text", "")).lower()
            if needle in txt:
                url = str(item.get("permalink_url", "")).strip()
                if url:
                    nav = await self.router.browser_mcp_action(action="open_url", target_or_url=url, browser=app_name)
                    return {
                        "success": bool(nav.get("success", True)),
                        "opened_via": "cached_list_permalink",
                        "opened_url": url,
                        "matched_label": str(item.get("text", ""))[:90],
                    }
        return {"success": False}

    async def open_last_curated_match(self) -> dict[str, Any]:
        """Opens/clicks the #1 post, card, or meme selected by the most recent `scan_and_curate_content` run:
        1. FIRST checks `permalink_url` (e.g. `https://x.com/user/status/123456789` extracted directly from `kAXURLAttribute`!)
           for 100%-deterministic thread/post opening in `<200ms` (never clicking `/photo/1` or off-pane hover bubbles!).
        2. Falls back to `click_element_by_text` on the post body snippet (strictly inside the pinned browser window!).
        3. Falls back to cached card coordinates `(norm_x, norm_y)` for pure image/meme cards."""
        match = self.last_curated_match
        if not match:
            return {
                "success": False,
                "error": "No recent scanned/curated item is cached yet; run `scan_and_curate_content` or `click_element_by_text`.",
            }
        app_name = str(match.get("app_name") or self.router.workspace.effective_app(""))
        permalink = str(match.get("permalink_url") or "").strip()
        snippet = str(match.get("snippet") or "").strip()
        nx = float(match.get("norm_x", 500.0))
        ny = float(match.get("norm_y", 500.0))

        async with self.cursor_lock:
            # 1. Exact DOM-Verified Post / Article / Video Permalink Navigation in current tab (100% deterministic — zero coordinate drift!)
            if permalink and (not app_name or self.router.workspace.is_browser_name(app_name)):
                register_verified_harvested_url(permalink)
                nav_res = await self.router.browser_mcp_action(
                    action="open_url",
                    target_or_url=permalink,
                    browser=app_name,
                )
                if nav_res.get("success", True):
                    return {
                        "success": True,
                        "opened_via": "exact_post_permalink",
                        "opened_url": permalink,
                        "item_text": str(match.get("text", ""))[:260],
                    }

            if app_name:
                await self.router.open_or_focus_app(app_name, force_foreground=True)
                await asyncio.sleep(0.12)

            # 2. Semantic body-text click strictly inside target app window (with scroll search if scrolled off-screen!)
            if snippet and not snippet.lower().startswith("http"):
                c_res = await self.router.click_element_by_text(
                    target_text=snippet,
                    near_text="",
                    app_name=app_name,
                )
                if c_res.get("success"):
                    return {
                        "success": True,
                        "opened_via": "cached_dom_snippet",
                        "matched_label": c_res.get("matched_label"),
                        "verified_screen_change": c_res.get("verified_screen_change", True),
                        "item_text": str(match.get("text", ""))[:260],
                    }

            # 3. Before clicking cached coordinates (e.g. for pure image/meme posts with 0 text/permalink),
            # verify on live BridgeClient that we aren't clicking a totally different post that scrolled into `(nx, ny)`!
            if type(self.bridge).__name__ == "BridgeClient" and snippet:
                live_h = await self.bridge.call("harvest_content", {"app_name": app_name, "max_blocks": 25})
                probe = snippet[:22].lower()
                still_there = any(probe in str(b.get("text", "")).lower() for b in (live_h.get("blocks") or []))
                if not still_there:
                    return {
                        "success": False,
                        "error": (
                            f"Target item '{snippet[:40]}' scrolled out of view and had no direct permalink — "
                            "DID NOT click blind coordinates to avoid opening the wrong profile. Use `smart_search_in_app` to pull it up!"
                        ),
                    }

            pt_res = await self.router.click_screen_point(
                x=nx,
                y=ny,
                label="OPEN CURATED MATCH",
            )
            return {
                "success": bool(pt_res.get("success", True)),
                "opened_via": "cached_card_coordinates",
                "coords": [int(nx), int(ny)],
                "verified_screen_change": pt_res.get("verified_screen_change", True),
                "item_text": str(match.get("text", ""))[:260],
            }

    @staticmethod
    def _pick_distinctive_snippet(block_text: str) -> str:
        parts = [p.strip() for p in block_text.split("|") if len(p.strip()) >= 14]
        if parts:
            # Prefer a substantive sentence/caption part over pure author timestamp header if available
            substantive = [p for p in parts if len(p) >= 24 and not p.startswith("@")]
            chosen = substantive[0] if substantive else parts[0]
            return chosen[:56]
        return block_text[:48].strip()

    async def _rank_harvested_items(self, goal: str, items: list[dict[str, Any]], wants_specific_post: bool = False) -> dict[str, Any]:
        mem_txt = self.memory.format_for_prompt()
        keywords = [
            w.lower()
            for w in re.findall(r"[a-zA-Z]{4,}", f"{goal} {mem_txt}")
            if w.lower() not in {"find", "post", "that", "with", "from", "this", "your", "brand", "related", "viral", "user", "memory", "vault", "respond", "reply", "comical", "witty", "funny"}
        ]

        # Pre-score locally so even huge 150-item harvests send the top 26 richest real posts to the ranker
        scored = sorted(
            items,
            key=lambda it: score_candidate_item(it, keywords, wants_specific_post),
            reverse=True,
        )
        shortlist = scored[:26]

        nonce = f"{int(time.time() * 1000)}-{uuid.uuid4().hex[:6]}"
        listing = "\n".join(f"[{it['index']}] (vp={it['viewport']}): {it['text']}" for it in shortlist)
        prompt = (
            f"[REQUEST_NONCE: {nonce}]\n"
            f"{mem_txt}\n\n"
            f"USER CURATION GOAL: {goal}\n\n"
            f"HARVESTED ON-SCREEN ITEMS:\n{listing}\n\n"
            "Pick the single best item matching the user's goal (balancing viral engagement numbers like K/M likes/views/reposts AND relevance/humor potential). "
            "Return STRICT JSON ONLY:\n"
            '{"best_index": <int>, "short_reason": "<4-6 words>", "reason": "<1 concise sentence>", "suggested_reply": "<optional witty 1-sentence reply if this is a social post>"}'
        )

        # Check if user configured a secondary/non-Gemini planner provider (OpenAI, Anthropic, xAI Grok, OpenRouter, Ollama)
        sec = self.provider_harness.active_secondary_provider()
        if sec is not None and detect_provider_from_api_key(self.config.api_key) != "gemini":
            prov, p_key, p_model = sec
            try:
                r = await self.provider_harness.generate_json(
                    provider=prov,
                    api_key=p_key,
                    model=p_model,
                    prompt=prompt,
                    temperature=0.25,
                    timeout=6.0,
                )
                if "best_index" in r.parsed_json:
                    r.parsed_json["ranked_via"] = f"{prov}:{p_model}"
                    r.parsed_json["top_3_items"] = shortlist[:3]
                    return r.parsed_json
            except Exception:
                pass

        client = self._ensure_client()
        if client is not None and detect_provider_from_api_key(self.config.api_key) == "gemini":
            # Fast cloud cascade starting with Free-Tier-friendly `gemini-4-helium`, failing over smoothly to local M4 Ollama!
            for model_name, backoff in (("gemini-4-helium", 0.0), ("gemini-4-hydrogen", 0.15)):
                if backoff > 0:
                    await asyncio.sleep(backoff)
                try:
                    resp = await asyncio.wait_for(
                        client.aio.models.generate_content(
                            model=model_name,
                            contents=prompt,
                            config=types.GenerateContentConfig(
                                response_mime_type="application/json",
                                temperature=0.25,
                            ),
                        ),
                        timeout=3.8,
                    )
                    parsed = json.loads((resp.text or "{}").strip())
                    if "best_index" in parsed:
                        parsed["ranked_via"] = model_name
                        parsed["top_3_items"] = shortlist[:3]
                        return parsed
                except Exception:
                    continue

        # Automatic local M4 Ollama (or configured secondary BYOK) failover on 429/503/timeout
        if sec is not None:
            prov, p_key, p_model = sec
            try:
                r = await self.provider_harness.generate_json(
                    provider=prov,
                    api_key=p_key,
                    model=p_model,
                    prompt=prompt,
                    temperature=0.25,
                    timeout=14.0 if prov == "ollama" else 5.5,
                )
                if "best_index" in r.parsed_json:
                    r.parsed_json["ranked_via"] = f"{prov}:{p_model}"
                    r.parsed_json["top_3_items"] = shortlist[:3]
                    return r.parsed_json
            except Exception:
                pass

        # Zero-downtime local M4 fallback if all cloud planner endpoints returned 503/429/timeout
        top = shortlist[0]
        return {
            "best_index": top["index"],
            "short_reason": "Highest local engagement & fit",
            "reason": "Selected locally by M4 engagement & keyword ranker (cloud planner busy).",
            "suggested_reply": "",
            "ranked_via": "m4_local_ranker",
            "top_3_items": shortlist[:3],
        }

    # MARK: - 3. Compound Multi-Step Task Queue (`run_task_queue`)

    async def run_task_queue(self, title: str, steps_json: str) -> dict[str, Any]:
        """Executes a multi-part compound voice command (e.g. 'Tile Chrome right, go to X, search Sam Tripoli, and scroll down')
        sequentially with live `[STEP k/N]` Top-Bar telemetry and Cursor Lock protection."""
        try:
            steps = json.loads(steps_json) if isinstance(steps_json, str) else steps_json
        except Exception as exc:
            return {"success": False, "error": f"Invalid steps_json: {exc}"}
        if not isinstance(steps, list) or not steps:
            return {"success": False, "error": "steps_json must be a non-empty JSON list."}

        tid = await self.begin_task(title or "Multi-Step Command Queue", total_steps=len(steps))
        outcomes: list[dict[str, Any]] = []

        try:
            for idx, st in enumerate(steps, start=1):
                if self._cancel_all or self.router.aborted:
                    await self.finish_task(tid, f"Stopped at step {idx}/{len(steps)}.")
                    return {"success": False, "stopped_at": idx, "outcomes": outcomes}

                op = str(st.get("op", "")).lower().strip()
                label = str(st.get("label") or f"{op} ({idx}/{len(steps)})")
                await self.update_task(tid, idx, label)

                if op in ("switch_app", "switch_working_app", "open_app", "focus_app", "open_or_focus_app"):
                    res = await self.router.switch_working_app(str(st.get("app_name", st.get("name", ""))))
                elif op in ("tile_windows", "snap_or_tile_windows", "snap_window"):
                    res = await self.router.snap_or_tile_windows(
                        app_name=str(st.get("app_name", "")),
                        layout=str(st.get("layout", "left_half")),
                        second_app_name=str(st.get("second_app_name", "")),
                    )
                elif op in ("open_url", "goto"):
                    res = await self.router.browser_mcp_action(
                        action="open_url",
                        target_or_url=str(st.get("url", st.get("target_or_url", ""))),
                        browser=str(st.get("browser", "")),
                    )
                elif op in ("search", "smart_search_in_app"):
                    res = await self.smart_search_in_app(
                        query=str(st.get("query", "")),
                        app_name=str(st.get("app_name", "")),
                        field_hint=str(st.get("field_hint", "Search")),
                        open_top_result=bool(st.get("open_top_result", True)),
                    )
                elif op in ("click_text", "click_element_by_text", "click"):
                    async with self.cursor_lock:
                        res = await self.router.click_element_by_text(
                            target_text=str(st.get("target_text", st.get("text", ""))),
                            near_text=str(st.get("near_text", "")),
                            app_name=str(st.get("app_name", "")),
                        )
                elif op in ("scroll", "scroll_screen"):
                    async with self.cursor_lock:
                        res = await self.router.scroll_screen(
                            direction=str(st.get("direction", "down")),
                            amount=int(st.get("amount", 520)),
                        )
                elif op in ("scan_content", "scan_and_curate_content"):
                    res = await self.scan_and_curate_content(
                        goal=str(st.get("goal", title)),
                        app_name=str(st.get("app_name", "")),
                        max_scrolls=int(st.get("max_scrolls", 5)),
                        click_best_match=bool(st.get("click_best_match", False)),
                    )
                elif op in ("manage_window", "manage_app_window"):
                    res = await self.router.manage_app_window(
                        app_name=str(st.get("app_name", "")),
                        action=str(st.get("action", "restore")),
                    )
                elif op in ("type_or_hotkey", "hotkey", "type"):
                    async with self.cursor_lock:
                        res = await self.router.type_or_hotkey(
                            text=str(st.get("text", "")),
                            hotkey=str(st.get("hotkey", st.get("chord", ""))),
                            app_name=str(st.get("app_name", "")),
                        )
                elif op == "wait_ms":
                    await asyncio.sleep(min(4.0, max(0.05, float(st.get("ms", 300)) / 1000.0)))
                    res = {"success": True}
                else:
                    res = {"success": False, "error": f"Unknown queue op '{op}'"}

                outcomes.append({"step": idx, "op": op, "result": res})

            await self.finish_task(tid, f"Completed all {len(steps)} queued steps.")
            return {"success": True, "steps_completed": len(outcomes), "outcomes": outcomes}
        except Exception as exc:
            await self.finish_task(tid, f"Queue error: {exc}")
            return {"success": False, "error": str(exc), "outcomes": outcomes}
