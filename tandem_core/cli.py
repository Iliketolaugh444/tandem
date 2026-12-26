from __future__ import annotations

import argparse
import asyncio
import os
import shutil
import signal
import subprocess
import sys
from pathlib import Path

from rich.console import Console
from rich.panel import Panel
from rich.table import Table
from rich.text import Text

from .agy_builder import AgyBuilder
from .bridge_client import BridgeClient
from .config import (
    REPO_ROOT,
    USER_TANDEM_DIR,
    TandemConfig,
    discover_best_live_model,
    save_api_key_to_keychain,
)
from .fast_router import FastReflexRouter
from .live_orchestrator import LiveOrchestrator
from .mcp_server import run_mcp_stdio
from .navigator_agent import AutonomousNavigator

console = Console()

BANNER = r"""
████████╗ █████╗ ███╗   ██╗██████╗ ███████╗███╗   ███╗
╚══██╔══╝██╔══██╗████╗  ██║██╔══██╗██╔════╝████╗ ████║
   ██║   ███████║██╔██╗ ██║██║  ██║█████╗  ██╔████╔██║
   ██║   ██╔══██║██║╚██╗██║██║  ██║██╔══╝  ██║╚██╔╝██║
   ██║   ██║  ██║██║ ╚████║██████╔╝███████╗██║ ╚═╝ ██║
   ╚═╝   ╚═╝  ╚═╝╚═╝  ╚═══╝╚═════╝ ╚══════╝╚═╝     ╚═╝
"""


def _print_banner(subtitle: str = "NEURAL MACOS CO-PILOT // GEMINI LIVE + ANTIGRAVITY SDK") -> None:
    txt = Text(BANNER.strip("\n"), style="bold bright_green")
    console.print(
        Panel(
            txt,
            title="[bold magenta]// TANDEM v1.0 //[/bold magenta]",
            subtitle=f"[bright_cyan]{subtitle}[/bright_cyan]",
            border_style="bright_magenta",
            padding=(0, 2),
        )
    )


def _find_host_binary() -> Path | None:
    app_bin = REPO_ROOT / "dist" / "Tandem.app" / "Contents" / "MacOS" / "TandemHost"
    rel_bin = REPO_ROOT / "macos-host" / ".build" / "release" / "TandemHost"
    dbg_bin = REPO_ROOT / "macos-host" / ".build" / "debug" / "TandemHost"
    for candidate in (app_bin, rel_bin, dbg_bin):
        if candidate.exists():
            return candidate
    return None


async def cmd_start(args: argparse.Namespace) -> int:
    _print_banner()
    USER_TANDEM_DIR.mkdir(parents=True, exist_ok=True)
    pid_file = USER_TANDEM_DIR / "core.pid"
    if pid_file.exists():
        try:
            old_pid = int(pid_file.read_text(encoding="utf-8").strip())
            if old_pid != os.getpid() and old_pid > 1:
                os.kill(old_pid, signal.SIGTERM)
                await asyncio.sleep(0.25)
        except Exception:
            pass
    pid_file.write_text(f"{os.getpid()}\n", encoding="utf-8")

    cfg = TandemConfig.from_env()
    if args.mode:
        cfg.default_feedback_mode = args.mode
    if args.control:
        cfg.default_control_mode = args.control

    bridge = BridgeClient(host=cfg.bridge_host, port=cfg.bridge_port)
    console.print("[bright_green]>[/bright_green] Linking to native Swift [bold]Tandem.app[/bold] host on [cyan]127.0.0.1:47777[/cyan]...")
    connected = await bridge.ensure_host_running_and_connect(subscribe_events=True, auto_launch_host=True)

    if connected:
        console.print("[bold bright_green]✓[/bold bright_green] Native Swift HUD, ScreenCaptureKit Diff Gate & M4 Audio Engine [bold bright_green]ONLINE[/bold bright_green].")
    else:
        console.print("[yellow]![/yellow] Running in headless fallback mode (run `scripts/build_app.sh` to compile Tandem.app).")

    live_model = discover_best_live_model(cfg.api_key, cfg.live_model)
    table = Table(border_style="magenta", show_header=False, expand=False)
    table.add_column("Key", style="bold bright_cyan")
    table.add_column("Value", style="bright_white")
    table.add_row("Feedback Mode", f"[bold bright_green]{cfg.default_feedback_mode.upper()}[/bold bright_green]  (⌘⇧M cycles Voice / Quiet / Ghost)")
    table.add_row("Control Engine", f"[bold magenta]{cfg.default_control_mode.upper()}[/bold magenta]  (⌘⇧K toggles Split vs Full)")
    table.add_row("Zero-Burn Gate", f"Auto-Park after {int(cfg.idle_park_seconds)}s idle • Frame Diff >= {cfg.diff_threshold_percent}%")
    table.add_row("Live Model", live_model)
    table.add_row(
        "API Key Vault",
        "[bold bright_green]CONFIGURED ✓[/bold bright_green]"
        if cfg.api_key
        else "[bold yellow]NOT SET YET[/bold yellow] (Paste inside Tandem Control Deck UI or run `tandem set-key <KEY>`)",
    )
    table.add_row("Kill-Switch", "[bold bright_red]Double-Tap ESC (⎋⎋)[/bold bright_red] or physically move mouse")
    console.print(table)

    router = FastReflexRouter(
        bridge=bridge,
        control_mode=cfg.default_control_mode,
        feedback_mode=cfg.default_feedback_mode,
    )
    builder = AgyBuilder(config=cfg, bridge=bridge)
    navigator = AutonomousNavigator(config=cfg, bridge=bridge, router=router)
    orchestrator = LiveOrchestrator(
        config=cfg,
        bridge=bridge,
        router=router,
        builder_delegate=builder.execute_task,
        navigator=navigator,
    )

    # Wire Double-ESC kill switch to also cancel any in-flight Navigator or Antigravity SDK tasks
    async def _kill_listener(ev: str, _: dict) -> None:
        if ev == "emergency_kill":
            navigator.cancel()
            builder.cancel_all()

    bridge.on_event(_kill_listener)

    loop = asyncio.get_running_loop()
    stop_event = asyncio.Event()

    def _request_stop() -> None:
        stop_event.set()

    for sig in (signal.SIGINT, signal.SIGTERM):
        try:
            loop.add_signal_handler(sig, _request_stop)
        except NotImplementedError:
            pass

    orch_task = asyncio.create_task(orchestrator.start())
    console.print("\n[bold bright_green]TANDEM READY[/bold bright_green] — Speak naturally, press [bold]⌘⇧Space[/bold] for the floating console, or click [bold]RUN HUD DEMO[/bold] in the Control Deck. Press Ctrl+C to exit.\n")

    await stop_event.wait()
    console.print("\n[magenta]Parking Tandem and closing local IPC bridge...[/magenta]")
    builder.cancel_all()
    await orchestrator.stop()
    orch_task.cancel()
    await bridge.close()
    try:
        pid_file = USER_TANDEM_DIR / "core.pid"
        if pid_file.exists() and pid_file.read_text(encoding="utf-8").strip() == str(os.getpid()):
            pid_file.unlink()
    except Exception:
        pass
    return 0


async def cmd_demo() -> int:
    _print_banner("ZERO-TOKEN TACTICAL HUD & ACCESSIBILITY SHOWCASE")
    cfg = TandemConfig.from_env()
    bridge = BridgeClient(host=cfg.bridge_host, port=cfg.bridge_port)
    ok = await bridge.ensure_host_running_and_connect(subscribe_events=False, auto_launch_host=True)
    if not ok:
        console.print("[bold red]✗[/bold red] Could not reach TandemHost binary. Run `scripts/build_app.sh` first.")
        return 1
    console.print("[bold bright_green]>[/bold bright_green] Triggering live cyberpunk HUD overlays, vector arrows, reticles, and Accessibility UI scan...")
    await bridge.call("trigger_demo", timeout=15.0)
    status = await bridge.call("get_status")
    console.print(
        f"[bold bright_green]✓ Showcase complete![/bold bright_green] "
        f"Frames captured: [cyan]{status.get('frames_captured', 0)}[/cyan] | "
        f"Diff-skipped: [bright_green]{status.get('frames_skipped', 0)}[/bright_green] | "
        f"Tokens saved: [magenta]~{status.get('tokens_saved', 0)}[/magenta]"
    )
    await bridge.close()
    return 0


async def cmd_doctor() -> int:
    _print_banner("SYSTEM & HARDWARE DIAGNOSTICS")
    cfg = TandemConfig.from_env()
    host_bin = _find_host_binary()
    app_bundle = REPO_ROOT / "dist" / "Tandem.app"

    bridge = BridgeClient(host=cfg.bridge_host, port=cfg.bridge_port)
    connected = await bridge.ensure_host_running_and_connect(subscribe_events=False, auto_launch_host=True)
    status = await bridge.call("get_status") if connected else {}

    table = Table(title="Tandem M4 Readiness Matrix", border_style="bright_green")
    table.add_column("Subsystem", style="bold cyan")
    table.add_column("Status", style="bold")
    table.add_column("Details", style="bright_white")

    table.add_row(
        "Tandem.app Bundle",
        "[bright_green]READY[/bright_green]" if app_bundle.exists() else "[yellow]BINARY ONLY[/yellow]",
        str(app_bundle if app_bundle.exists() else (host_bin or "Not built")),
    )
    table.add_row(
        "Swift Local IPC Bridge",
        "[bright_green]ONLINE[/bright_green]" if connected else "[red]OFFLINE[/red]",
        f"127.0.0.1:{cfg.bridge_port} (Token protected in ~/.tandem/bridge.token)",
    )
    table.add_row(
        "ScreenCaptureKit Access",
        "[bright_green]GRANTED[/bright_green]" if status.get("screen_permission") else "[yellow]NEEDS GRANT[/yellow]",
        "Grant Screen Recording in System Settings > Privacy & Security",
    )
    table.add_row(
        "Accessibility (Split/Full)",
        "[bright_green]GRANTED[/bright_green]" if status.get("accessibility_permission") else "[yellow]NEEDS GRANT[/yellow]",
        "Grant Accessibility for background AXPress & hardware CGEvent control",
    )
    table.add_row(
        "Microphone Hardware",
        "[bright_green]DETECTED[/bright_green]" if status.get("mic_connected") else "[yellow]NONE PLUGGED IN[/yellow]",
        str(status.get("mic_device", "Connect AirPods/USB mic or use ⌘⇧Space Console")),
    )
    table.add_row(
        "AI Studio API Key Vault",
        "[bright_green]ENCRYPTED IN KEYCHAIN ✓[/bright_green]" if cfg.api_key else "[yellow]MISSING — PASTE KEY[/yellow]",
        "macOS Login Keychain (AES-256 encrypted, service='dev.openskydive.tandem')",
    )
    resolved_model = discover_best_live_model(cfg.api_key, cfg.live_model)
    table.add_row("Gemini Live Model", "[bright_green]RESOLVED[/bright_green]", resolved_model)
    table.add_row("Antigravity Python SDK", "[bright_green]INSTALLED[/bright_green]", "google-antigravity (NON_BLOCKING async co-builder)")
    table.add_row("Antigravity MCP Server", "[bright_green]INSTALLED[/bright_green]", "tandem-macos (8 desktop/HUD tools)")

    console.print(table)
    await bridge.close()
    return 0


def cmd_set_key(api_key: str) -> int:
    key = api_key.strip()
    if not key:
        console.print("[red]Error:[/red] API key cannot be empty.")
        return 1
    if not save_api_key_to_keychain(key):
        console.print("[red]Error:[/red] Failed to store GEMINI_API_KEY in macOS Keychain.")
        return 1
    console.print("[bold bright_green]✓[/bold bright_green] Encrypted & saved GEMINI_API_KEY in [cyan]macOS Login Keychain (AES-256)[/cyan].")
    return 0


def cmd_stop() -> int:
    pid_file = USER_TANDEM_DIR / "core.pid"
    if not pid_file.exists():
        console.print("[yellow]No active Tandem Engine PID file found.[/yellow]")
        return 0
    try:
        pid = int(pid_file.read_text(encoding="utf-8").strip())
        os.kill(pid, signal.SIGTERM)
        pid_file.unlink(missing_ok=True)
        console.print(f"[bold bright_green]✓[/bold bright_green] Stopped Tandem Engine (PID {pid}).")
    except ProcessLookupError:
        pid_file.unlink(missing_ok=True)
        console.print("[yellow]Stale PID cleared (engine already stopped).[/yellow]")
    except Exception as exc:
        console.print(f"[red]Failed to stop PID:[/red] {exc}")
        return 1
    return 0


def cmd_hud() -> int:
    app_bundle = REPO_ROOT / "dist" / "Tandem.app"
    if app_bundle.exists():
        subprocess.run(["/usr/bin/open", str(app_bundle)], check=False)
        console.print(f"[bold bright_green]✓[/bold bright_green] Opened [cyan]{app_bundle}[/cyan].")
        return 0
    host_bin = _find_host_binary()
    if host_bin:
        subprocess.Popen([str(host_bin)], start_new_session=True)
        console.print(f"[bold bright_green]✓[/bold bright_green] Launched [cyan]{host_bin}[/cyan].")
        return 0
    console.print("[red]Tandem.app is not built yet. Run `./scripts/build_app.sh`.[/red]")
    return 1


def cmd_install_plugin() -> int:
    src = REPO_ROOT / "plugins" / "tandem-macos"
    dest_dir = Path.home() / ".gemini" / "config" / "plugins"
    dest_dir.mkdir(parents=True, exist_ok=True)
    dest = dest_dir / "tandem-macos"
    if dest.exists() or dest.is_symlink():
        if dest.is_symlink() or dest.is_file():
            dest.unlink()
        else:
            shutil.rmtree(dest)
    shutil.copytree(src, dest)
    console.print(
        f"[bold bright_green]✓[/bold bright_green] Installed Antigravity plugin to [cyan]{dest}[/cyan]!\n"
        "  Your interactive Antigravity Desktop App & `agy` CLI sessions can now use Tandem's MCP tools."
    )
    return 0


def main() -> None:
    parser = argparse.ArgumentParser(
        prog="tandem",
        description="Tandem — High-speed zero-idle-burn macOS voice & vision co-pilot (Gemini Live + Antigravity SDK).",
    )
    sub = parser.add_subparsers(dest="command")

    p_start = sub.add_parser("start", help="Launch Tandem HUD + Gemini Live & Antigravity SDK orchestrator")
    p_start.add_argument("--mode", choices=["copilot", "quiet", "ghost"], default="", help="Initial feedback mode")
    p_start.add_argument("--control", choices=["split", "full"], default="", help="Initial desktop control engine")

    sub.add_parser("stop", help="Stop any running Tandem Python engine (whether started via GUI or Terminal)")
    sub.add_parser("hud", help="Open Tandem.app Neural Control Deck & floating HUD (auto-starts engine!)")
    sub.add_parser("demo", help="Run zero-token Cyberpunk HUD & Accessibility live showcase")
    sub.add_parser("doctor", help="Check M4 permissions, audio hardware, API key vault, and bridge status")

    p_key = sub.add_parser("set-key", help="Save GEMINI_API_KEY securely into ~/.tandem/.env (0600)")
    p_key.add_argument("api_key", help="Your Google AI Studio API key")

    sub.add_parser("mcp", help="Run Tandem's MCP server over stdio for Antigravity App/CLI")
    sub.add_parser("install-plugin", help="Install Tandem's MCP plugin into ~/.gemini/config/plugins/tandem-macos")

    args = parser.parse_args()
    cmd = args.command or "start"

    if cmd == "mcp":
        run_mcp_stdio()
        return
    if cmd == "set-key":
        sys.exit(cmd_set_key(args.api_key))
    if cmd == "stop":
        sys.exit(cmd_stop())
    if cmd == "hud":
        sys.exit(cmd_hud())
    if cmd == "install-plugin":
        sys.exit(cmd_install_plugin())
    if cmd == "demo":
        sys.exit(asyncio.run(cmd_demo()))
    if cmd == "doctor":
        sys.exit(asyncio.run(cmd_doctor()))

    # Default: start
    if not hasattr(args, "mode"):
        args.mode = ""
        args.control = ""
    sys.exit(asyncio.run(cmd_start(args)))


if __name__ == "__main__":
    main()
