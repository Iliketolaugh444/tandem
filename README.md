# TANDEM v1.0 // Free Open-Source macOS Alternative to OpenAI Skydive

> **Talk to your Mac out loud while AI sees your live screen and drives your apps, browsers, and creative tools 100% hands-free — Bring-Your-Own-Key, zero idle token burn (`0 tokens/min` when quiet), built natively for Apple Silicon.**

[![Download macOS ZIP](https://img.shields.io/badge/%E2%AC%87%EF%B8%8F%20Download%20macOS%20ZIP-v1.0.4-00FF9D?style=flat-square)](https://github.com/Iliketolaugh444/tandem/releases/latest/download/Tandem-v1.0.4-macOS-AppleSilicon.zip)
[![Platform](https://img.shields.io/badge/macOS-14%2B%20(Apple%20Silicon%20M1--M4)-22D3EE?style=flat-square)](#1-quick-install--setup-macos-14--apple-silicon)
[![License: MIT](https://img.shields.io/badge/License-MIT-9D4EDD?style=flat-square)](LICENSE)
[![Feedback Welcome](https://img.shields.io/badge/Feedback%20%26%20Ideas-Welcome!-00E5FF?style=flat-square)](https://github.com/Iliketolaugh444/tandem/issues)
[![Support on X @mlfa69](https://img.shields.io/badge/%E2%98%95%20Buy%20Me%20a%20Coffee%20(X%20Money)-%40mlfa69-FFAD1F?style=flat-square)](SUPPORTME.md)

**Tandem** is a free, open-source head-to-head macOS challenger to **OpenAI Skydive / Sky**. It turns your Mac into an always-ready, zero-focus-stealing (`Split Control`) or full-cursor (`Full Takeover`) AI co-pilot you can speak with naturally while it sees your live display and operates web browsers, creative apps, 3D tools (like Blender), and local Obsidian vaults like a human power-user — **without `$100–$500/month` subscription walls.**

> **☕ Enjoying Tandem? Support the Build!**
> Tandem is 100% free and open-source. If it saves you time or inspires your workflow, you can buy me a coffee / send a tip via **X Money** on X at **[@mlfa69](https://x.com/mlfa69)** — or read **[SUPPORTME.md](SUPPORTME.md)**!
>
> **💬 Feedback, Bug Reports & Wild Ideas Wanted!**
> Open an issue anytime at **[github.com/Iliketolaugh444/tandem/issues](https://github.com/Iliketolaugh444/tandem/issues)**. *(Once installed, click the **`📖 READ ME`** button in the top-right corner of `Tandem.app` for the built-in 5-tab operator guide.)*

---

## Table of Contents
1. [Quick Install & Step-by-Step macOS Setup](#1-quick-install--setup-macos-14--apple-silicon)
2. [How Tandem Works (Every Core Feature Explained)](#2-how-tandem-works-every-core-feature-explained)
3. [Control Deck Buttons & HUD Command Bar Tour](#3-control-deck-buttons--hud-command-bar-tour)
4. [Supported API Keys & Local Models (Universal BYOK Harness)](#4-supported-api-keys--local-models-universal-byok-harness)
5. [Privacy, AES-256 Keychain Security & High-Risk Safety Shield](#5-privacy-aes-256-keychain-security--high-risk-safety-shield)
6. [Skydive / Sky Comparison Matrix](#6-skydive--sky-comparison-matrix)
7. [Global Keyboard Shortcuts](#7-global-keyboard-shortcuts)
8. [Feedback, Bug Reports & Maintainer Review Policy](#8-feedback-bug-reports--maintainer-review-policy)
9. [Acceptable Use & Limitation of Liability Disclaimer](#9-acceptable-use--limitation-of-liability-disclaimer)

---

## 1. Quick Install & Setup (macOS 14+ / Apple Silicon)

### Prerequisites
* **Mac:** Apple Silicon (`M1`, `M2`, `M3`, or `M4`) running **macOS 14.0+** (Sonoma, Sequoia, or Tahoe).
* **Xcode Command Line Tools** (for compiling the native Swift 6 host):
  ```bash
  xcode-select --install
  ```
* **Python `3.11+`** (e.g. `brew install python@3.12` if not already installed).

### Option A — 1-Click `.zip` Download & Double-Click Installer *(Easiest — No Terminal Commands Needed!)*
1. Click **[⬇️ Download `Tandem-v1.0.4-macOS-AppleSilicon.zip`](https://github.com/Iliketolaugh444/tandem/releases/latest/download/Tandem-v1.0.4-macOS-AppleSilicon.zip)** and double-click the `.zip` file to extract the **`Tandem-v1.0.4`** folder (move the folder wherever you'd like to keep Tandem, such as `~/Applications` or `~/Documents`).
2. Open the folder, **Right-Click `Install Tandem.command` → click `Open`** *(using Right-Click → Open on the first run tells macOS Gatekeeper you trust this open-source installer)*.
3. Sit back for ~60 seconds while it sets up the local environment, compiles `dist/Tandem.app` natively for your Apple Silicon chip, and **opens `Tandem.app` on your screen automatically!**

### Option B — Developer Terminal Install (`git clone`)
```bash
git clone https://github.com/Iliketolaugh444/tandem.git
cd tandem
chmod +x install.sh
./install.sh
open dist/Tandem.app
```
*(Note: Because Tandem is free open-source software compiled locally on your Mac rather than Apple-notarized, if macOS shows an unverified app notice on first launch, simply **Right-Click `dist/Tandem.app` → Open**.)*

### First-Time 60-Second Onboarding Inside `Tandem.app`
1. **Approve Microphone** when macOS prompts so local Apple Silicon Voice Activity Detection (VAD) can hear you.
2. **Grant One-Time Permissions:** Inside the Tandem Control Deck, click **`GRANT`** next to **`SCREEN CAPTURE`** (so Tandem can see live desktop frames) and **`GRANT`** next to **`ACCESSIBILITY`** (so Tandem can click exact UI elements in `<35ms` and verify pasted text). Both pills turn neon green (`OK`).
3. **Save Your API Key (Encrypted in macOS Keychain):** Paste a free or paid **Google AI Studio `GEMINI_API_KEY`** (`AIza...` — or another supported provider key; see [Section 4](#4-supported-api-keys--local-models-universal-byok-harness)) into the **API KEY VAULT** bar and click **`SAVE KEY`**.
4. *(Optional — Recommended for Free-Tier Keys!)* **1-Click `$0` Hybrid Local AI Setup (Zero Terminal Required):** Free Google AI Studio keys give great real-time voice (`gemini-4-live`), *but* hit `429` quota limits on heavy multi-step planning. Click **`FREE LOCAL AI ($0 HYBRID)`** right next to **`SAVE KEY`** inside `Tandem.app` — Tandem auto-detects your Mac's RAM, installs/starts local [Ollama](https://ollama.com/), downloads **`qwen3-vl:8b-instruct`** (`16GB–24GB+` Macs) or **`qwen3-vl:4b-instruct`** (`8GB` Macs) with live GUI progress, and auto-wires your Mac's M1–M4 GPU as an unlimited `$0` co-brain!
5. **Start Talking Hands-Free (Zero Terminal Required):** The Neural Engine starts automatically inside the GUI (`START ENGINE` / `STOP ENGINE`). Just speak naturally or press **`⌘ + ⇧ + Space`** anywhere on macOS!

---

## 2. How Tandem Works (Every Core Feature Explained)

### A. Zero-Idle-Burn Voice & 1-FPS Perceptual-Diff Vision
* **Zero Quota Burn When Quiet (`0 tokens/min`):** After 60 seconds of silence, Tandem automatically parks its cloud WebSocket connection to **0 tokens/min**. Your Apple Silicon chip runs an offline local microphone VAD gate with a **2-second pre-speech ring buffer**, waking Gemini Live immediately when you start talking so your first word is never clipped.
* **Perceptual Screen Diffing (`ScreenCaptureKit`):** Captures desktop frames natively via Apple's `ScreenCaptureKit` and computes a fast `32×32` perceptual pixel diff locally—skipping static frames so unchanged screens never waste vision tokens.

### B. 3 Environment Feedback Modes (`⌘ + ⇧ + M`)
1. **`CO-PILOT` (Live Voice + HUD):** Tandem talks back out loud (choose from **8 HD Voices**: `Puck`, `Charon`, `Fenrir`, `Orus`, `Kore`, `Aoede`, `Zephyr`, `Leda`) and draws glowing cyberpunk target highlights on screen.
2. **`QUIET HUD` (Silent Audio + On-Screen Subtitles):** Mutes spoken audio while displaying clean floating bottom-screen captions—ideal for quiet offices, libraries, or late-night sessions.
3. **`GHOST STEALTH` (Zero Chatter + 8px Dot):** Shrinks the HUD to a tiny 8px status dot and emits zero voice or text chatter while silently executing every instruction you speak.

### C. Dual Control Engines (`⌘ + ⇧ + K`) & `<10ms` Human Kill-Switch
* **`SPLIT CONTROL` (Keep Your Mouse Cursor):** Fires background macOS `AXUIElement` presses and PID-targeted keystrokes without stealing focus or moving your physical mouse cursor.
* **`FULL TAKEOVER` (100% Hands-Free Hardware Control):** Smoothly drives your cursor and keyboard across web apps, creative timelines, and 3D viewports (`left`, `right`, and `middle` mouse drags for 3D orbit & `Shift+middle` 3D pan).
* **Instant Yield (`⎋⎋` or Move Mouse):** Double-tap **`ESC`** (`⎋⎋`) or intentionally move your physical mouse at any moment to halt Tandem in **`<10ms`**.

### D. Moveable / Draggable HUD Bar + Left / Right Column Dock Views (`◧ | ▬ | ◨`)
* **Never Guess What Tandem Is Doing:** The floating 2-row Command Bar shows live status (`WORKING` vs `IDLE (0 TASKS)`), which window Tandem is locked onto (`📌 LOCKED: GOOGLE CHROME`), the exact words it heard (`LAST HEARD`), and a live step progress bar (`⚡ STEP 2/5`).
* **Drag Anywhere or Switch to Vertical Side-Columns:** Drag the Command Bar anywhere on your display without stealing window focus, or click **`[◧ Left | ▬ Top | ◨ Right]`** right inside the bar to dock it vertically on the left or right edge of your monitor.

### E. `✍️ Draft-Before-Send` Gate & `<120ms` Surgical Voice Text Editing
* **Pause-Safe Dictation (`DRAFT: ASK FIRST`):** When writing replies to AI agents, team chats, or social posts, pausing mid-thought won't fire off a half-finished message. Tandem stages your text visibly inside the input box and asks *"Looks good to send, or want to add anything?"*—sending only when you approve (*"Looks good, send it"*), while clicks, scrolling, and navigation remain **100% instant**.
* **Surgical In-Place Voice Edits:** Say *"Change the question mark next to cooking to an exclamation point"* or *"Add fire emojis at the end"* to edit live fields cleanly in `<120ms` without mangling characters.

### F. Default-On Browser MCP & Deep Custom App MCP Synthesizer (`🔌 MCP` Button)
* **Always-On Browser MCP (`tandem-browser`):** Automatically active whenever you work in **Google Chrome, Safari, Microsoft Edge, Comet, Brave, or Arc**—scoping clicks strictly inside the webpage DOM (`AXWebArea`), auto-disambiguating duplicate buttons (like multiple `"Follow @handle"` buttons), navigating your active tab in-place, and blocking hallucinated post URLs.
* **Deep Custom App MCP Builder + CPU-Saver Toggles:** Ask Tandem (*"Build an MCP connection to Blender"* or *"DaVinci Resolve"*) or use the **`🔌 MCP`** modal to synthesize and toggle custom app MCPs `ON / OFF` (`0% CPU` when off):
  * **Blender (`blender-mcp`):** Injects a live non-blocking `bpy.app.timers` Python TCP bridge (`127.0.0.1:47788`) for **1-call 3D procedural scene building** (`'house'`, `'studio_set'`, `'cyberpunk_room'`), full `import bpy, bmesh` Python execution, scene inspection, and EEVEE preview rendering.
  * **DaVinci Resolve:** Bridges Blackmagic's `DaVinciResolveScript` Python API + UI/Menu control.
  * **Any Mac App:** Automatically introspects native macOS `.sdef` AppleEvent Scripting Dictionaries alongside 5-state window & `AXMenuBar` control.

### G. `TEACH` Mode & Versioned Skills Vault (`⚡ SKILLS` Button)
* Switch **SPEED** to **`TEACH`** (or click **`TEACH NEW SKILL`** inside **`⚡ SKILLS`**) to record multi-step workflows behind the scenes (secure password fields are skipped automatically).
* Save, **Approve**, **Replay** with 1 click or by voice, and **Upgrade** skills over time (`Morning Scout V1 (YYYY-MM-DD)` → `V2` → `V3`) with full version rollback history stored locally in `~/.tandem/skills.json`.

### H. 100% Local Persistent Memory, Obsidian Second-Brain & `🎬 Creative Studio Co-Director` (`🧠 BRAIN+VAULT` Button)
* **100% Local Cross-Session Memory (`~/.tandem/memory.json`):** Facts, preferences, and project rules you teach Tandem persist locally on your Mac across **all past and future sessions**—never uploaded to third-party memory servers.
* **Auto-Linked Local Obsidian Vault:** If you use **Obsidian**, Tandem automatically discovers your active local vault on macOS (`<25ms` local search across notes, folders, characters, and `[[wikilinks]]`).
* **`🎬 Creative Studio Co-Director`:** Stuck with writer's block on a video, script, game, or 3D scene? Tandem grounds in your local Obsidian notes, projects a glowing **3-Card Holographic `ACT I: HOOK → ACT II: CHAOS → ACT III: TWIST` Storyboard HUD** across your screen, suggests a **Blender 3D Set Blueprint**, and writes a formatted Markdown beat-sheet straight into your Obsidian `00 Inbox/`.

### I. Universal Verified Cross-AI Handoffs & 5-State Window Intelligence
* **Verified Cross-AI Handoff:** Say *"Hand this coding feature off to Antigravity"* or *"Tell Chief of Staff in Grokbot to..."*—Tandem opens or unminimizes the app, selects the named sub-agent/thread, pastes your prompt, and **mathematically verifies** delivery by reading back `kAXValueAttribute` (never guessing or bluffing).
* **5-State Window & Software Engine:** Distinguishes `VISIBLE`, `MINIMIZED_IN_DOCK`, `HIDDEN_CMD_H`, `RUNNING_NO_WINDOWS` (auto-creates missing windows), and `NOT_RUNNING`, plus `NON_BLOCKING` app installation via Homebrew or `.dmg`/`.zip`.

---

## 3. Control Deck Buttons & HUD Command Bar Tour

| UI Button / Control | What It Does |
| :--- | :--- |
| **`START ENGINE` / `STOP ENGINE` / `↻`** | Starts, stops, or restarts Tandem's Python Neural Core directly from the GUI (zero Terminal needed). |
| **`TERM`** | Optional developer mode: opens the engine inside a visible `Terminal.app` window. |
| **`🔌 MCP (N)`** | Shows all live & paused MCP bridges, lets you pick your default browser, toggle MCPs `ON/OFF` to save CPU, or synthesize a new Custom App MCP. |
| **`⚡ SKILLS (N)`** | Opens your local versioned Skills Vault (`APPROVE`, `REPLAY`, `UPGRADE V1→V2→V3`, `HISTORY` rollback). |
| **`🧠 BRAIN+VAULT`** | Inspect/edit local cross-session memories (`~/.tandem/memory.json`), view your linked local Obsidian vault, and launch **`🎬 PROJECT 3-ACT HUD`**. |
| **`📖 READ ME`** | Opens the built-in 5-tab high-level Operator Guide right inside `Tandem.app`. |
| **`DEMO`** | Runs a safe local visual HUD showcase on your display (no API key required). |
| **`DRAFT: ASK FIRST`** | Toggles the pause-safe `Draft-Before-Send` text approval gate `ON` or `OFF`. |
| **`HUD: [◧] [▬] [◨] [↺]`** | Docks the draggable HUD bar as a Left Column, Top Bar, or Right Column (and `↺` snaps it back to center). |

---

## 4. Supported API Keys & Local Models (Universal BYOK Harness)

The top telemetry header (**`LIVE • NAV • MCP • VOICE`**) automatically detects which provider key you paste into **`SAVE KEY`** and updates to display the exact capabilities unlocked:

| Key / Provider | Format | Capabilities Unlocked |
| :--- | :--- | :--- |
| **Google Gemini** *(Recommended Flagship)* | `AIza...` ([Google AI Studio](https://aistudio.google.com/)) | **Full-Duplex Always-Listening Voice (`gemini-4-live`)**, 1-FPS ScreenCaptureKit live vision, 8 HD AI Voices, and visual planning (**works on Free Tier**, scales up on Paid Tier). |
| **OpenAI** | `sk-...` | Console command control (`TANDEM>` / `⌘⇧Space`), multi-step vision planning (`gpt-4.1-mini`), and spoken replies via macOS System TTS. |
| **Anthropic Claude** | `sk-ant-...` | Console command control, Claude Sonnet desktop planning, and macOS System TTS. |
| **xAI Grok** | `xai-...` | Console command control, Grok planner routing, and macOS System TTS. |
| **OpenRouter** | `sk-or-...` | Console command control across OpenRouter models + macOS System TTS. |
| **Local Apple Silicon (Ollama)** | `ollama:qwen3-vl:8b-instruct` *(or `ollama:auto`)* | **100% Free Offline Local M4/M1-M3 Execution** via local [Ollama](https://ollama.com/) (`0` cloud API cost — or click **`FREE LOCAL AI ($0 HYBRID)`** next to **`SAVE KEY`** to 1-click install & pair it alongside a Free-Tier Gemini voice key!). |

### ⚡ How to Set Up `$0` Hybrid Mode (or 100% Offline Mode) in the GUI — Zero Terminal Commands
1. Open `Tandem.app` and click the **`FREE LOCAL AI ($0 HYBRID)`** (or **`LOCAL AI`**) button right next to **`SAVE KEY`** in the **API KEY VAULT** bar.
2. **Step 1 (Engine):** Click **`1-CLICK INSTALL & START OLLAMA`** (via Homebrew) or **`DOWNLOAD OLLAMA.APP`** if Ollama isn't running yet.
3. **Step 2 (Vision Brain):** Tandem automatically detects your Mac's Unified Memory and pre-selects **`qwen3-vl:8b-instruct`** (`6.2 GB`, best for `16GB–24GB+` Macs) or **`qwen3-vl:4b-instruct`** (`3.1 GB`, best for `8GB` Macs). Click **`1-CLICK DOWNLOAD & AUTO-WIRE`** to watch live download progress right inside the GUI.
4. **Step 3 (Choose Mode in 1 Click):**
   * **`ENABLE $0 HYBRID`** *(Recommended)*: Keeps your Free-Tier Gemini key (`AIza...`) in Keychain for instant two-way Always-Listening Voice (`gemini-4-live`), while automatically routing multi-step visual planning and `429` quota failovers to your local Apple Silicon GPU (`NAV: gemini-4-helium + M4(qwen3-vl:8b-instruct)`).
   * **`100% OFFLINE`**: Writes `ollama:qwen3-vl:8b-instruct` directly into your macOS Keychain so zero cloud requests are ever made (use `TANDEM>` or `⌘⇧Space` + macOS voice).
   * **`CLOUD ONLY (UNLINK)`**: Cleanly disables local Ollama failover whenever you upgrade to a paid cloud key.

---

## 5. Privacy, AES-256 Keychain Security & High-Risk Safety Shield

* **AES-256 macOS Keychain Storage:** When you click **`SAVE KEY`**, your API key is stored encrypted inside your **macOS Login Keychain** (`dev.openskydive.tandem`) and scrubbed from plaintext config files.
* **Blank-Slate Local Data (`~/.tandem/`):** Your memories (`memory.json`), taught skills (`skills.json`), custom MCPs, and logs live strictly on your own Mac with `0600` owner-only permissions—never uploaded to external servers or bundled into Git.
* **Loopback Token Auth:** The Swift host and Python brain communicate exclusively over `127.0.0.1:47777` authenticated with a 256-bit local session token (`~/.tandem/bridge.token`).
* **High-Risk Action Shield:** Destructive terminal commands (`rm -rf`, `sudo`), app uninstalls, file deletions, and financial/checkout buttons are intercepted by `SafetyGuard` and require explicit human `[↵ RETURN]` confirmation on screen.

---

## 6. Skydive / Sky Comparison Matrix

| Capability | OpenAI Skydive / Sky | Tandem v1.0 |
| :--- | :--- | :--- |
| **Pricing & Access** | Closed / `$100–$500/mo` tier plans with weekly caps | **100% Free Open-Source (MIT) + Bring Your Own Key (Free Tier, Paid, or Local Ollama)** |
| **Idle Token Usage** | Active session burn while open | **Zero-Idle-Burn M4 VAD Gate (`0 tokens/min` when quiet + `2s` pre-speech buffer)** |
| **Control Modes** | Single cursor mode | **Zero-Focus-Stealing `SPLIT CONTROL` + Hardware `FULL TAKEOVER` (`⌘⇧K`)** |
| **HUD Ergonomics** | Fixed floating bar | **Freely Draggable HUD Bar + `◧ Left` / `▬ Top` / `◨ Right` Column Dock Views** |
| **Dictation Safety** | Immediate send on pause | **`✍️ Draft-Before-Send` Gate (`ASK FIRST`) + `<120ms` Surgical Voice Editing** |
| **Second-Brain & Creative Tools** | Ephemeral session memory | **100% Local Memory + Native Obsidian Vault Link + `🎬 3-Act Storyboard HUD`** |
| **MCP App Ecosystem** | Closed vendor integrations | **Default-On Browser MCP + Deep `Blender` `bpy` `:47788`, `DaVinci Resolve`, & `.sdef` App MCPs** |

---

## 7. Global Keyboard Shortcuts

| Shortcut | Action |
| :--- | :--- |
| **`⌘ + ⇧ + Space`** | Summon / dismiss floating **Tandem Command Console** anywhere on macOS |
| **`⌘ + ⇧ + S`** | **Skyshot Pointer Lock** (locks the exact UI element under your mouse + highlighted text) |
| **`⌘ + ⇧ + M`** | Cycle **Co-Pilot Voice** → **Quiet Subtitles** → **Ghost Stealth** |
| **`⌘ + ⇧ + K`** | Toggle **Split Control** ↔ **Full Takeover** |
| **`⌘ + ⇧ + L`** | Toggle **Always-Listening** ↔ **Mic Muted** |
| **Hold `Right ⌥`** | Instant **Push-to-Talk** override |
| **`⎋ + ⎋` (`Esc×2`)** | **`<10ms` Emergency Kill-Switch** *(moving your physical mouse also yields in `<10ms`)* |

---

## 8. Feedback, Bug Reports & Maintainer Review Policy

We are building Tandem in the open and **we actively want your feedback, bug reports, workflow stories, and feature ideas!**

* **Report a Bug or Share Feedback:** Open an issue on **[GitHub Issues](https://github.com/Iliketolaugh444/tandem/issues)**.
  * *Tip:* Inside `Tandem.app`, you can drag-select any lines in the **`LIVE NEURAL & REFLEX STREAM`** (or click **`COPY ALL`**) to paste the exact timestamped error log into your bug report! *(Never paste your API key.)*
* **Suggest a New Feature or Custom App MCP:** Tell us which macOS app, creative workflow, or co-pilot capability you want Tandem to master next by opening a **[Feature / Idea Request](https://github.com/Iliketolaugh444/tandem/issues/new/choose)**.
* **How Changes & Contributions Work:** To keep Tandem secure, stable, and faithful to its vision, nobody can push unreviewed changes directly into `main`. All bug reports, feature proposals, and Pull Requests are reviewed, tested, and approved by the maintainer (**[@Iliketolaugh444](https://github.com/Iliketolaugh444)**) before merging. See [CONTRIBUTING.md](CONTRIBUTING.md) for details.

---

## 9. Acceptable Use & Limitation of Liability Disclaimer

> **⚖️ Terms of Use & Disclaimer:** Tandem is an independent open-source software project provided strictly **"AS IS"** without warranties or guarantees of any kind. By downloading, installing, configuring, or using Tandem, **you expressly agree that you assume sole responsibility and all risk** for how you use this software and for any commands, automations, file operations, or third-party interactions executed through it. The creator, maintainers, and contributors of Tandem are **not responsible or liable** for user actions, third-party Terms of Service or legal compliance, unintended system behavior, account restrictions, data loss, or any direct or indirect damages resulting from the use or misuse of this application.

---

## License
MIT — see [LICENSE](LICENSE).
