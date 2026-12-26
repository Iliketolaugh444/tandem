from __future__ import annotations

import asyncio
import json
import os
from pathlib import Path
import re
import urllib.request
from typing import Any

from mcp.server.mcpserver import MCPServer

from .bridge_client import BridgeClient
from .config import TandemConfig, USER_TANDEM_DIR


# Ground-truth set of real `/status/<id>` URLs actually harvested from the live DOM during this session.
# Blocks hallucinated tweet/post IDs (which cause "This post doesn't exist" pages!).
VERIFIED_HARVESTED_URLS: set[str] = set()
X_STATUS_URL_RE = re.compile(r"^https?://(?:www\.)?(?:x|twitter)\.com/[A-Za-z0-9_]+/status/\d+", re.I)


def register_verified_harvested_url(url: str) -> None:
    clean = url.strip()
    if clean:
        VERIFIED_HARVESTED_URLS.add(clean)
        VERIFIED_HARVESTED_URLS.add(clean.rstrip("/"))


BROWSER_STATE_FILE = USER_TANDEM_DIR / "browser_mcp_state.json"

BROWSER_ALIASES: dict[str, str] = {
    "auto": "auto",
    "chrome": "Google Chrome",
    "google chrome": "Google Chrome",
    "comet": "Comet",
    "safari": "Safari",
    "edge": "Microsoft Edge",
    "microsoft edge": "Microsoft Edge",
    "brave": "Brave Browser",
    "brave browser": "Brave Browser",
    "arc": "Arc",
    "firefox": "Firefox",
}


def load_preferred_browser() -> str:
    try:
        if BROWSER_STATE_FILE.exists():
            data = json.loads(BROWSER_STATE_FILE.read_text(encoding="utf-8"))
            val = str(data.get("preferred_browser", "auto")).strip()
            return val or "auto"
    except Exception:
        pass
    return "auto"


def save_preferred_browser(browser: str) -> str:
    raw = browser.strip()
    canonical = BROWSER_ALIASES.get(raw.lower(), raw or "auto")
    USER_TANDEM_DIR.mkdir(parents=True, exist_ok=True)
    BROWSER_STATE_FILE.write_text(
        json.dumps({"preferred_browser": canonical}, indent=2) + "\n",
        encoding="utf-8",
    )
    try:
        os.chmod(BROWSER_STATE_FILE, 0o600)
    except OSError:
        pass
    return canonical


def check_cdp_targets(port: int = 9222) -> list[dict[str, Any]]:
    """Checks if a Chromium browser has Chrome DevTools Protocol enabled on localhost."""
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{port}/json/list", timeout=0.35) as resp:
            items = json.loads(resp.read().decode("utf-8", errors="replace"))
            if isinstance(items, list):
                return [
                    {"title": i.get("title", ""), "url": i.get("url", ""), "type": i.get("type", "")}
                    for i in items
                    if i.get("type") == "page"
                ][:20]
    except Exception:
        pass
    return []


class BuiltinBrowserController:
    """High-speed zero-setup Browser MCP Engine packaged inside Tandem.
    Works out-of-the-box on the user's live logged-in Google Chrome, Comet, Safari, Microsoft Edge,
    Brave, and Arc windows via Swift's deep `AXWebArea` DOM scanner + `<35ms` exact hitbox clicking
    + optional CDP (`127.0.0.1:9222`) tab telemetry."""

    def __init__(self, bridge: BridgeClient | None = None) -> None:
        self._bridge = bridge

    async def _get_bridge(self) -> BridgeClient:
        if self._bridge is None:
            cfg = TandemConfig.from_env()
            self._bridge = BridgeClient(host=cfg.bridge_host, port=cfg.bridge_port)
        if hasattr(self._bridge, "is_connected") and not self._bridge.is_connected:
            await self._bridge.ensure_host_running_and_connect(subscribe_events=False, auto_launch_host=True)
        return self._bridge

    def _resolve_target_name(self, browser_override: str = "") -> str:
        if browser_override.strip():
            return BROWSER_ALIASES.get(browser_override.strip().lower(), browser_override.strip())
        return load_preferred_browser()

    async def set_target(self, browser: str, ensure_open: bool = True) -> dict[str, Any]:
        canonical = save_preferred_browser(browser)
        bridge = await self._get_bridge()
        label = canonical.upper() if canonical != "auto" else "AUTO"
        await bridge.call("set_modes", {"mcp_summary": f"BROWSER ({label})"})

        win_state: dict[str, Any] = {}
        if ensure_open and canonical != "auto":
            win_state = await bridge.call(
                "manage_window",
                {"app_name": canonical, "action": "open_or_focus", "foreground": True},
            )
        dom = await bridge.call("inspect_browser_dom", {"browser": canonical, "max_nodes": 40})
        return {
            "success": True,
            "preferred_browser": canonical,
            "active_browser": dom.get("browser", canonical),
            "window_state": win_state.get("state", "VISIBLE"),
            "active_url": dom.get("active_url", ""),
            "tab_count": dom.get("tab_count", 0),
            "message": f"Browser MCP connected to '{canonical}'.",
        }

    async def get_state(self, browser: str = "") -> dict[str, Any]:
        target = self._resolve_target_name(browser)
        bridge = await self._get_bridge()
        dom = await bridge.call("inspect_browser_dom", {"browser": target, "max_nodes": 60})
        cdp_pages = await asyncio.to_thread(check_cdp_targets)
        return {
            "success": bool(dom.get("success")),
            "preferred_browser": target,
            "active_browser": dom.get("browser"),
            "page_title": dom.get("page_title", ""),
            "active_url": dom.get("active_url", ""),
            "tab_count": dom.get("tab_count", 0),
            "tabs": dom.get("tabs", []),
            "dom_element_count": dom.get("dom_element_count", 0),
            "cdp_connected": bool(cdp_pages),
            "cdp_pages": cdp_pages[:8],
        }

    async def open_url(self, url: str, browser: str = "", new_tab: bool = False) -> dict[str, Any]:
        u = url.strip()
        if not u:
            return {"success": False, "error": "url is required."}
        if not u.startswith(("http://", "https://")):
            u = "https://" + u

        # Anti-Hallucination Guard: NEVER open a guessed/hallucinated X `/status/<digits>` URL that wasn't read from the live DOM!
        if X_STATUS_URL_RE.match(u) and u.rstrip("/") not in VERIFIED_HARVESTED_URLS:
            return {
                "success": False,
                "blocked_unverified_status_url": u,
                "error": (
                    f"BLOCKED unverified post URL '{u}' (tweet/post status IDs must NEVER be guessed from memory — "
                    "guessed IDs show 'This post doesn't exist'). Click the post directly on screen via `click_element_by_text` / "
                    "`browser_mcp_action(action='click')` or call `open_last_scanned_item()`!"
                ),
            }

        target = self._resolve_target_name(browser)
        bridge = await self._get_bridge()

        # Resolve which browser is currently active/running
        resolved_app = target
        if target == "auto":
            dom = await bridge.call("inspect_browser_dom", {"browser": "auto", "max_nodes": 5})
            resolved_app = str(dom.get("browser") or "Google Chrome")

        # Navigate IN-PLACE inside the current active tab ONLY after verifying the target browser ACTUALLY holds frontmost focus!
        # In 50/50 split-view (e.g. Grok Bot on left, Comet on right), NEVER fire Cmd+L / Cmd+V / Return unless `frontmost_app`
        # is mathematically confirmed to be `resolved_app` — otherwise fall back to `/usr/bin/open -a <browser> <url>`,
        # which routes 100% via LaunchServices and can NEVER leak a URL into another app's chat box!
        if not new_tab and resolved_app and resolved_app != "auto" and type(bridge).__name__ == "BridgeClient":
            win_check = await bridge.call(
                "manage_window",
                {"app_name": resolved_app, "action": "open_or_focus", "foreground": True},
            )
            status_now = await bridge.call("get_status")
            front_now = str(status_now.get("frontmost_app") or "").strip().lower()
            target_low = str(win_check.get("app_name") or resolved_app).strip().lower()
            browser_is_truly_frontmost = bool(win_check.get("is_frontmost")) or (
                front_now != "" and (front_now == target_low or target_low in front_now or front_now in target_low)
            )
            if int(win_check.get("visible_window_count") or 0) >= 1 and browser_is_truly_frontmost:
                await asyncio.sleep(0.03)
                await bridge.call("press_hotkey", {"chord": "cmd+l"})
                await asyncio.sleep(0.04)
                p_read = await asyncio.create_subprocess_exec("/usr/bin/pbpaste", stdout=asyncio.subprocess.PIPE)
                old_clip, _ = await p_read.communicate()
                try:
                    p_write = await asyncio.create_subprocess_exec("/usr/bin/pbcopy", stdin=asyncio.subprocess.PIPE)
                    await p_write.communicate(input=u.encode("utf-8"))
                    await asyncio.sleep(0.02)
                    await bridge.call("press_hotkey", {"chord": "cmd+v"})
                    await asyncio.sleep(0.04)
                    await bridge.call("press_hotkey", {"chord": "return"})
                finally:
                    p_rest = await asyncio.create_subprocess_exec("/usr/bin/pbcopy", stdin=asyncio.subprocess.PIPE)
                    await p_rest.communicate(input=old_clip)
                await asyncio.sleep(0.12)
                return {"success": True, "opened_url": u, "browser": resolved_app, "navigated_in_current_tab": True}

        cmd = ["/usr/bin/open", "-a", resolved_app, u] if resolved_app and resolved_app != "auto" else ["/usr/bin/open", u]
        proc = await asyncio.create_subprocess_exec(*cmd)
        await proc.communicate()
        await asyncio.sleep(0.10)
        if resolved_app and resolved_app != "auto":
            await bridge.call("manage_window", {"app_name": resolved_app, "action": "open_or_focus", "foreground": True})
        return {"success": proc.returncode == 0, "opened_url": u, "browser": resolved_app or "default", "navigated_in_current_tab": False}

    async def switch_tab(self, tab_query: str, browser: str = "") -> dict[str, Any]:
        q = tab_query.strip().lower()
        if not q:
            return {"success": False, "error": "tab_query is required."}
        target = self._resolve_target_name(browser)
        bridge = await self._get_bridge()
        dom = await bridge.call("inspect_browser_dom", {"browser": target, "max_nodes": 20})
        if not dom.get("success"):
            return dom

        real_browser = str(dom.get("browser") or target)
        await bridge.call("manage_window", {"app_name": real_browser, "action": "open_or_focus", "foreground": True})

        tabs = dom.get("tabs") or []
        best_tab: dict[str, Any] | None = None
        for t in tabs:
            title_low = str(t.get("title", "")).lower()
            if title_low == q or title_low.startswith(q):
                best_tab = t
                break
            if best_tab is None and q in title_low:
                best_tab = t

        if best_tab is not None:
            click_res = await bridge.call(
                "click_point",
                {
                    "x": float(best_tab["norm_x"]),
                    "y": float(best_tab["norm_y"]),
                    "normalized": True,
                    "button": "left",
                    "click_count": 1,
                    "smooth": True,
                    "magnetic_snap": False,
                    "label": f"TAB: {str(best_tab.get('title', ''))[:22]}",
                },
            )
            return {
                "success": bool(click_res.get("success")),
                "switched_to_tab": best_tab.get("title"),
                "browser": real_browser,
            }

        return {
            "success": False,
            "browser": real_browser,
            "open_tabs": [t.get("title") for t in tabs],
            "error": f"No open tab matching '{tab_query}' found in {real_browser}.",
        }

    async def query_dom(self, filter_text: str = "", browser: str = "", max_nodes: int = 120) -> dict[str, Any]:
        target = self._resolve_target_name(browser)
        bridge = await self._get_bridge()
        return await bridge.call(
            "inspect_browser_dom",
            {"browser": target, "filter_query": filter_text.strip(), "max_nodes": max_nodes},
        )

    async def click(
        self,
        target_text: str,
        near_text: str = "",
        role_filter: str = "",
        browser: str = "",
    ) -> dict[str, Any]:
        target = self._resolve_target_name(browser)
        app_arg = "auto_browser" if target == "auto" else target
        bridge = await self._get_bridge()
        res = await bridge.call(
            "click_by_text",
            {
                "target_text": target_text,
                "near_text": near_text,
                "app_name": app_arg,
                "role_filter": role_filter,
                "hardware_click": True,
                "web_content_only": True,
            },
        )
        if res.get("success"):
            return {**res, "via_mcp": "tandem-browser"}

        # Smart Recovery (only on live BridgeClient):
        # 1) First do a fast 150ms ZERO-SCROLL retry for async dropdown/popup menus (like YouTube 'Switch account') that just animated open!
        # 2) NEVER scroll the page when looking for modal/dropdown/menu items (scrolling closes open dropdown menus & wastes 700ms!).
        if type(bridge).__name__ == "BridgeClient":
            low_t = target_text.strip().lower()
            await asyncio.sleep(0.15)
            quick_retry = await bridge.call(
                "click_by_text",
                {
                    "target_text": target_text,
                    "near_text": near_text,
                    "app_name": app_arg,
                    "role_filter": role_filter,
                    "hardware_click": True,
                    "web_content_only": False,
                },
            )
            if quick_retry.get("success"):
                return {**quick_retry, "via_mcp": "tandem-browser", "recovered_after_menu_mount": True}

            is_popup_or_dialog_item = any(
                k in low_t
                for k in (
                    "switch account", "sign out", "log out", "account", "settings",
                    "no thanks", "not now", "dismiss", "close", "cancel", "allow", "accept",
                )
            )
            if not is_popup_or_dialog_item:
                win_info = await bridge.call("harvest_content", {"app_name": app_arg, "max_blocks": 8})
                wcx = float(win_info.get("window_center_norm_x") or 500.0)
                wcy = float(win_info.get("window_center_norm_y") or 500.0)
                dy = 560 if any(k in low_t for k in ("follow", "subscribe", "edit profile", "home", "explore", "trending")) else -460
                await bridge.call("scroll", {"dx": 0, "dy": dy, "x": wcx, "y": wcy, "normalized": True})
                await asyncio.sleep(0.22)
                retry = await bridge.call(
                    "click_by_text",
                    {
                        "target_text": target_text,
                        "near_text": near_text,
                        "app_name": app_arg,
                        "role_filter": role_filter,
                        "hardware_click": True,
                        "web_content_only": True,
                    },
                )
                if retry.get("success"):
                    return {**retry, "via_mcp": "tandem-browser", "recovered_via_scroll": True}

            dom_snap = await bridge.call("inspect_browser_dom", {"browser": app_arg, "max_nodes": 35})
            vis_labels = [
                f"{el.get('title')} [{el.get('role')}]"
                for el in (dom_snap.get("elements") or [])
                if str(el.get("title", "")).strip()
            ][:14]
            return {
                **retry,
                "via_mcp": "tandem-browser",
                "visible_clickable_elements_on_page": vis_labels,
                "error": (
                    f"No clickable element matching '{target_text}' is visible on this webpage. "
                    f"Currently visible buttons/links: {vis_labels}. DO NOT guess blind screen coordinates — pick one of the visible labels or scroll!"
                ),
            }

        return res

    async def fill(
        self,
        field_text: str,
        value: str,
        submit: bool = False,
        browser: str = "",
    ) -> dict[str, Any]:
        target = self._resolve_target_name(browser)
        app_arg = "auto" if target == "auto" else target
        bridge = await self._get_bridge()

        # Stage 1: Strictly require a real editable input control (`AXSearchField`/`AXTextField`/`AXTextArea`)
        focus_res = await bridge.call(
            "focus_input",
            {"field_hint": field_text, "app_name": app_arg, "exclude_address_bar": True},
        )
        if not focus_res.get("found_input"):
            # Stage 2: Click navigation link/button (e.g. X 'Search and explore') and wait for editable input to mount!
            await self.click(target_text=field_text, browser=browser)
            await asyncio.sleep(0.58)
            focus_res = await bridge.call(
                "focus_input",
                {"field_hint": field_text, "app_name": app_arg, "exclude_address_bar": True},
            )
            if not focus_res.get("found_input"):
                return {
                    "success": False,
                    "error": f"Clicked '{field_text}', but no editable input field mounted on screen.",
                }

        await asyncio.sleep(0.08)
        await bridge.call("press_hotkey", {"chord": "cmd+a"})
        await asyncio.sleep(0.04)

        # Clipboard-preserving fast paste
        p_read = await asyncio.create_subprocess_exec("/usr/bin/pbpaste", stdout=asyncio.subprocess.PIPE)
        old_clip, _ = await p_read.communicate()
        try:
            p_write = await asyncio.create_subprocess_exec("/usr/bin/pbcopy", stdin=asyncio.subprocess.PIPE)
            await p_write.communicate(input=value.encode("utf-8"))
            await asyncio.sleep(0.04)
            await bridge.call("press_hotkey", {"chord": "cmd+v"})
            await asyncio.sleep(0.12)
        finally:
            p_rest = await asyncio.create_subprocess_exec("/usr/bin/pbcopy", stdin=asyncio.subprocess.PIPE)
            await p_rest.communicate(input=old_clip)

        if submit:
            await bridge.call("press_hotkey", {"chord": "return"})
            await asyncio.sleep(0.45)
        return {
            "success": True,
            "matched_field": focus_res.get("matched_label"),
            "typed_chars": len(value),
            "submitted": submit,
        }

    async def navigate(self, action: str, browser: str = "") -> dict[str, Any]:
        act = action.strip().lower()
        target = self._resolve_target_name(browser)
        bridge = await self._get_bridge()
        dom = await bridge.call("inspect_browser_dom", {"browser": target, "max_nodes": 5})
        real_browser = str(dom.get("browser") or (target if target != "auto" else "Google Chrome"))

        if act in ("close_tab", "reopen_closed_tab", "new_window"):
            return await bridge.call("manage_window", {"app_name": real_browser, "action": act, "foreground": True})

        await bridge.call("manage_window", {"app_name": real_browser, "action": "open_or_focus", "foreground": True})
        chord_map = {
            "back": "cmd+[",
            "forward": "cmd+]",
            "reload": "cmd+r",
            "refresh": "cmd+r",
            "new_tab": "cmd+t",
        }
        chord = chord_map.get(act)
        if not chord:
            return {"success": False, "error": f"Unknown browser navigation action '{action}'."}
        return await bridge.call("press_hotkey", {"chord": chord})


# Standalone Stdio MCP Server Entrypoint (can be connected by Tandem's MCPHub OR external MCP clients!)
browser_mcp = MCPServer(
    name="tandem-browser",
    title="Tandem Built-In Multi-Browser MCP Server",
    description="Zero-setup DOM inspection, tab switching, URL routing, and <35ms exact-hitbox clicking across Google Chrome, Comet, Safari, Edge, Brave, and Arc.",
    version="0.5.0",
)

_ctrl = BuiltinBrowserController()


@browser_mcp.tool(name="browser_set_target", description="Switch active Browser MCP target ('Google Chrome', 'Comet', 'Safari', 'Microsoft Edge', 'Brave Browser', 'Arc', or 'auto').")
async def tool_browser_set_target(browser: str = "Google Chrome", ensure_open: bool = True) -> str:
    return json.dumps(await _ctrl.set_target(browser=browser, ensure_open=ensure_open), indent=2)


@browser_mcp.tool(name="browser_get_state", description="Get active browser name, current URL, page title, and all open tab titles.")
async def tool_browser_get_state(browser: str = "") -> str:
    return json.dumps(await _ctrl.get_state(browser=browser), indent=2)


@browser_mcp.tool(name="browser_open_url", description="Open a URL directly in the connected target browser.")
async def tool_browser_open_url(url: str, browser: str = "") -> str:
    return json.dumps(await _ctrl.open_url(url=url, browser=browser), indent=2)


@browser_mcp.tool(name="browser_switch_tab", description="Switch immediately to an open browser tab matching `tab_query` (e.g. 'X', 'YouTube').")
async def tool_browser_switch_tab(tab_query: str, browser: str = "") -> str:
    return json.dumps(await _ctrl.switch_tab(tab_query=tab_query, browser=browser), indent=2)


@browser_mcp.tool(name="browser_query_dom", description="Query interactive buttons, links, inputs, and controls inside the webpage's live `AXWebArea` DOM.")
async def tool_browser_query_dom(filter_text: str = "", browser: str = "", max_nodes: int = 120) -> str:
    return json.dumps(await _ctrl.query_dom(filter_text=filter_text, browser=browser, max_nodes=max_nodes), indent=2)


@browser_mcp.tool(name="browser_click", description="Dead-on <35ms webpage DOM button/link click by visible label (`target_text`), optionally disambiguated by nearby text (`near_text`, e.g. target_text='Follow', near_text='@alex_dev').")
async def tool_browser_click(target_text: str, near_text: str = "", role_filter: str = "", browser: str = "") -> str:
    return json.dumps(await _ctrl.click(target_text=target_text, near_text=near_text, role_filter=role_filter, browser=browser), indent=2)


@browser_mcp.tool(name="browser_fill", description="Focus a webpage input/textarea matching `field_text` and insert `value` cleanly.")
async def tool_browser_fill(field_text: str, value: str, submit: bool = False, browser: str = "") -> str:
    return json.dumps(await _ctrl.fill(field_text=field_text, value=value, submit=submit, browser=browser), indent=2)


@browser_mcp.tool(name="browser_navigate", description="Trigger browser navigation: 'back', 'forward', 'reload', 'new_tab', 'close_tab', 'reopen_closed_tab', or 'new_window'.")
async def tool_browser_navigate(action: str, browser: str = "") -> str:
    return json.dumps(await _ctrl.navigate(action=action, browser=browser), indent=2)


if __name__ == "__main__":
    browser_mcp.run(transport="stdio")
