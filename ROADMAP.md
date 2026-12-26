# Tandem Roadmap

## Shipped in v1.0
- [x] **Core Live Voice, Vision & Zero-Idle-Burn Loop (`gemini-4-live` + Apple Silicon M4 VAD)**
  - Full-duplex Gemini Live WebSocket orchestrator with 8 HD AI Voices, 2-second pre-speech ring buffer, and 60s zero-token auto-park (`0 tokens/min` when idle)
  - `ScreenCaptureKit` 1 FPS capture with `32×32` perceptual RGB pixel-diff gate + 2x Retina foveated crops
  - 3 environment modes (`⌘⇧M`): **Co-Pilot (`Voice + HUD`)**, **Quiet (`Subtitles Only`)**, and **Ghost (`8px Stealth Dot`)**
- [x] **Freely Draggable HUD Command Bar, Column Dock Views (`◧ | ▬ | ◨`) & Hardware Safety**
  - Non-activating, freely draggable Top Command Bar (`780pt` 2-row pill) + 1-click Left/Right vertical Column Dock Views
  - `<10ms` `0x544E444D`-tagged hardware mouse override + `Esc×2` (`⎋⎋`) emergency kill-switch + `SafetyGuard` confirmation shield
  - `1360×860` self-contained GUI Neural Control Deck (`START / STOP ENGINE`, AES-256 macOS Keychain Vault, built-in 5-tab `📖 READ ME`)
- [x] **Dual Control Engines (`⌘⇧K`), 5-State Window Intelligence & Universal Software Control**
  - Zero-focus-stealing **Split Control** (`AXPress` + `CGEvent.postToPid`) & hardware **Full Takeover** (left/middle/right mouse drags, 3D viewport orbit/pan, hover)
  - 5-state window lifecycle (`VISIBLE`, `MINIMIZED_IN_DOCK`, `HIDDEN_CMD_H`, `RUNNING_NO_WINDOWS`, `NOT_RUNNING`), `AXMenuBar` inspection, 50/50 split-screen window lock, and `NON_BLOCKING` software installation
- [x] **Default-On Browser MCP, Deep Custom App MCP Synthesizer (`🔌 MCP`) & Verified AI Handoffs**
  - Built-in multi-browser DOM MCP (`tandem-browser`) with strict `AXWebArea` scoping, `@handle` button disambiguation, verified viral post scanner, and CPU-Saver toggles
  - Deep Custom App MCP builder featuring live Blender `bpy` Python 3D socket bridge (`127.0.0.1:47788`), DaVinci Resolve Scripting API, and macOS `.sdef` dictionary introspection
  - `✍️ Draft-Before-Send` pause-safe text approval gate, `<120ms` surgical voice text editing, and `kAXValueAttribute`-verified cross-AI handoffs
- [x] **Versioned `TEACH` Skills (`⚡ SKILLS`), Local Obsidian Second-Brain & `🎬 Creative Studio Co-Director` (`🧠 BRAIN+VAULT`)**
  - De-janked `WorkflowRecorder` with dated `V1 → V2 → V3` skill upgrades & rollback (`~/.tandem/skills.json`)
  - 100%-local cross-session `MemoryVault` (`~/.tandem/memory.json`), auto-linked local **Obsidian Vault** connector, and 3-Card Holographic `ACT I → ACT II → ACT III` Storyboard HUD
  - Multi-provider BYOK harness (Gemini, OpenAI, Anthropic, xAI Grok, OpenRouter, and 100%-free local Apple Silicon Ollama)

## Next Community Horizons (`v1.1+` — Share Your Ideas!)
- [ ] **Multi-Monitor & Background Spaces Targeting:** Independent HUD docking across multi-display rigs.
- [ ] **Expanded Deep Native App MCP Packs:** Logic Pro, Final Cut Pro, Figma, Unity/Unreal, and community-requested Mac apps.
- [ ] **100% Offline Local Wake-Word & Apple MLX Reflexes:** Zero-cloud local wake phrase and offline voice dictation option.
- [ ] **Notarized `.dmg` Release & Homebrew Tap:** Pre-signed binary installer (`brew install --cask tandem`).

> Have an idea or app integration request? Open a **[Feature Idea on GitHub](https://github.com/Iliketolaugh444/tandem/issues)**!
