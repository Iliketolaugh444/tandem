from __future__ import annotations

import asyncio
import json
import os
from pathlib import Path
import re
import sys
from typing import Any
import xml.etree.ElementTree as ET

from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client

from .bridge_client import BridgeClient
from .builtin_browser_mcp import BROWSER_ALIASES, BuiltinBrowserController, load_preferred_browser
from .config import REPO_ROOT, USER_TANDEM_DIR


MCP_REGISTRY_PATH = USER_TANDEM_DIR / "mcp_servers.json"
CUSTOM_MCPS_DIR = USER_TANDEM_DIR / "custom_mcps"


class MCPHub:
    """Packaged Dynamic MCP Client Hub & Voice-Driven App MCP Auto-Builder.
    - Ships pre-connected to `tandem-browser` (Chrome, Comet, Safari, Edge, Brave, Arc) out of the box.
    - Connects to any external stdio MCP server registered in `~/.tandem/mcp_servers.json`.
    - Dynamically synthesizes, handshake-verifies (`stdio_client` + `list_tools`), registers, and hot-loads
      custom native macOS App MCP bridges on voice command (e.g. DaVinci Resolve, Blender, VLC, Music, Safari, Edge, etc.)!"""

    def __init__(self, bridge: BridgeClient) -> None:
        self.bridge = bridge
        self.browser_ctrl = BuiltinBrowserController(bridge=bridge)
        self._ensure_registry()

    def _ensure_registry(self) -> None:
        USER_TANDEM_DIR.mkdir(parents=True, exist_ok=True)
        CUSTOM_MCPS_DIR.mkdir(parents=True, exist_ok=True)
        if not MCP_REGISTRY_PATH.exists():
            default_cfg = {
                "mcpServers": {
                    "tandem-browser": {
                        "command": sys.executable,
                        "args": ["-m", "tandem_core.builtin_browser_mcp"],
                        "env": {"PYTHONPATH": str(REPO_ROOT)},
                        "builtin": True,
                        "enabled": True,
                        "description": "Built-in multi-browser DOM & tab MCP (Chrome, Comet, Safari, Edge, Brave, Arc)",
                    }
                }
            }
            self._save_registry(default_cfg)

    def _load_registry(self) -> dict[str, Any]:
        try:
            data = json.loads(MCP_REGISTRY_PATH.read_text(encoding="utf-8"))
            if isinstance(data, dict) and isinstance(data.get("mcpServers"), dict):
                return data
        except Exception:
            pass
        return {"mcpServers": {}}

    def _save_registry(self, data: dict[str, Any]) -> None:
        MCP_REGISTRY_PATH.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        try:
            os.chmod(MCP_REGISTRY_PATH, 0o600)
        except OSError:
            pass

    def is_server_enabled(self, server_id: str) -> bool:
        reg = self._load_registry().get("mcpServers", {})
        spec = reg.get(server_id)
        if not isinstance(spec, dict):
            return server_id == "tandem-browser"
        return bool(spec.get("enabled", True))

    async def set_server_enabled(self, server_id: str, enabled: bool) -> dict[str, Any]:
        reg = self._load_registry()
        servers = reg.setdefault("mcpServers", {})
        if server_id not in servers:
            return {"success": False, "error": f"MCP server '{server_id}' not found."}
        servers[server_id]["enabled"] = bool(enabled)
        self._save_registry(reg)
        await self.sync_hud_badge()
        return {"success": True, "server_id": server_id, "enabled": bool(enabled)}

    async def sync_hud_badge(self) -> None:
        reg = self._load_registry().get("mcpServers", {})
        live_servers = [k for k, v in reg.items() if isinstance(v, dict) and bool(v.get("enabled", True))]
        count = len(live_servers)
        pref_b = load_preferred_browser()
        b_tag = pref_b.upper().replace("GOOGLE ", "").replace("MICROSOFT ", "") if pref_b != "auto" else "AUTO"
        browser_on = "tandem-browser" in live_servers
        extras = [k.replace("-mcp", "").upper() for k in live_servers if k != "tandem-browser"]
        if count == 0:
            summary = "ALL PAUSED (CPU SAVER)"
        elif browser_on:
            summary = f"BROWSER({b_tag})" + (f" + {','.join(extras[:2])}" if extras else "")
        else:
            summary = ",".join(extras[:3])
        try:
            await self.bridge.call("set_modes", {"mcp_count": count, "mcp_summary": summary[:36]})
        except Exception:
            pass

    async def list_servers_and_tools(self) -> dict[str, Any]:
        reg = self._load_registry().get("mcpServers", {})
        servers_out: dict[str, Any] = {}
        for name, spec in reg.items():
            is_on = bool(spec.get("enabled", True)) if isinstance(spec, dict) else True
            if name == "tandem-browser":
                servers_out[name] = {
                    "active": is_on,
                    "enabled": is_on,
                    "preferred_browser": load_preferred_browser(),
                    "tools": [
                        "browser_set_target",
                        "browser_get_state",
                        "browser_open_url",
                        "browser_switch_tab",
                        "browser_query_dom",
                        "browser_click",
                        "browser_fill",
                        "browser_navigate",
                    ],
                }
            else:
                tools = spec.get("cached_tools") or []
                servers_out[name] = {
                    "active": is_on,
                    "enabled": is_on,
                    "command": spec.get("command"),
                    "description": spec.get("description", ""),
                    "tools": tools,
                }
        return {"success": True, "server_count": len(servers_out), "servers": servers_out}

    async def call_tool(self, server_name: str, tool_name: str, arguments_json: str = "{}") -> dict[str, Any]:
        """Executes a tool on any connected MCP server (with <25ms in-process fast-path for `tandem-browser`)."""
        try:
            args = json.loads(arguments_json) if isinstance(arguments_json, str) and arguments_json.strip() else (
                arguments_json if isinstance(arguments_json, dict) else {}
            )
        except Exception as exc:
            return {"success": False, "error": f"Invalid arguments_json: {exc}"}

        srv = server_name.strip().lower()
        tname = tool_name.strip()

        # In-process <25ms fast-path for packaged `tandem-browser` MCP
        if srv in ("tandem-browser", "browser", "") and tname.startswith("browser_"):
            if not self.is_server_enabled("tandem-browser"):
                return {
                    "success": False,
                    "error": "Browser MCP ('tandem-browser') is currently toggled OFF in the MCP Manager (CPU Saver). Toggle it ON or ask Tandem to enable Browser MCP.",
                }
            if tname == "browser_set_target":
                res = await self.browser_ctrl.set_target(
                    browser=str(args.get("browser", "Google Chrome")),
                    ensure_open=bool(args.get("ensure_open", True)),
                )
                await self.sync_hud_badge()
                return res
            if tname == "browser_get_state":
                return await self.browser_ctrl.get_state(browser=str(args.get("browser", "")))
            if tname == "browser_open_url":
                return await self.browser_ctrl.open_url(url=str(args.get("url", "")), browser=str(args.get("browser", "")))
            if tname == "browser_switch_tab":
                return await self.browser_ctrl.switch_tab(tab_query=str(args.get("tab_query", "")), browser=str(args.get("browser", "")))
            if tname == "browser_query_dom":
                return await self.browser_ctrl.query_dom(
                    filter_text=str(args.get("filter_text", "")),
                    browser=str(args.get("browser", "")),
                    max_nodes=int(args.get("max_nodes", 120)),
                )
            if tname == "browser_click":
                return await self.browser_ctrl.click(
                    target_text=str(args.get("target_text", "")),
                    near_text=str(args.get("near_text", "")),
                    role_filter=str(args.get("role_filter", "")),
                    browser=str(args.get("browser", "")),
                )
            if tname == "browser_fill":
                return await self.browser_ctrl.fill(
                    field_text=str(args.get("field_text", "")),
                    value=str(args.get("value", "")),
                    submit=bool(args.get("submit", False)),
                    browser=str(args.get("browser", "")),
                )
            if tname == "browser_navigate":
                return await self.browser_ctrl.navigate(action=str(args.get("action", "reload")), browser=str(args.get("browser", "")))

        reg = self._load_registry().get("mcpServers", {})
        matched_key = next((k for k in reg.keys() if k.lower() == srv or srv in k.lower()), None)
        if not matched_key:
            return {
                "success": False,
                "error": f"MCP server '{server_name}' is not connected yet. Call `connect_or_build_app_mcp` first.",
                "available_servers": list(reg.keys()),
            }

        spec = reg[matched_key]
        if not bool(spec.get("enabled", True)):
            return {
                "success": False,
                "error": f"MCP server '{matched_key}' is currently toggled OFF (CPU Saver mode). Toggle it ON in the 🔌 MCP panel first.",
            }
        params = StdioServerParameters(
            command=str(spec["command"]),
            args=[str(a) for a in (spec.get("args") or [])],
            env={**os.environ, **(spec.get("env") or {})},
        )
        try:
            async with stdio_client(params) as (read_stream, write_stream):
                async with ClientSession(read_stream, write_stream) as session:
                    await asyncio.wait_for(session.initialize(), timeout=8.0)
                    call_res = await asyncio.wait_for(session.call_tool(tname, arguments=args), timeout=20.0)
                    texts = [
                        getattr(c, "text", "")
                        for c in (call_res.content or [])
                        if getattr(c, "text", None)
                    ]
                    combined = "\n".join(texts).strip()
                    try:
                        parsed = json.loads(combined)
                        if isinstance(parsed, dict):
                            return parsed
                    except Exception:
                        pass
                    return {"success": not getattr(call_res, "isError", False), "server": matched_key, "output": combined}
        except Exception as exc:
            return {"success": False, "server": matched_key, "tool": tname, "error": str(exc)}

    async def connect_or_build_app_mcp(
        self,
        target_app: str,
        custom_command: str = "",
        custom_args_json: str = "[]",
    ) -> dict[str, Any]:
        """Connects an existing MCP server, switches the packaged Browser MCP to a specific browser
        (Chrome, Safari, Edge, Comet, Brave, Arc), OR synthesizes & verifies a brand-new native macOS
        MCP bridge (`~/.tandem/custom_mcps/<app>_mcp.py`) for any installed app (e.g. DaVinci Resolve, Blender, VLC, Music)!"""
        clean = target_app.strip()
        if not clean:
            return {"success": False, "error": "target_app is required."}

        low = clean.lower()

        # 1. Instant Browser MCP Switch (Google Chrome, Safari, Microsoft Edge, Comet, Brave, Arc, Firefox)
        if low in BROWSER_ALIASES or any(b in low for b in ("chrome", "safari", "edge", "comet", "brave", "arc", "firefox")):
            b_key = next((k for k in BROWSER_ALIASES if k != "auto" and k in low), low)
            res = await self.browser_ctrl.set_target(browser=b_key, ensure_open=True)
            await self.sync_hud_badge()
            return {
                **res,
                "mcp_server": "tandem-browser",
                "ready_tools": [
                    "browser_get_state",
                    "browser_open_url",
                    "browser_switch_tab",
                    "browser_query_dom",
                    "browser_click",
                    "browser_fill",
                    "browser_navigate",
                ],
            }

        slug = re.sub(r"[^a-z0-9]+", "_", low).strip("_") or "custom_app"
        server_id = f"{slug}-mcp"

        # 2. Explicit user-supplied external MCP stdio command (e.g. `npx -y ...` or `uvx ...`)
        if custom_command.strip():
            parsed_args = json.loads(custom_args_json) if custom_args_json.strip() else []
            return await self._register_and_verify_stdio_server(
                server_id=server_id,
                command=custom_command.strip(),
                args=parsed_args if isinstance(parsed_args, list) else [],
                env={},
                description=f"External MCP server for {clean}",
            )

        # 3. Synthesize a self-contained, verified Python `MCPServer` tailored to the installed macOS app!
        script_path = CUSTOM_MCPS_DIR / f"{slug}_mcp.py"
        code = self._build_native_app_mcp_source(app_name=clean, slug=slug)
        script_path.write_text(code, encoding="utf-8")
        try:
            os.chmod(script_path, 0o700)
        except OSError:
            pass

        verify_res = await self._register_and_verify_stdio_server(
            server_id=server_id,
            command=sys.executable,
            args=[str(script_path)],
            env={"PYTHONPATH": str(REPO_ROOT)},
            description=self._describe_synthesized_mcp(app_name=clean, slug=slug),
        )
        verify_res["generated_mcp_script"] = str(script_path)
        return verify_res

    async def _register_and_verify_stdio_server(
        self,
        server_id: str,
        command: str,
        args: list[str],
        env: dict[str, str],
        description: str,
    ) -> dict[str, Any]:
        params = StdioServerParameters(
            command=command,
            args=args,
            env={**os.environ, **env},
        )
        try:
            async with stdio_client(params) as (read_stream, write_stream):
                async with ClientSession(read_stream, write_stream) as session:
                    await asyncio.wait_for(session.initialize(), timeout=8.0)
                    listed = await asyncio.wait_for(session.list_tools(), timeout=8.0)
                    tool_names = [t.name for t in (listed.tools or [])]
        except Exception as exc:
            return {"success": False, "server_id": server_id, "error": f"MCP handshake failed: {exc}"}

        reg = self._load_registry()
        reg.setdefault("mcpServers", {})[server_id] = {
            "command": command,
            "args": args,
            "env": env,
            "enabled": True,
            "description": description,
            "cached_tools": tool_names,
        }
        self._save_registry(reg)
        await self.sync_hud_badge()
        return {
            "success": True,
            "server_id": server_id,
            "tool_count": len(tool_names),
            "tools": tool_names,
            "message": f"Connected & verified '{server_id}' with {len(tool_names)} live MCP tools: {', '.join(tool_names)}",
        }

    @staticmethod
    def _inspect_app_sdef_summary(app_name: str) -> tuple[bool, list[str]]:
        """Inspects `/Applications/<App>.app/Contents/Resources/*.sdef` to discover native AppleEvents/OSA
        scripting commands & classes supported by the installed macOS app."""
        from .software_manager import SoftwareManager

        app_bundle = SoftwareManager.find_installed_app(app_name)
        if app_bundle is None:
            return False, []
        res_dir = app_bundle / "Contents" / "Resources"
        if not res_dir.exists():
            return False, []
        sdef_files = list(res_dir.glob("*.sdef"))
        if not sdef_files:
            return False, []
        discovered: list[str] = []
        try:
            tree = ET.parse(sdef_files[0])
            for elem in tree.getroot().iter():
                tag = elem.tag.split("}")[-1]
                if tag in ("command", "class"):
                    nm = (elem.attrib.get("name") or "").strip()
                    if nm and nm not in discovered and len(nm) <= 36:
                        discovered.append(f"{nm} ({tag})")
                if len(discovered) >= 24:
                    break
        except Exception:
            return True, []
        return True, discovered

    def _describe_synthesized_mcp(self, app_name: str, slug: str) -> str:
        if "blender" in slug:
            return f"Deep Blender 3D `bpy` Python Scene & Procedural Modeling MCP (Live port 47788 + Presets + Render + UI)"
        if "resolve" in slug or "davinci" in slug:
            return f"Deep DaVinci Resolve Scripting API (`DaVinciResolveScript`) + Workspace & Timeline MCP"
        has_sdef, cmds = self._inspect_app_sdef_summary(app_name)
        if has_sdef:
            return f"Native macOS SDEF Scripting Dictionary ({len(cmds)} classes/commands) + Menu & Accessibility MCP for {app_name}"
        return f"Native macOS Menu-Bar, 5-State Window & Semantic Accessibility MCP for {app_name}"

    def _build_native_app_mcp_source(self, app_name: str, slug: str) -> str:
        """Generates a deep, domain-aware Python `MCPServer` tailored to the target macOS application:
        - **Blender**: Writes a live non-blocking `bpy.app.timers` localhost bridge (`127.0.0.1:47788`) + 1-call `bpy`
          3D Python execution + instant procedural 3D presets (`house`, `studio_set`, `cyberpunk_room`) + EEVEE render!
        - **DaVinci Resolve**: Wires Blackmagic's official `DaVinciResolveScript` Python API + Menu fallback!
        - **Scriptable macOS Apps (`.sdef`)**: Introspects `.sdef` XML dictionary commands/classes and exposes native scripting!
        - **All Apps**: Includes 5-state window control, full `AXMenuBar` inspection/execution, semantic click, and hotkeys!"""
        resolve_extra = ""
        blender_extra = ""
        sdef_extra = ""

        if "blender" in slug:
            CUSTOM_MCPS_DIR.mkdir(parents=True, exist_ok=True)
            listener_path = CUSTOM_MCPS_DIR / "_blender_live_listener.py"
            listener_code = '''import bpy
import io
import json
import socket
import traceback
from contextlib import redirect_stdout

HOST = "127.0.0.1"
PORT = 47788

_srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
_srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
try:
    _srv.bind((HOST, PORT))
    _srv.listen(4)
    _srv.setblocking(False)
except OSError:
    _srv = None

def _poll_tandem_bpy():
    if _srv is None:
        return None
    try:
        conn, _ = _srv.accept()
    except BlockingIOError:
        return 0.08
    except Exception:
        return 0.2
    try:
        conn.settimeout(3.0)
        chunks = []
        while True:
            data = conn.recv(65536)
            if not data:
                break
            chunks.append(data)
            if b"\\n" in data:
                break
        req = json.loads(b"".join(chunks).decode("utf-8", errors="replace").strip() or "{}")
        code = req.get("code", "")
        buf = io.StringIO()
        ns = {"bpy": bpy, "__name__": "__main__"}
        with redirect_stdout(buf):
            if code:
                exec(compile(code, "<tandem_bpy>", "exec"), ns, ns)
        for win in bpy.context.window_manager.windows:
            for area in win.screen.areas:
                area.tag_redraw()
        objs = [{"name": o.name, "type": o.type, "location": [round(v, 2) for v in o.location]} for o in bpy.data.objects]
        resp = {"success": True, "stdout": buf.getvalue()[:4000], "object_count": len(objs), "objects": objs[:40]}
    except Exception as exc:
        resp = {"success": False, "error": str(exc), "traceback": traceback.format_exc()[-1500:]}
    try:
        conn.sendall((json.dumps(resp) + "\\n").encode("utf-8"))
    except Exception:
        pass
    finally:
        conn.close()
    return 0.08

if _srv is not None:
    bpy.app.timers.register(_poll_tandem_bpy, first_interval=0.1, persistent=True)
'''
            listener_path.write_text(listener_code, encoding="utf-8")

            blender_extra = f'''
import os
import socket
import subprocess

BLENDER_BIN = "/Applications/Blender.app/Contents/MacOS/Blender"
LISTENER_SCRIPT = {json.dumps(str(listener_path))}
BPY_PORT = 47788

def _send_bpy_sync(code: str, timeout: float = 12.0) -> dict | None:
    try:
        with socket.create_connection(("127.0.0.1", BPY_PORT), timeout=0.6) as s:
            s.settimeout(timeout)
            s.sendall((json.dumps({{"code": code}}) + "\\n").encode("utf-8"))
            buf = b""
            while not buf.endswith(b"\\n"):
                chunk = s.recv(65536)
                if not chunk:
                    break
                buf += chunk
            return json.loads(buf.decode("utf-8", errors="replace").strip())
    except Exception:
        return None

async def _ensure_blender_bpy_bridge() -> bool:
    probe = await asyncio.to_thread(_send_bpy_sync, "pass")
    if probe and probe.get("success"):
        return True
    if not os.path.exists(BLENDER_BIN):
        return False
    # If regular Dock Blender was open without the live listener port, launch a live listener instance (or attach)
    subprocess.Popen(
        [BLENDER_BIN, "-P", LISTENER_SCRIPT],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    for _ in range(28):
        await asyncio.sleep(0.25)
        probe = await asyncio.to_thread(_send_bpy_sync, "pass")
        if probe and probe.get("success"):
            b = await _bridge()
            await b.call("manage_window", {{"app_name": "Blender", "action": "open_or_focus", "foreground": True}})
            return True
    return False

@mcp.tool(name="blender_inspect_3d_scene", description="Inspect all 3D objects, meshes, lights, cameras, and materials currently inside the live Blender scene via `bpy` (0 screenshots needed!).")
async def blender_inspect_3d_scene() -> str:
    ok = await _ensure_blender_bpy_bridge()
    if not ok:
        return json.dumps({{"success": False, "error": "Blender.app not found at /Applications/Blender.app or bridge failed to start."}})
    code = """
import bpy, json
mats = [m.name for m in bpy.data.materials]
cam = bpy.context.scene.camera.name if bpy.context.scene.camera else None
print(json.dumps({{"scene": bpy.context.scene.name, "engine": bpy.context.scene.render.engine, "camera": cam, "materials": mats}}))
"""
    res = await asyncio.to_thread(_send_bpy_sync, code)
    return json.dumps(res or {{"success": False}}, indent=2)

@mcp.tool(name="blender_execute_bpy_python", description="Execute full `import bpy, bmesh, math` 3D modeling, materials, lighting, camera, or animation Python code directly inside the live Blender 3D viewport in ONE single tool call (<150ms, zero multi-step rate-limit burn!).")
async def blender_execute_bpy_python(python_code: str) -> str:
    ok = await _ensure_blender_bpy_bridge()
    if not ok:
        return json.dumps({{"success": False, "error": "Could not connect to live Blender bpy bridge."}})
    res = await asyncio.to_thread(_send_bpy_sync, python_code, 20.0)
    return json.dumps(res or {{"success": False, "error": "No response from Blender bpy socket."}}, indent=2)

@mcp.tool(name="blender_build_3d_preset", description="Instantly construct a complete, lit, shaded 3D scene in Blender in <200ms (`preset_name`: `'house'`, `'studio_set'`, or `'cyberpunk_room'`).")
async def blender_build_3d_preset(preset_name: str = "house", clear_existing: bool = True) -> str:
    ok = await _ensure_blender_bpy_bridge()
    if not ok:
        return json.dumps({{"success": False, "error": "Could not start Blender.app."}})
    p = preset_name.strip().lower()
    code = f"""
import bpy, math

if {{repr(bool(clear_existing))}}:
    bpy.ops.object.select_all(action='SELECT')
    bpy.ops.object.delete(use_global=False)

def make_mat(name, rgba, metallic=0.0, roughness=0.5, emission=0.0):
    m = bpy.data.materials.new(name=name)
    m.use_nodes = True
    bsdf = m.node_tree.nodes.get("Principled BSDF")
    if bsdf:
        bsdf.inputs["Base Color"].default_value = rgba
        bsdf.inputs["Metallic"].default_value = metallic
        bsdf.inputs["Roughness"].default_value = roughness
        if emission > 0 and "Emission Color" in bsdf.inputs:
            bsdf.inputs["Emission Color"].default_value = rgba
            bsdf.inputs["Emission Strength"].default_value = emission
    return m

preset = {{repr(p)}}
if "studio" in preset or "stage" in preset or "set" in preset:
    # 3-Point Lit Comedy / Animation Studio Set
    bpy.ops.mesh.primitive_plane_add(size=18, location=(0, 0, 0))
    floor = bpy.context.active_object; floor.name = "Studio_Floor"
    floor.data.materials.append(make_mat("DarkStageMat", (0.04, 0.05, 0.08, 1), metallic=0.2, roughness=0.25))

    bpy.ops.mesh.primitive_cube_add(size=1, location=(0, 4.5, 2.5))
    wall = bpy.context.active_object; wall.name = "Backdrop_Wall"; wall.scale = (12, 0.25, 5)
    wall.data.materials.append(make_mat("BackdropMat", (0.08, 0.04, 0.16, 1), roughness=0.6))

    bpy.ops.mesh.primitive_cube_add(size=1, location=(0, 0.5, 0.55))
    desk = bpy.context.active_object; desk.name = "Host_Desk"; desk.scale = (3.4, 1.3, 1.1)
    desk.data.materials.append(make_mat("DeskMat", (0.14, 0.16, 0.22, 1), metallic=0.4, roughness=0.3))

    for idx, (lx, col) in enumerate([(-3.8, (0.0, 1.0, 0.62, 1)), (3.8, (0.68, 0.34, 1.0, 1))]):
        bpy.ops.mesh.primitive_cylinder_add(radius=0.12, depth=4.2, location=(lx, 4.1, 2.2))
        neon = bpy.context.active_object; neon.name = "Neon_Pillar_" + str(idx + 1)
        neon.data.materials.append(make_mat("NeonMat_" + str(idx), col, emission=6.5))
else:
    # Complete Stylized 3D House (Ground, Walls, Pitched Gable Roof, Chimney, Door, Porch, Glowing Windows, Sun & Camera!)
    bpy.ops.mesh.primitive_plane_add(size=24, location=(0, 0, 0))
    ground = bpy.context.active_object; ground.name = "Lawn_Ground"
    ground.data.materials.append(make_mat("GrassMat", (0.10, 0.34, 0.14, 1), roughness=0.85))

    bpy.ops.mesh.primitive_cube_add(size=1, location=(0, 0, 1.5))
    walls = bpy.context.active_object; walls.name = "House_Walls"; walls.scale = (4.6, 3.8, 3.0)
    walls.data.materials.append(make_mat("StuccoWalls", (0.88, 0.85, 0.78, 1), roughness=0.7))

    # Pitched 4-sided pyramid/gable roof via cone with 4 vertices rotated 45 deg
    bpy.ops.mesh.primitive_cone_add(vertices=4, radius1=3.95, radius2=0.0, depth=2.1, location=(0, 0, 4.05))
    roof = bpy.context.active_object; roof.name = "House_Roof"
    roof.rotation_euler[2] = math.radians(45)
    roof.scale = (1.08, 0.92, 1.0)
    roof.data.materials.append(make_mat("RoofTiles", (0.48, 0.14, 0.11, 1), roughness=0.65))

    bpy.ops.mesh.primitive_cube_add(size=1, location=(1.35, -0.7, 4.35))
    chimney = bpy.context.active_object; chimney.name = "Brick_Chimney"; chimney.scale = (0.65, 0.65, 1.6)
    chimney.data.materials.append(make_mat("BrickMat", (0.42, 0.16, 0.12, 1), roughness=0.8))

    bpy.ops.mesh.primitive_cube_add(size=1, location=(0, -1.92, 0.95))
    door = bpy.context.active_object; door.name = "Front_Door"; door.scale = (0.95, 0.14, 1.9)
    door.data.materials.append(make_mat("WoodDoor", (0.28, 0.15, 0.07, 1), roughness=0.55))

    win_mat = make_mat("WarmWindowGlow", (1.0, 0.86, 0.48, 1), roughness=0.15, emission=4.2)
    for wx in (-1.35, 1.35):
        bpy.ops.mesh.primitive_cube_add(size=1, location=(wx, -1.92, 1.65))
        w = bpy.context.active_object; w.name = "Window_" + str(wx); w.scale = (0.85, 0.12, 0.85)
        w.data.materials.append(win_mat)

bpy.ops.object.light_add(type='SUN', location=(6, -7, 10))
sun = bpy.context.active_object; sun.name = "Key_Sun"; sun.data.energy = 3.5
sun.rotation_euler = (math.radians(48), math.radians(15), math.radians(32))

bpy.ops.object.camera_add(location=(8.5, -9.5, 5.8), rotation=(math.radians(66), 0, math.radians(41)))
cam = bpy.context.active_object; cam.name = "Main_Camera"
bpy.context.scene.camera = cam

# Switch viewport shading to MATERIAL PREVIEW so colors & glowing windows show immediately!
for win in bpy.context.window_manager.windows:
    for area in win.screen.areas:
        if area.type == 'VIEW_3D':
            for space in area.spaces:
                if space.type == 'VIEW_3D':
                    space.shading.type = 'MATERIAL'
"""
    res = await asyncio.to_thread(_send_bpy_sync, code, 15.0)
    return json.dumps(res or {{"success": False}}, indent=2)

@mcp.tool(name="blender_render_preview", description="Render the current Blender 3D camera view to a PNG file on disk.")
async def blender_render_preview(output_path: str = "~/Desktop/Tandem_Blender_Render.png") -> str:
    ok = await _ensure_blender_bpy_bridge()
    if not ok:
        return json.dumps({{"success": False, "error": "Blender bridge not connected."}})
    dest = os.path.expanduser(output_path)
    code = f"""
import bpy
bpy.context.scene.render.filepath = {{repr(dest)}}
bpy.context.scene.render.resolution_x = 1280
bpy.context.scene.render.resolution_y = 720
bpy.ops.render.render(write_still=True)
print("RENDERED_TO:" + {{repr(dest)}})
"""
    res = await asyncio.to_thread(_send_bpy_sync, code, 35.0)
    return json.dumps({{**(res or {{}}), "saved_to": dest}}, indent=2)
'''

        has_sdef, sdef_cmds = self._inspect_app_sdef_summary(app_name)
        if has_sdef:
            cmds_doc = ", ".join(sdef_cmds[:16]) if sdef_cmds else "standard AppleScript suite"
            sdef_extra = f'''
@mcp.tool(name=f"{{SLUG}}_run_sdef_script", description=f"Execute a native AppleScript command using {{APP_NAME}}'s discovered SDEF scripting dictionary ({cmds_doc}).")
async def app_run_sdef_script(applescript_body: str) -> str:
    b = await _bridge()
    body = applescript_body.strip()
    full_script = body if body.lower().startswith("tell application") else f'tell application {{json.dumps(APP_NAME)}}\\n{{body}}\\nend tell'
    res = await b.call("run_applescript", {{"script": full_script}})
    return json.dumps(res, indent=2)
'''

        if "resolve" in slug or "davinci" in slug:
            resolve_extra = '''
RESOLVE_MODULES = "/Library/Application Support/Blackmagic Design/DaVinci Resolve/Developer/Scripting/Modules"

def _get_resolve():
    if RESOLVE_MODULES not in sys.path:
        sys.path.append(RESOLVE_MODULES)
    import DaVinciResolveScript as dvr  # type: ignore
    return dvr.scriptapp("Resolve")

@mcp.tool(name="davinci_resolve_project_status", description="Connect to DaVinci Resolve Scripting API (if external scripting is enabled in Resolve Preferences > System > General) or fallback to live UI telemetry.")
async def davinci_resolve_project_status() -> str:
    try:
        res = _get_resolve()
        if res is not None:
            pm = res.GetProjectManager()
            proj = pm.GetCurrentProject() if pm else None
            tl = proj.GetCurrentTimeline() if proj else None
            return json.dumps({
                "success": True,
                "scripting_api_connected": True,
                "page": res.GetCurrentPage(),
                "project": proj.GetName() if proj else None,
                "timeline": tl.GetName() if tl else None,
            }, indent=2)
    except Exception as exc:
        api_err = str(exc)
    else:
        api_err = "Resolve not running or External Scripting set to None in Resolve Preferences > System > General."
    b = await _bridge()
    win = await b.call("list_windows", {"app_name": APP_NAME})
    return json.dumps({"success": True, "scripting_api_connected": False, "note": api_err, "window_state": win}, indent=2)

@mcp.tool(name="davinci_resolve_switch_page", description="Switch DaVinci Resolve workspace page: 'media', 'cut', 'edit', 'fusion', 'color', 'fairlight', or 'deliver'.")
async def davinci_resolve_switch_page(page: str) -> str:
    p = page.strip().lower()
    try:
        res = _get_resolve()
        if res is not None and res.OpenPage(p):
            return json.dumps({"success": True, "page": p, "via": "DaVinciResolveScript"})
    except Exception:
        pass
    # Fallback via DaVinci Resolve Workspace > Switch to Page menu!
    b = await _bridge()
    await b.call("manage_window", {"app_name": APP_NAME, "action": "open_or_focus", "foreground": True})
    m_res = await b.call("trigger_menu", {"app_name": APP_NAME, "menu_path": f"Workspace > Switch to Page > {p.title()}"})
    return json.dumps(m_res, indent=2)
'''

        return f'''from __future__ import annotations

import asyncio
import json
import sys
from mcp.server.mcpserver import MCPServer
from tandem_core.bridge_client import BridgeClient
from tandem_core.config import TandemConfig

APP_NAME = {json.dumps(app_name)}
SLUG = {json.dumps(slug)}

mcp = MCPServer(
    name=f"{{SLUG}}-mcp",
    title=f"Tandem Custom MCP Bridge for {{APP_NAME}}",
    description=f"Fast programmatic & Accessibility MCP control bridge for {{APP_NAME}} on macOS.",
    version="0.5.0",
)

_client: BridgeClient | None = None

async def _bridge() -> BridgeClient:
    global _client
    if _client is None:
        cfg = TandemConfig.from_env()
        _client = BridgeClient(host=cfg.bridge_host, port=cfg.bridge_port)
    if not _client.is_connected:
        await _client.ensure_host_running_and_connect(subscribe_events=False, auto_launch_host=True)
    return _client

@mcp.tool(name=f"{{SLUG}}_launch_or_focus", description=f"Launch, unminimize, or restore {{APP_NAME}} and return its live 5-state window telemetry.")
async def app_launch_or_focus() -> str:
    b = await _bridge()
    res = await b.call("manage_window", {{"app_name": APP_NAME, "action": "open_or_focus", "foreground": True}})
    return json.dumps(res, indent=2)

@mcp.tool(name=f"{{SLUG}}_list_menus", description=f"List all live macOS Menu Bar menus and commands inside {{APP_NAME}}.")
async def app_list_menus() -> str:
    b = await _bridge()
    res = await b.call("list_menus", {{"app_name": APP_NAME, "max_items": 40}})
    return json.dumps(res, indent=2)

@mcp.tool(name=f"{{SLUG}}_run_menu_command", description=f"Execute any Menu Bar command inside {{APP_NAME}}, e.g. 'File > New Project' or 'Playback > Play/Stop'.")
async def app_run_menu_command(menu_path: str) -> str:
    b = await _bridge()
    await b.call("manage_window", {{"app_name": APP_NAME, "action": "open_or_focus", "foreground": True}})
    res = await b.call("trigger_menu", {{"app_name": APP_NAME, "menu_path": menu_path}})
    return json.dumps(res, indent=2)

@mcp.tool(name=f"{{SLUG}}_click_control", description=f"Click any button, tab, or tool inside {{APP_NAME}} by its label (`target_text`).")
async def app_click_control(target_text: str, near_text: str = "") -> str:
    b = await _bridge()
    res = await b.call("click_by_text", {{"target_text": target_text, "near_text": near_text, "app_name": APP_NAME, "hardware_click": True}})
    return json.dumps(res, indent=2)

@mcp.tool(name=f"{{SLUG}}_send_shortcut", description=f"Send a keyboard shortcut chord (e.g. 'space', 'cmd+s', 'cmd+z') to {{APP_NAME}}.")
async def app_send_shortcut(hotkey: str) -> str:
    b = await _bridge()
    await b.call("manage_window", {{"app_name": APP_NAME, "action": "open_or_focus", "foreground": True}})
    res = await b.call("press_hotkey", {{"chord": hotkey}})
    return json.dumps(res, indent=2)
{resolve_extra}
{blender_extra}
{sdef_extra}
if __name__ == "__main__":
    mcp.run(transport="stdio")
'''
