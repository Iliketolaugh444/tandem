from __future__ import annotations

import asyncio
import base64
import io
import json
import subprocess
import uuid
from pathlib import Path
from typing import Any, Awaitable, Callable

import numpy as np
from PIL import Image

from .config import REPO_ROOT, USER_TANDEM_DIR

EventCallback = Callable[[str, dict[str, Any]], Awaitable[None]]


class BridgeClient:
    """High-speed async NDJSON IPC client talking to Swift `TandemHost` on `127.0.0.1:47777`.
    Includes automatic token authentication, concurrent RPC futures, event streaming,
    and graceful pure-Python macOS fallbacks when running headless tests."""

    def __init__(self, host: str = "127.0.0.1", port: int = 47777) -> None:
        self.host = host
        self.port = port
        self._reader: asyncio.StreamReader | None = None
        self._writer: asyncio.StreamWriter | None = None
        self._pending: dict[str, asyncio.Future[dict[str, Any]]] = {}
        self._read_task: asyncio.Task[None] | None = None
        self._event_handlers: list[EventCallback] = []
        self._connected = False
        self._write_lock = asyncio.Lock()
        self._fallback_prev_sig: np.ndarray | None = None

    @property
    def is_connected(self) -> bool:
        return self._connected and self._writer is not None

    def on_event(self, callback: EventCallback) -> None:
        self._event_handlers.append(callback)

    def _load_bridge_token(self) -> tuple[str, int, str]:
        meta_path = USER_TANDEM_DIR / "bridge.json"
        token_path = USER_TANDEM_DIR / "bridge.token"
        host = self.host
        port = self.port
        if meta_path.exists():
            try:
                meta = json.loads(meta_path.read_text(encoding="utf-8"))
                host = str(meta.get("host", host))
                if self.port == 47777:
                    port = int(meta.get("port", port))
                tp = meta.get("token_path")
                if tp:
                    token_path = Path(tp)
            except Exception:
                pass
        token = ""
        if token_path.exists():
            token = token_path.read_text(encoding="utf-8").strip()
        return host, port, token

    async def ensure_host_running_and_connect(
        self,
        subscribe_events: bool = True,
        auto_launch_host: bool = True,
        timeout: float = 8.0,
    ) -> bool:
        if self.is_connected:
            return True

        if await self._try_connect(subscribe_events=subscribe_events):
            return True

        if not auto_launch_host:
            return False

        # Auto-launch compiled Tandem.app or release binary
        app_binary = REPO_ROOT / "dist" / "Tandem.app" / "Contents" / "MacOS" / "TandemHost"
        spm_binary = REPO_ROOT / "macos-host" / ".build" / "release" / "TandemHost"
        binary = app_binary if app_binary.exists() else spm_binary
        if binary.exists():
            subprocess.Popen(
                [str(binary)],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
            deadline = asyncio.get_running_loop().time() + timeout
            while asyncio.get_running_loop().time() < deadline:
                await asyncio.sleep(0.25)
                if await self._try_connect(subscribe_events=subscribe_events):
                    return True
        return False

    async def _try_connect(self, subscribe_events: bool) -> bool:
        host, port, token = self._load_bridge_token()
        if not token:
            return False

        ports_to_try = [port]
        if 47777 not in ports_to_try:
            ports_to_try.append(47777)

        for candidate_port in ports_to_try:
            try:
                reader, writer = await asyncio.wait_for(
                    asyncio.open_connection(host, candidate_port, limit=8 * 1024 * 1024),
                    timeout=1.5,
                )
                self._reader = reader
                self._writer = writer
                self._connected = True
                self._read_task = asyncio.create_task(self._reader_loop())

                res = await self.call(
                    "auth",
                    {"token": token, "subscribe_events": subscribe_events},
                    timeout=2.5,
                )
                if res.get("authenticated"):
                    return True
            except Exception:
                await self.close()
        return False

    async def close(self) -> None:
        self._connected = False
        if self._read_task and not self._read_task.done():
            self._read_task.cancel()
        if self._writer:
            try:
                self._writer.close()
                await self._writer.wait_closed()
            except Exception:
                pass
        self._reader = None
        self._writer = None
        for fut in self._pending.values():
            if not fut.done():
                fut.cancel()
        self._pending.clear()

    async def _reader_loop(self) -> None:
        assert self._reader is not None
        try:
            while self._connected:
                line = await self._reader.readline()
                if not line:
                    break
                try:
                    msg = json.loads(line.decode("utf-8"))
                except Exception:
                    continue

                if msg.get("kind") == "event":
                    ev_type = str(msg.get("event", ""))
                    payload = msg.get("payload") or {}
                    for handler in self._event_handlers:
                        asyncio.create_task(self._safe_dispatch(handler, ev_type, payload))
                elif "id" in msg:
                    req_id = str(msg["id"])
                    fut = self._pending.pop(req_id, None)
                    if fut and not fut.done():
                        if msg.get("ok", False):
                            fut.set_result(msg.get("result") or {})
                        else:
                            fut.set_exception(RuntimeError(str(msg.get("error", "Bridge RPC error"))))
        except asyncio.CancelledError:
            pass
        finally:
            self._connected = False

    @staticmethod
    async def _safe_dispatch(handler: EventCallback, ev_type: str, payload: dict[str, Any]) -> None:
        try:
            await handler(ev_type, payload)
        except Exception:
            pass

    async def call(self, method: str, params: dict[str, Any] | None = None, timeout: float = 15.0) -> dict[str, Any]:
        if not self.is_connected:
            return await self._fallback_headless_call(method, params or {})

        req_id = uuid.uuid4().hex[:12]
        loop = asyncio.get_running_loop()
        fut: asyncio.Future[dict[str, Any]] = loop.create_future()
        self._pending[req_id] = fut

        packet = json.dumps({"id": req_id, "method": method, "params": params or {}}) + "\n"
        async with self._write_lock:
            if not self._writer:
                self._pending.pop(req_id, None)
                return await self._fallback_headless_call(method, params or {})
            self._writer.write(packet.encode("utf-8"))
            await self._writer.drain()

        try:
            return await asyncio.wait_for(fut, timeout=timeout)
        except Exception:
            self._pending.pop(req_id, None)
            raise

    # MARK: - Graceful Headless Fallback (when Swift HUD is not running)

    async def _fallback_headless_call(self, method: str, params: dict[str, Any]) -> dict[str, Any]:
        if method in ("ping", "get_status"):
            return {
                "feedback_mode": "copilot",
                "control_mode": "split",
                "mic_mode": "muted",
                "brain_status": "HEADLESS_FALLBACK",
                "host_connected": False,
                "screen_width": 1920,
                "screen_height": 1080,
            }

        if method == "run_applescript":
            script = str(params.get("script", ""))
            proc = await asyncio.create_subprocess_exec(
                "/usr/bin/osascript", "-e", script,
                stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.PIPE,
            )
            out, err = await proc.communicate()
            ok = proc.returncode == 0
            return {
                "success": ok,
                "output": (out if ok else err).decode("utf-8", errors="replace").strip(),
            }

        if method == "capture_frame":
            tmp_file = Path("/tmp/tandem_fallback_frame.jpg")
            proc = await asyncio.create_subprocess_exec(
                "/usr/sbin/screencapture", "-x", "-t", "jpg", str(tmp_file),
                stdout=asyncio.subprocess.DEVNULL,
                stderr=asyncio.subprocess.DEVNULL,
            )
            await proc.communicate()
            if not tmp_file.exists():
                return {"skipped": True, "permission_granted": False, "error": "Screen capture unavailable"}
            img = Image.open(tmp_file).convert("RGB")
            orig_w, orig_h = img.size
            max_dim = int(params.get("max_dimension", 1024))
            img.thumbnail((max_dim, max_dim))
            small = np.asarray(img.resize((32, 32)), dtype=np.int16)
            diff_pct = 100.0
            force = bool(params.get("force", False))
            threshold = float(params.get("diff_threshold", 1.0))
            if self._fallback_prev_sig is not None:
                diff_pct = float(np.mean(np.abs(small - self._fallback_prev_sig)) / 255.0 * 100.0)
                if not force and diff_pct < threshold:
                    return {"skipped": True, "diff_percent": diff_pct, "permission_granted": True}
            self._fallback_prev_sig = small
            buf = io.BytesIO()
            img.save(buf, format="JPEG", quality=72)
            return {
                "skipped": False,
                "diff_percent": diff_pct,
                "jpeg_base64": base64.b64encode(buf.getvalue()).decode("ascii"),
                "width": img.width,
                "height": img.height,
                "screen_width": orig_w,
                "screen_height": orig_h,
                "permission_granted": True,
            }

        return {"success": True, "headless_noop": True, "method": method}
