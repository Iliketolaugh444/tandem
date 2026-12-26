# Tandem v1.0 System Architecture (Universal Verified macOS Computer-Use & Second-Brain Harness)

## 1. Self-Contained Native Swift 6 Host + 3-Tier Universal Python Brain

```text
┌──────────────────────────────────────────────────────────────────────────────────┐
│                   macos-host (Native Swift 6 / AppKit -> Tandem.app)             │
│                                                                                  │
│  ┌──────────────────────┐  ┌────────────────────────┐  ┌──────────────────────┐  │
│  │ ScreenCaptureEngine  │  │   WindowStateManager   │  │     InputDriver      │  │
│  │ • ScreenCaptureKit   │  │ • 5-State Lifecycle:   │  │ • .privateState      │  │
│  │ • 32x32 RGB Diff     │  │   VISIBLE / MINIMIZED  │  │ • Left/Mid/Right     │  │
│  │ • 2x Retina Crops    │  │   HIDDEN / NO_WINDOWS  │  │   Drag (3D Orbit/Pan)│  │
│  └──────────┬───────────┘  │   NOT_RUNNING          │  │ • Hover & Mod+Click  │  │
│             │              │ • Tab vs Window Safety │  │ • 0x544E444D <10ms   │  │
│  ┌──────────┴───────────┐  └───────────┬────────────┘  │   Mouse & Esc×2 Yield│  │
│  │   OverlayHUDWindow   │              │               └──────────┬───────────┘  │
│  │ • .screenSaver Panel │  ┌───────────▼────────────┐             │              │
│  │ • Smooth Bezier HUD  │  │  AccessibilityMapper   │  ┌──────────┴───────────┐  │
│  │ • AI Ghost Cursor &  │  │ • Chrome/Electron DOM  │  │  AudioEngineManager  │  │
│  │   FAST/BALANCED/TEACH│  │ • Universal AXMenuBar  │  │ • 16kHz M4 VAD + 2s  │  │
│  │ • 8px Ghost Beacon   │  │ • ⌘⇧S Skyshot Pointer  │  │   Pre-Speech Ring    │  │
│  │ • Safety Shield      │  │   & Selection Context  │  │ • Bluetooth A2DP/HFP │  │
│  └──────────┬───────────┘  └───────────┬────────────┘  └──────────┬───────────┘  │
│             └──────────────────────────┼──────────────────────────┘              │
│                          ┌─────────────▼─────────────┐                           │
│                          │     LocalBridgeServer     │                           │
│                          │  127.0.0.1:47777 NDJSON   │                           │
│                          │  ~/.tandem/bridge.token   │                           │
│                          └──────┬─────────────┬──────┘                           │
└─────────────────────────────────┼─────────────┼──────────────────────────────────┘
                                  │             │
        ┌─────────────────────────┘             └────────────────────────┐
        ▼                                                                ▼
┌────────────────────────────────────────────────┐  ┌────────────────────────────┐
│        tandem_core (Python 3.12 Brain)         │  │   tandem_core.mcp_server   │
│                                                │  │  (MCP 2.x Stdio Transport) │
│ • Tier 1: LiveOrchestrator (gemini-4-live)     │  │ • 15 `tandem_*` tools for  │
│   + 8 HD Voices + 60s Zero-Token IdleParkGate  │  │   Antigravity Desktop App  │
│   + FastReflexRouter (Menus, Drags, Tiling,    │  │   & `agy` CLI sessions     │
│     Visual Coach, Skyshot, Apple Notes/Shortc.)│  └────────────────────────────┘
│   + SoftwareManager (NON_BLOCKING Brew + DMG)  │
│   + SkillsVault (~/.tandem/skills.json)        │
│   + MemoryVault (~/.tandem/memory.json)        │
│   + ObsidianBrain (Local Vault Second-Brain)   │
│   + MCPHub (Browser + Blender bpy :47788/SDEF) │
│   + Creative Studio Director (3-Act HUD)       │
│   + InnerTube Popular YouTube Ranker           │
│ • Tier 2: AutonomousNavigator (Set-of-Marks    │
│   Visual + 5-State Window + Menu Loop)         │
│ • Tier 3: AgyBuilder (NON_BLOCKING SDK Agent)  │
└────────────────────────────────────────────────┘
```

## 2. Universal Human-Level Computer-Use Pillars

1. **5-State macOS Window & Tab Engine (`WindowStateManager.swift`):**
   * Combines `NSWorkspace`, Quartz `CGWindowListCopyWindowInfo`, and `AXUIElement` (`kAXWindowsAttribute`, `kAXMinimizedAttribute`) to distinguish `VISIBLE`, `MINIMIZED_IN_DOCK`, `HIDDEN_CMD_H`, `RUNNING_NO_WINDOWS` (open in Dock with `0` windows), and `NOT_RUNNING`.
   * Automatically heals missing or minimized windows before focusing/tiling, separates `close_tab` (`File > Close Tab`) from `close_window`, restores accidentally closed tabs/windows via `reopen_closed_tab` (`⌘⇧T`), and terminates apps via `NSRunningApplication.terminate()`.
2. **Universal App Control (Any Creative, 3D, Browser, or Native App):**
   * **Menu-Bar Discovery & Execution:** Reads and clicks nested commands in `kAXMenuBarAttribute` (`File > New Window`, `Render > Render Image`, etc.) in `<15ms`.
   * **Hardware Mouse Drags & Modifiers:** Smooth interpolated `left`, `right`, and `middle` drags with modifier flags (`shift`, `cmd`, `alt`, `ctrl`) for sliders, drag-and-drop, canvas strokes, 3D viewport orbit (`middle` drag), and 3D pan (`shift + middle` drag).
   * **`Skyshot` (`⌘⇧S`):** Captures the exact `AXUIElement` under the user's physical cursor plus `kAXSelectedTextAttribute` highlighted text.
3. **Autonomous Software Lifecycle & Filesystem R/W (`SoftwareManager`):**
   * Installs requested macOS GUI casks/formulae via Homebrew or direct `.dmg`/`.zip` extraction into `/Applications` (`Behavior.NON_BLOCKING`), strips Gatekeeper quarantine, and launches the app while keeping `uninstall` and file `delete` shielded behind `SafetyGuard`.
4. **Closed-Loop Action & Paste Verification (`AccessibilityMapper.verifiedPasteAndSend` + ScreenCaptureKit Frame-Diff):**
   * Deduplicates `AXApplication` window traversals via `CFHash` (filtering out Chrome's secondary `"Who's using Chrome?"` profile picker when a real browser window exists), reads back `kAXValueAttribute` + child text before/after `Cmd+V` and `Return`/`Cmd+Return` so Tandem **never** bluffs about delivering a message to `Antigravity`, `Grok Bot` (*"Chief of Staff"*), or any other app, and measures `capture_frame` pixel diffs 220ms after clicks.
5. **`TEACH & LEARN` Composable Skills (`WorkflowRecorder.swift` + `SkillsVault.extend_skill`) & Multi-Provider BYOK Harness (`ModelProviderHarness`):**
   * Passively records semantic human clicks (`click_text`) and Tandem voice actions during `TEACH` mode into `~/.tandem/skills.json` (with versioned `extend` composition), while `model_providers.py` allows the JSON/vision planner to run on Gemini, OpenAI, Anthropic, xAI Grok, OpenRouter, or 100%-local Apple Silicon Ollama models with anti-cache nonces and local-cloud desync guards.
6. **Draggable Top/Side-Column HUD (`DraggableNonActivatingPanel`), `✍️ Draft-Before-Send` Gate & Local Second-Brain (`ObsidianBrain` + `Blender` `bpy` `:47788`):**
   * Separates the interactive Command Bar into a non-focus-stealing `DraggableNonActivatingPanel` supporting free drag positioning and 1-click `[◧ Left | ▬ Top | ◨ Right]` column docking, stages written drafts visibly without pressing `Return` until approved (`confirm_and_send_draft`), auto-links active local Obsidian vaults via `obsidian.json` for `<25ms` character/story grounding and 3-Act Holographic Storyboard HUD projection (`creative_studio_director`), and injects a real non-blocking `bpy.app.timers` Python TCP socket bridge (`127.0.0.1:47788`) into Blender alongside macOS `.sdef` dictionary introspection.
