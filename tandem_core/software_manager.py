from __future__ import annotations

import asyncio
import json
import os
from pathlib import Path
import shutil
import tempfile
import urllib.request
from typing import Any, Awaitable, Callable


ProgressCallback = Callable[[str], Awaitable[None]]


class SoftwareManager:
    """Universal macOS Software & Filesystem Manager.
    Enables Tandem to check, search, download, install, and launch ANY macOS application or CLI package
    (via Homebrew casks/formulae or direct `.dmg` / `.zip` archive extraction into `/Applications` or `~/Applications`),
    as well as read/write/organize files across the user's Mac like a human power user."""

    BREW_PATHS = (
        "/opt/homebrew/bin/brew",
        "/usr/local/bin/brew",
    )

    @classmethod
    def find_brew(cls) -> str | None:
        for p in cls.BREW_PATHS:
            if os.path.isfile(p) and os.access(p, os.X_OK):
                return p
        return shutil.which("brew")

    @staticmethod
    def find_installed_app(app_query: str) -> Path | None:
        """Checks `/Applications`, `~/Applications`, and `/System/Applications` for a matching `.app` bundle."""
        needle = app_query.strip().lower().removesuffix(".app")
        if not needle:
            return None

        app_dirs = [
            Path("/Applications"),
            Path.home() / "Applications",
            Path("/System/Applications"),
            Path("/System/Applications/Utilities"),
        ]
        partial_hit: Path | None = None
        for d in app_dirs:
            if not d.exists():
                continue
            try:
                for entry in d.iterdir():
                    if entry.suffix.lower() != ".app":
                        continue
                    stem = entry.stem.lower()
                    if stem == needle:
                        return entry
                    if partial_hit is None and needle in stem:
                        partial_hit = entry
            except OSError:
                continue
        return partial_hit

    @classmethod
    async def check_or_search_software(cls, query: str) -> dict[str, Any]:
        q = query.strip()
        if not q:
            return {"success": False, "error": "Application or package query is required."}

        installed_app = cls.find_installed_app(q)
        cli_bin = shutil.which(q.lower().replace(" ", "-")) or shutil.which(q)
        brew = cls.find_brew()

        brew_casks: list[str] = []
        brew_formulae: list[str] = []
        if brew:
            slug = q.lower().strip().replace(" ", "-")
            for flag, bucket in (("--cask", brew_casks), ("--formula", brew_formulae)):
                proc = await asyncio.create_subprocess_exec(
                    brew,
                    "search",
                    flag,
                    slug,
                    stdout=asyncio.subprocess.PIPE,
                    stderr=asyncio.subprocess.DEVNULL,
                )
                out, _ = await proc.communicate()
                items = [
                    tok.strip()
                    for tok in out.decode("utf-8", errors="replace").split()
                    if tok.strip() and not tok.startswith("==>")
                ]
                bucket.extend(items[:12])

        return {
            "success": True,
            "query": q,
            "already_installed_app": str(installed_app) if installed_app else None,
            "already_installed_cli": cli_bin,
            "homebrew_available": bool(brew),
            "matching_casks": brew_casks,
            "matching_formulae": brew_formulae,
        }

    @classmethod
    async def install_software(
        cls,
        name: str,
        download_url: str = "",
        prefer_cask: bool = True,
        launch_after_install: bool = True,
        on_progress: ProgressCallback | None = None,
    ) -> dict[str, Any]:
        """Installs any requested macOS GUI application or CLI tool:
        1. Returns immediately (and optionally launches) if already installed in `/Applications` or `~/Applications`.
        2. If `download_url` (`.dmg` or `.zip`) is supplied, downloads and installs the `.app` bundle directly into `/Applications` (falling back to `~/Applications` if `/Applications` is not writable).
        3. Otherwise uses Homebrew (`brew install --cask <slug>` for GUI apps, falling back to `brew install <slug>` for CLI tools) without requiring root `sudo` when `/Applications` is group-writable by admin."""
        clean_name = name.strip()
        if not clean_name and not download_url.strip():
            return {"success": False, "error": "Software name or download_url is required."}

        async def _emit(msg: str) -> None:
            if on_progress is not None:
                await on_progress(msg)

        existing = cls.find_installed_app(clean_name) if clean_name else None
        if existing is not None and not download_url.strip():
            await _emit(f"'{existing.name}' is already installed at {existing}.")
            if launch_after_install:
                proc = await asyncio.create_subprocess_exec("/usr/bin/open", "-a", str(existing))
                await proc.communicate()
            return {
                "success": True,
                "already_installed": True,
                "app_path": str(existing),
                "launched": launch_after_install,
                "message": f"{existing.name} is already installed at {existing}" + (" and launched." if launch_after_install else "."),
            }

        # Path A: Direct `.dmg` or `.zip` URL download & install
        if download_url.strip():
            return await cls._install_from_archive_url(
                name=clean_name or "DownloadedApp",
                url=download_url.strip(),
                launch_after=launch_after_install,
                on_progress=_emit,
            )

        # Path B: Homebrew Cask / Formula installation
        brew = cls.find_brew()
        if not brew:
            return {
                "success": False,
                "error": "Homebrew (`brew`) was not found on this Mac and no direct `.dmg`/`.zip` download_url was provided.",
            }

        slug = clean_name.lower().removesuffix(".app").strip().replace(" ", "-")
        target_app_dir = "/Applications" if os.access("/Applications", os.W_OK) else str(Path.home() / "Applications")
        Path(target_app_dir).mkdir(parents=True, exist_ok=True)

        env = {
            **os.environ,
            "HOMEBREW_NO_AUTO_UPDATE": "1",
            "HOMEBREW_NO_INSTALL_CLEANUP": "1",
            "NONINTERACTIVE": "1",
        }

        # Determine whether `slug` exists as a GUI cask first
        is_cask = False
        if prefer_cask:
            info_proc = await asyncio.create_subprocess_exec(
                brew,
                "info",
                "--json=v2",
                "--cask",
                slug,
                stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.DEVNULL,
                env=env,
            )
            info_out, _ = await info_proc.communicate()
            if info_proc.returncode == 0:
                try:
                    parsed = json.loads(info_out.decode("utf-8", errors="replace"))
                    is_cask = bool(parsed.get("casks"))
                except Exception:
                    is_cask = False

        cmd = (
            [brew, "install", "--cask", f"--appdir={target_app_dir}", slug]
            if is_cask
            else [brew, "install", slug]
        )

        kind_label = "macOS App Cask" if is_cask else "CLI Formula"
        await _emit(f"Installing {clean_name} ({kind_label}: `{slug}`) via Homebrew...")

        proc = await asyncio.create_subprocess_exec(
            *cmd,
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.STDOUT,
            env=env,
        )

        tail_lines: list[str] = []
        assert proc.stdout is not None
        while True:
            line_bytes = await proc.stdout.readline()
            if not line_bytes:
                break
            line = line_bytes.decode("utf-8", errors="replace").strip()
            if line:
                tail_lines.append(line)
                if len(tail_lines) > 30:
                    tail_lines.pop(0)
                if any(k in line for k in ("Downloading", "Installing", "Moving App", "Linking", "Pouring", "successfully installed")):
                    await _emit(f"[INSTALL] {line[:140]}")

        rc = await proc.wait()

        installed_bundle = cls.find_installed_app(clean_name) or cls.find_installed_app(slug.replace("-", " "))
        installed_cli = shutil.which(slug)

        if rc != 0 and installed_bundle is None and installed_cli is None:
            return {
                "success": False,
                "package": slug,
                "returncode": rc,
                "log_tail": "\n".join(tail_lines[-12:]),
                "error": f"Installation of '{clean_name}' failed (exit {rc}).",
            }

        if installed_bundle is not None:
            # Clear quarantine attribute gently if present so first launch doesn't stall on a Gatekeeper popup
            q_proc = await asyncio.create_subprocess_exec(
                "/usr/bin/xattr",
                "-dr",
                "com.apple.quarantine",
                str(installed_bundle),
                stdout=asyncio.subprocess.DEVNULL,
                stderr=asyncio.subprocess.DEVNULL,
            )
            await q_proc.communicate()

        launched = False
        if launch_after_install and installed_bundle is not None:
            await _emit(f"Installed {installed_bundle.name}! Launching now...")
            open_proc = await asyncio.create_subprocess_exec("/usr/bin/open", "-a", str(installed_bundle))
            await open_proc.communicate()
            launched = open_proc.returncode == 0

        return {
            "success": True,
            "package": slug,
            "kind": "cask" if is_cask else "formula",
            "app_path": str(installed_bundle) if installed_bundle else None,
            "cli_path": installed_cli,
            "launched": launched,
            "message": (
                f"Successfully installed {installed_bundle.name if installed_bundle else slug}"
                + (f" at {installed_bundle}" if installed_bundle else "")
                + (" and launched it." if launched else ".")
            ),
        }

    @classmethod
    async def _install_from_archive_url(
        cls,
        name: str,
        url: str,
        launch_after: bool,
        on_progress: ProgressCallback,
    ) -> dict[str, Any]:
        dest_dir = Path("/Applications") if os.access("/Applications", os.W_OK) else (Path.home() / "Applications")
        dest_dir.mkdir(parents=True, exist_ok=True)
        low_url = url.lower().split("?")[0]
        ext = ".dmg" if low_url.endswith(".dmg") else (".zip" if low_url.endswith(".zip") else ".dmg")

        with tempfile.TemporaryDirectory(prefix="tandem_install_") as tmp:
            archive_path = Path(tmp) / f"download{ext}"
            await on_progress(f"Downloading {name} from {url[:80]}...")

            def _dl() -> None:
                req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0 (Macintosh; Apple Silicon)"})
                with urllib.request.urlopen(req, timeout=180) as r, open(archive_path, "wb") as f:
                    shutil.copyfileobj(r, f)

            await asyncio.to_thread(_dl)

            installed_app: Path | None = None
            if ext == ".dmg":
                mount_point = Path(tmp) / "mnt"
                mount_point.mkdir()
                m_proc = await asyncio.create_subprocess_exec(
                    "/usr/bin/hdiutil",
                    "attach",
                    str(archive_path),
                    "-nobrowse",
                    "-readonly",
                    "-mountpoint",
                    str(mount_point),
                    stdout=asyncio.subprocess.PIPE,
                    stderr=asyncio.subprocess.PIPE,
                )
                await m_proc.communicate()
                try:
                    apps = list(mount_point.glob("*.app"))
                    if not apps:
                        return {"success": False, "error": "Mounted DMG did not contain a `.app` bundle."}
                    src_app = apps[0]
                    installed_app = dest_dir / src_app.name
                    if installed_app.exists():
                        shutil.rmtree(installed_app)
                    await on_progress(f"Copying {src_app.name} to {dest_dir}...")
                    await asyncio.to_thread(shutil.copytree, src_app, installed_app, symlinks=True)
                finally:
                    d_proc = await asyncio.create_subprocess_exec(
                        "/usr/bin/hdiutil",
                        "detach",
                        str(mount_point),
                        "-force",
                        stdout=asyncio.subprocess.DEVNULL,
                        stderr=asyncio.subprocess.DEVNULL,
                    )
                    await d_proc.communicate()
            else:
                extract_dir = Path(tmp) / "unzipped"
                extract_dir.mkdir()
                u_proc = await asyncio.create_subprocess_exec(
                    "/usr/bin/ditto",
                    "-x",
                    "-k",
                    str(archive_path),
                    str(extract_dir),
                )
                await u_proc.communicate()
                apps = list(extract_dir.rglob("*.app"))
                if not apps:
                    return {"success": False, "error": "Archive did not contain a `.app` bundle."}
                src_app = apps[0]
                installed_app = dest_dir / src_app.name
                if installed_app.exists():
                    shutil.rmtree(installed_app)
                await asyncio.to_thread(shutil.copytree, src_app, installed_app, symlinks=True)

            if installed_app and installed_app.exists():
                q_proc = await asyncio.create_subprocess_exec(
                    "/usr/bin/xattr",
                    "-dr",
                    "com.apple.quarantine",
                    str(installed_app),
                    stdout=asyncio.subprocess.DEVNULL,
                    stderr=asyncio.subprocess.DEVNULL,
                )
                await q_proc.communicate()
                if launch_after:
                    o_proc = await asyncio.create_subprocess_exec("/usr/bin/open", "-a", str(installed_app))
                    await o_proc.communicate()
                return {
                    "success": True,
                    "app_path": str(installed_app),
                    "launched": launch_after,
                    "message": f"Installed {installed_app.name} to {installed_app}.",
                }

        return {"success": False, "error": "Archive installation completed without producing an app bundle."}

    @staticmethod
    async def filesystem_operation(
        operation: str,
        path: str,
        content: str = "",
        destination: str = "",
    ) -> dict[str, Any]:
        """Clean, structured macOS read/write/list/mkdir/move/copy filesystem engine."""
        op = operation.lower().strip()
        target = Path(os.path.expanduser(path.strip()))

        if op == "read_file":
            if not target.is_file():
                return {"success": False, "error": f"File not found: {target}"}
            text = target.read_text(encoding="utf-8", errors="replace")
            return {"success": True, "path": str(target), "size_bytes": target.stat().st_size, "content": text[:12000]}

        if op == "write_file":
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(content, encoding="utf-8")
            return {"success": True, "path": str(target), "bytes_written": len(content.encode("utf-8"))}

        if op == "append_file":
            target.parent.mkdir(parents=True, exist_ok=True)
            with open(target, "a", encoding="utf-8") as f:
                f.write(content)
            return {"success": True, "path": str(target), "bytes_appended": len(content.encode("utf-8"))}

        if op == "list_dir":
            if not target.is_dir():
                return {"success": False, "error": f"Directory not found: {target}"}
            entries = sorted(target.iterdir(), key=lambda p: (not p.is_dir(), p.name.lower()))
            items = [
                {"name": e.name, "type": "dir" if e.is_dir() else "file", "size": e.stat().st_size if e.is_file() else 0}
                for e in entries[:150]
            ]
            return {"success": True, "path": str(target), "count": len(entries), "entries": items}

        if op == "mkdir":
            target.mkdir(parents=True, exist_ok=True)
            return {"success": True, "path": str(target)}

        if op in ("copy", "move"):
            if not destination.strip():
                return {"success": False, "error": "destination path is required for copy/move."}
            dest = Path(os.path.expanduser(destination.strip()))
            dest.parent.mkdir(parents=True, exist_ok=True)
            if op == "copy":
                if target.is_dir():
                    shutil.copytree(target, dest, dirs_exist_ok=True)
                else:
                    shutil.copy2(target, dest)
            else:
                shutil.move(str(target), str(dest))
            return {"success": True, "operation": op, "from": str(target), "to": str(dest)}

        return {"success": False, "error": f"Unsupported filesystem operation '{operation}'."}
