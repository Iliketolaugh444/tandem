from __future__ import annotations

from typing import Any

from .bridge_client import BridgeClient
from .builtin_browser_mcp import BROWSER_ALIASES, save_preferred_browser


KNOWN_BROWSERS_LOWER: dict[str, str] = {
    "google chrome": "Google Chrome",
    "chrome": "Google Chrome",
    "comet": "Comet",
    "safari": "Safari",
    "microsoft edge": "Microsoft Edge",
    "edge": "Microsoft Edge",
    "brave": "Brave Browser",
    "brave browser": "Brave Browser",
    "arc": "Arc",
    "firefox": "Firefox",
}


class WorkspaceContext:
    """Sticky Working-App & Browser Context Lock.
    Once the user opens or focuses an application (e.g. Google Chrome, Blender, DaVinci Resolve, Notes),
    Tandem locks onto that application until the user explicitly switches or quits it:
    - All clicks, searches, scrolls, and URL opens automatically stay inside the locked app.
    - Scrolling targets the locked app's actual window bounds (even when tiled on the left/right half of the display!).
    - Blocks accidental speech-to-text mishears from popping open a different browser (e.g. Comet or Safari) while locked to Chrome."""

    def __init__(self, bridge: BridgeClient) -> None:
        self.bridge = bridge
        self.pinned_app: str = ""
        self.pinned_browser: str = ""
        self.window_center_x: float = 500.0
        self.window_center_y: float = 500.0
        self.win_min_x: float = 0.0
        self.win_min_y: float = 0.0
        self.win_max_x: float = 1000.0
        self.win_max_y: float = 1000.0

    @staticmethod
    def canonicalize_app_name(name: str) -> str:
        clean = name.strip()
        if not clean:
            return ""
        low = clean.lower()
        if low in KNOWN_BROWSERS_LOWER:
            return KNOWN_BROWSERS_LOWER[low]
        if low in BROWSER_ALIASES and low != "auto":
            return BROWSER_ALIASES[low]
        return clean

    @classmethod
    def is_browser_name(cls, name: str) -> bool:
        low = name.strip().lower()
        return low in KNOWN_BROWSERS_LOWER or any(
            b in low for b in ("chrome", "comet", "safari", "edge", "brave", "arc", "firefox")
        )

    async def pin_app(self, app_name: str) -> str:
        canon = self.canonicalize_app_name(app_name)
        if not canon or canon.lower() in ("tandem", "tandemhost", "auto"):
            return self.pinned_app

        self.pinned_app = canon
        if self.is_browser_name(canon):
            self.pinned_browser = canon
            save_preferred_browser(canon)
            b_tag = canon.upper().replace("GOOGLE ", "").replace("MICROSOFT ", "")
            try:
                await self.bridge.call("set_modes", {"mcp_summary": f"BROWSER({b_tag})"})
            except Exception:
                pass

        await self.refresh_pinned_window_bounds()
        try:
            await self.bridge.call("set_modes", {"pinned_app": self.pinned_app})
        except Exception:
            pass
        return self.pinned_app

    async def unpin_if_matches(self, app_name: str) -> None:
        canon = self.canonicalize_app_name(app_name)
        if self.pinned_app and canon.lower() == self.pinned_app.lower():
            self.pinned_app = ""
            if self.pinned_browser and canon.lower() == self.pinned_browser.lower():
                self.pinned_browser = ""
                save_preferred_browser("auto")
            self.window_center_x = 500.0
            self.window_center_y = 500.0
            self.win_min_x, self.win_min_y, self.win_max_x, self.win_max_y = 0.0, 0.0, 1000.0, 1000.0
            try:
                await self.bridge.call("set_modes", {"pinned_app": ""})
            except Exception:
                pass

    async def clear_pin(self) -> None:
        self.pinned_app = ""
        self.pinned_browser = ""
        self.window_center_x = 500.0
        self.window_center_y = 500.0
        self.win_min_x, self.win_min_y, self.win_max_x, self.win_max_y = 0.0, 0.0, 1000.0, 1000.0
        try:
            await self.bridge.call("set_modes", {"pinned_app": ""})
        except Exception:
            pass

    def should_block_implicit_browser_switch(self, requested_app: str, explicit_switch: bool = False) -> tuple[bool, str]:
        """Prevents STT mishears (like 'Go to my...' misheard as 'Comet') from launching a rival browser
        while the user is already actively locked inside another browser (e.g. Google Chrome)."""
        if explicit_switch or not self.pinned_browser:
            return False, ""
        canon = self.canonicalize_app_name(requested_app)
        if self.is_browser_name(canon) and canon.lower() != self.pinned_browser.lower():
            return (
                True,
                f"Workspace is currently locked to '{self.pinned_browser}'. Staying in '{self.pinned_browser}' "
                f"(call `switch_working_app(app_name='{canon}')` only if the user explicitly asked to switch browsers).",
            )
        return False, ""

    def effective_app(self, explicit_app: str = "") -> str:
        clean = explicit_app.strip()
        if clean and clean.lower() not in ("auto", "current", "active"):
            canon = self.canonicalize_app_name(clean)
            # If user is locked to Chrome and tool guessed a different browser without explicit switch, keep pinned browser!
            if self.pinned_browser and self.is_browser_name(canon) and canon.lower() != self.pinned_browser.lower():
                return self.pinned_browser
            return canon
        return self.pinned_app

    def effective_browser(self, explicit_browser: str = "") -> str:
        if self.pinned_browser:
            if explicit_browser.strip() and explicit_browser.strip().lower() != "auto":
                canon = self.canonicalize_app_name(explicit_browser)
                if canon.lower() == self.pinned_browser.lower():
                    return self.pinned_browser
            return self.pinned_browser
        clean = explicit_browser.strip()
        if clean and clean.lower() != "auto":
            return self.canonicalize_app_name(clean)
        if self.pinned_app and self.is_browser_name(self.pinned_app):
            return self.pinned_app
        return ""

    async def refresh_pinned_window_bounds(self) -> tuple[float, float]:
        if not self.pinned_app or type(self.bridge).__name__ != "BridgeClient":
            return self.window_center_x, self.window_center_y
        try:
            status_res = await self.bridge.call("get_status")
            win_res = await self.bridge.call("list_windows", {"app_name": self.pinned_app})
            sw = max(1.0, float(status_res.get("screen_width") or 2560))
            sh = max(1.0, float(status_res.get("screen_height") or 1440))
            wins = [
                w for w in (win_res.get("windows") or [])
                if not w.get("minimized")
                and "who's using chrome" not in str(w.get("title", "")).lower()
                and "who’s using chrome" not in str(w.get("title", "")).lower()
            ]
            if not wins:
                wins = [w for w in (win_res.get("windows") or []) if not w.get("minimized")]
            if wins:
                w0 = wins[0]
                min_x = (float(w0["x"]) / sw) * 1000.0
                min_y = (float(w0["y"]) / sh) * 1000.0
                max_x = ((float(w0["x"]) + float(w0["width"])) / sw) * 1000.0
                max_y = ((float(w0["y"]) + float(w0["height"])) / sh) * 1000.0
                self.win_min_x = max(0.0, min(990.0, min_x))
                self.win_min_y = max(0.0, min(990.0, min_y))
                self.win_max_x = max(self.win_min_x + 40.0, min(1000.0, max_x))
                self.win_max_y = max(self.win_min_y + 40.0, min(1000.0, max_y))
                self.window_center_x = max(60.0, min(940.0, (self.win_min_x + self.win_max_x) * 0.5))
                self.window_center_y = max(90.0, min(910.0, (self.win_min_y + self.win_max_y) * 0.5))
        except Exception:
            pass
        return self.window_center_x, self.window_center_y

    def clamp_point_to_pinned_window(self, x: float, y: float) -> tuple[float, float]:
        """Guarantees scrolls & relative actions stay strictly inside the pinned app's tiled half-screen pane
        (e.g. never hitting Antigravity on x=0..500 when Google Chrome is tiled on x=500..1000)."""
        if not self.pinned_app:
            return x, y
        # Default center `(500, 500)` or any coordinate outside the pinned window snaps cleanly to the pinned window!
        if (abs(x - 500.0) <= 12.0 and abs(y - 500.0) <= 12.0) or x < (self.win_min_x + 16.0) or x > (self.win_max_x - 16.0):
            return self.window_center_x, max(self.win_min_y + 80.0, min(self.win_max_y - 40.0, y))
        cy = max(self.win_min_y + 60.0, min(self.win_max_y - 30.0, y))
        return x, cy

    def format_for_prompt(self) -> str:
        if not self.pinned_app:
            return "ACTIVE WORKSPACE LOCK: None yet (will auto-lock onto the first app/browser you open or focus)."
        return (
            f"ACTIVE WORKSPACE LOCK: PINNED TO '{self.pinned_app}' "
            f"(window center ~({int(self.window_center_x)},{int(self.window_center_y)})). "
            f"Stay strictly inside '{self.pinned_app}' for all clicks, searches, URLs, and scrolls unless the user explicitly asks to switch apps!"
        )
