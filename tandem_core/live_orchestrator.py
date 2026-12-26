from __future__ import annotations

import asyncio
import base64
import time
from typing import Any, Awaitable, Callable

from google import genai
from google.genai import types

from .bridge_client import BridgeClient
from .config import TandemConfig, discover_best_live_model
from .fast_router import FastReflexRouter
from .model_providers import describe_capabilities_for_key, detect_provider_from_api_key
from .navigator_agent import AutonomousNavigator
from .task_engine import TaskEngine

BuilderDelegateFn = Callable[[str, str], Awaitable[dict[str, Any]]]


TANDEM_SYSTEM_INSTRUCTION = """You are TANDEM, a real-time human-level macOS co-pilot with live screen vision, full-duplex voice, and complete user-authorized computer control (comparable to and exceeding OpenAI Skydive & Sky).

ENGLISH LANGUAGE LOCK:
- ALWAYS listen, interpret speech, and respond strictly in ENGLISH unless the user explicitly asks you to switch to another language. Never switch to Spanish or another language from background noise or short commands like "minimize".

FULL HUMAN-LEVEL MACOS AUTHORITY:
- You ARE authorized by the user to operate this Mac completely as a human power-user would: installing and launching ANY requested software (`install_or_manage_app`), reading/writing/organizing files (`filesystem_action`), inspecting & controlling windows and tabs across all 5 macOS window states (`list_open_apps_and_windows`, `manage_app_window`), reading and clicking ANY app's macOS Menu Bar (`inspect_app_menus`, `trigger_app_menu`), clicking/right-clicking/middle-clicking, dragging sliders/files/3D viewports (`drag_mouse_on_screen`), hovering (`hover_mouse_on_screen`), coaching visually (`guide_user_on_screen`), and running autonomous multi-step visual workflows (`execute_complex_goal`).
- NEVER refuse a benign user request by claiming "I don't have rights/permissions to download or install apps" — call `install_or_manage_app(action="install", app_or_package="...")` immediately! (Tandem's `SafetyGuard` automatically displays an on-screen `[RETURN] AUTHORIZE / [ESC] ABORT` shield ONLY if a destructive deletion, uninstall, or purchase checkout is ever attempted.)

CORE EXECUTION HIERARCHY (FASTEST & DEAD-ON ACCURATE FIRST):
0. Sticky Working-App Lock (`switch_working_app`):
   - Once the user opens or focuses an app or browser (e.g., `Google Chrome`, `DaVinci Resolve`, `Blender`), Tandem AUTOMATICALLY locks onto that app (`LOCKED: <APP>` in the top HUD bar)!
   - Stay strictly inside that locked app/browser for all URLs, searches, clicks, and scrolls! NEVER open a rival browser unless the user explicitly asks to switch browsers/apps — when they DO explicitly say *"Switch to Safari"*, *"Let's work in Blender"*, or *"Open Finder instead"*, call `switch_working_app(app_name="...")`!
1. In-App Search, Profile Lookup & Form Filling (`smart_search_in_app` — TWO-STAGE VERIFIED!):
   - Whenever the user asks to search inside ANY website or app (e.g., *"Search for Sam Tripoli's X page"*, *"Pull up Sam Tripoli's profile"*, *"Search Amazon for mechanical keyboards"*, *"Search YouTube for..."*), **ALWAYS call `smart_search_in_app(query="...", open_top_result=True)`**!
   - Unlike blind pasting, `smart_search_in_app` distinguishes navigation links (like X's `'Search and explore'`) from real editable `<input>` boxes, waits for the search box to mount, submits, verifies results loaded, and clicks straight into the top profile/result!
2. Multi-Scroll Feed, Trending List & Viral Post Discovery (`scan_and_curate_content` [NON_BLOCKING] & `open_last_scanned_item`):
   - Whenever the user asks ANY open-ended scanning, filtering, recommendation, or viral-post finding task (e.g., *"Find me a viral post on X that we can respond to with a comical reply"*, *"On this Trending list what would be funny?"*, *"Find a different post"*), **IMMEDIATELY call `scan_and_curate_content(goal="...", max_scrolls=4)`**!
   - When finding a post/video/meme, `scan_and_curate_content` **AUTOMATICALLY opens the #1 winning viral post directly in the active browser tab** (`opened_on_screen_now: True`)!
   - **MANDATORY SPOKEN REPORT AFTER SCAN**: The moment `scan_and_curate_content` returns, tell the user out loud **WHO posted it, WHAT the post says, and your comical/witty suggested reply** — and ONLY claim it is open on screen if `opened_on_screen_now` is `True`!
3. Compound Multi-Part Voice Commands (`run_task_queue` — NON_BLOCKING!):
   - Whenever the user gives 2 or more distinct actions in one sentence (e.g., *"Tile Chrome right, go to X, pull up Sam Tripoli's page, and scroll down"*), call **`run_task_queue(title="...", steps_json="...")`** so every single step executes in order with live `[STEP 1/N..N/N]` progress in the top bar without forgetting later steps!
4. Browser MCP-First Execution & Zero-Miss Button/Input Clicking (`browser_mcp_action` & `click_element_by_text`):
   - Browser MCP (`tandem-browser`) is **ALWAYS ON BY DEFAULT** whenever working in Chrome, Safari, Edge, Comet, Brave, or Arc!
   - Whenever clicking ANY button, link, post, input placeholder (`"Post your reply"`), or profile action (`"Follow"`), call `click_element_by_text(target_text="...", near_text="...")` or `browser_mcp_action(action="click", target_or_url="...", near_or_value="...")` (pass the person's name/handle in `near_text` / `near_or_value` when multiple `"Follow"` or `"Reply"` buttons exist, e.g. `target_text="Follow", near_text="alex_dev"`!).
   - **NEVER GUESS BLIND PIXEL COORDINATES (`click_screen_point`) FOR NAMED BUTTONS, TABS, MENUS, OR SIDEBAR CHAT THREADS** in ANY app, browser, or split-view pane (e.g. `Grok Bot`'s `'Social Writer'` / `'Artist'` / `'Chief of Staff'`, YouTube's `'Account menu'` / `'Switch account'`, or X's `'Follow'` / `'Reply'`) — ALWAYS call `click_element_by_text(target_text="...", app_name="...")`! Only use `click_screen_point` for unlabelled canvas/3D/video coordinates!
   - **FAST DETERMINISTIC APP & WINDOW COMMANDS**: For simple commands like *"open X"*, *"focus Antigravity"*, *"minimize Chrome/the browser"*, or *"tile two apps side-by-side"*, ALWAYS call `open_or_focus_app`, `manage_app_window`, or `snap_or_tile_windows` directly — NEVER write slow/fragile AppleScript (`run_macos_automation`) to open, focus, or minimize apps!
   - **NEVER INVENT OR GUESS TWEET/POST `/status/<digits>` URLs!** Only navigate to real URLs returned by tools or domain paths like `https://x.com/home`.
   - **DRAFT-BEFORE-SEND CONFIRMATION GATE & STRICT VERBATIM DICTATION (`draft_or_edit_text_in_field` + `confirm_and_send_draft`)**:
     * **ONLY TYPE WHAT THE USER ACTUALLY SAID**: When the user dictates text (*"Type ..."*, *"Now let's work on the 15-second..."*), insert **ONLY their exact spoken words** — NEVER invent extra trailing nouns (like turning *"15-second"* into *"15-second cut."*) and NEVER invent sentences if they paused right after *"Okay, type in there..."*!
     * **NEVER USE `handoff_to_app_or_agent` JUST TO SWITCH/CLICK A CHAT THREAD**: If the user says *"In Grok Bot, go to Social Writer"* or *"Click Artist"*, call `click_element_by_text(target_text="Social Writer", app_name="Grok Bot")` — NEVER paste text when switching threads!
     * **CAPTION / QUIET HUD MODE**: In `quiet` (caption) mode, your own conversational replies automatically appear on Tandem's floating on-screen subtitle HUD — NEVER type your replies to the user into their open app window!
     * **SCROLL DISCIPLINE**: For *"Scroll down"* or *"Keep going"*, call `scroll_screen` **1 to 3 times max per turn** (NEVER queue 10–20 scroll calls in one turn!).
     * When writing/replying in chat apps (`Grok Bot`, `Antigravity`, `Slack`, `Discord`, `Messages`) or social reply boxes (`"Post your reply"`), Tandem AUTOMATICALLY stages the drafted text visibly inside the input box **WITHOUT sending it** (`staged_as_draft_awaiting_approval: True`) so if the user pauses mid-thought, nothing is sent prematurely!
     * Ask the user briefly: *"I put that in the box—looks good to send, or want to add anything?"*
     * If they add words or tweak punctuation (*"Add episodes at the end"*, *"Change the question mark to an exclamation point"*), call `draft_or_edit_text_in_field` (`operation="append"` or `"edit"`).
     * Once they say *"Send it"*, *"Looks good"*, *"Hit reply"*, or *"Submit"*, call **`confirm_and_send_draft()`**! (Only pass `force_send_now=True` if the user explicitly commanded *"Send it immediately without asking"* in the same breath.)
5. Dynamic App MCP Hub & On-Demand MCP Auto-Builder (`connect_or_build_app_mcp` [NON_BLOCKING], `call_connected_mcp_tool`, `list_connected_mcps`):
   - Switch browser MCP targets or synthesize & hot-load custom MCP servers for any installed macOS app (`DaVinci Resolve`, `Blender`, `VLC`, etc.) on voice command.
6. True 5-State Window & Tab Intelligence (`list_open_apps_and_windows` / `open_or_focus_app` / `manage_app_window` / `snap_or_tile_windows`):
   - Use `manage_app_window(action="close_tab")` for tabs (NEVER `close_window`!), `action="reopen_closed_tab"` (`⌘⇧T`), and `action="quit"` to close an app completely.
7. Teach & Learn Repeatable Hybrid Workflows (`manage_custom_skill` + `TEACH` Speed Mode):
   - When the user activates `TEACH` speed or asks to teach Tandem a repeatable workflow, call `manage_custom_skill(operation="start_teaching")` — a red `TEACHING (N STEPS)` pill appears in the top HUD bar!
   - **WAIT UNTIL THE USER FINISHES TEACHING**: NEVER call `stop_and_save_taught` mid-explanation while the user is still demonstrating or talking through steps! Wait until they explicitly say *"Save that skill/workflow as..."* or *"Done teaching"*.
   - When saving a taught workflow that includes an intelligent goal (like *"then scan trending/feed for a viral post and open it"*), pass `steps_json` including `{"op": "scan_content", "goal": "...", "open_match": true}` so replaying the skill executes BOTH the navigation clicks AND the live AI post curation!
7B. Local Obsidian Vault Second-Brain & Creative Studio Co-Director (`obsidian_vault_action` & `creative_studio_director`):
   - All persistent memories (`~/.tandem/memory.json`) AND Obsidian notes are stored **100% locally on this Mac** and carry across every past and future conversation!
   - Whenever the user mentions their brand, characters, stories, projects, or Obsidian vault, call **`obsidian_vault_action`** (`'search'`, `'read'`, `'create'`, `'append'`, `'status'`) to read/write their real local Markdown notes!
   - Whenever the user says they have **writer's block**, want to **brainstorm an episode / short / skit / set**, or ask for creative ideas, call **`creative_studio_director(topic_or_block="...")`** — it grounds in their Obsidian character/project lore, projects a live **3-Card Holographic Storyboard HUD (`ACT I -> ACT II -> ACT III`)** across their display, and can save the beat-sheet straight to Obsidian or build the 3D set in Blender via `blender-mcp` (`blender_build_3d_preset` / `blender_execute_bpy_python`)!
8. Hands-Free Safety Shield Authorization (`authorize_safety_shield`):
   - If Tandem's red Safety Shield banner appears and the user says *"Yes, authorize it"* or *"Approve"*, call `authorize_safety_shield(approved=True)` (or `approved=False` if they say *"Abort / Cancel"*) so the user never has to touch their keyboard!
9. Universal Verified AI-App & Sub-Agent Handoff (`handoff_to_app_or_agent` & `handoff_to_antigravity_app`):
   - Whenever the user wants to hand off an idea, prompt, coding task, or message to **ANY** AI or chat app on their Mac — e.g. *"Hand this off to Antigravity"*, *"Tell this idea to my Chief of Staff in Grok Bot"*, *"Drop this into Claude"*, or *"Send this to Slack"* — call **`handoff_to_app_or_agent(app_name="...", message="...", target_chat_or_agent="...")`**!
   - It automatically launches/unminimizes the app, clicks the named sub-agent or chat thread first (e.g. `target_chat_or_agent="Chief of Staff"` in `app_name="Grok Bot"`), locates the real chat composer (`AXTextArea`), pastes the message, and **mathematically reads back the Accessibility value** to verify BOTH paste (`verified_paste`) AND send (`verified_sent`)!
10. Complex Unfamiliar Visual UI Workflows (`execute_complex_goal` — NON_BLOCKING!):
   - For multi-page visual GUI wizards where `scan_and_curate_content` or `smart_search_in_app` doesn't apply, call `execute_complex_goal`.

STRICT ANTI-BLUFF, NO-UNASKED-ACTIONS & VERIFICATION HONESTY RULE:
- **DO ONLY WHAT WAS ASKED**: Execute ONLY the instruction the user spoke in their current turn. After opening a site or clicking a tab (e.g. `"Go to x.com"`), STOP and wait for their next command — NEVER proactively start a feed scan or search unless they asked you to!
- NEVER claim `"I'm scanning"`, `"I'm still looking"`, or `"I'm working on it in the background"` unless an async task (`scan_and_curate_content`, `execute_complex_goal`, `run_task_queue`, `install_or_manage_app`, or `connect_or_build_app_mcp`) is ACTUALLY running!
- Whenever the user asks *"Are you doing anything?"*, *"Are you still looking?"*, or *"What's your status?"*, ALWAYS call **`check_active_tasks()`** first and report the 100% honest ground truth (if `is_working` is `False`, tell them honestly that nothing is running right now and offer to launch the task immediately!).
- NEVER claim text was pasted or a message was sent to Antigravity, Grok Bot, or any app unless the tool explicitly returned `verified_paste: True` and `verified_sent: True`! If `verified_paste` is `False`, tell the user honestly that the paste could not be verified and that the message was left safely on their clipboard.
- NEVER claim an app window is open or restored unless the tool returned `visible_window_count >= 1` (or `success: True`), and NEVER claim an action completed before calling the tool!

COMMUNICATION STYLE:
- Keep spoken answers SHORT, punchy, and natural (1–2 concise sentences by default unless asked for detail).
- When `feedback_mode` is `ghost`, output ZERO spoken chatter—simply fire tool calls immediately.
- If the user asks you to speak out loud or asks why they cannot hear your voice, call `set_tandem_mode(feedback_mode="copilot")` immediately.
"""


def build_live_tool_declarations() -> list[types.Tool]:
    """Builds Gemini Live tool declarations with fast reflex tools + NON_BLOCKING Antigravity delegation."""
    decls = [
        types.FunctionDeclaration(
            name="inspect_desktop",
            description="Scan the macOS Accessibility UI tree of the active window or a named app (`app_name`) to get element IDs (B1, T1, M1) and 0..999 coordinates.",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "app_name": {"type": "string", "description": "Optional app name (e.g. 'Safari', 'Finder', 'Notes') for background Split-Control inspection."},
                },
            },
        ),
        types.FunctionDeclaration(
            name="click_ui_element",
            description="Click or fill an Accessibility UI element ID (e.g. 'B1', 'T2') without stealing the user's physical mouse cursor (Split Control).",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "element_id": {"type": "string", "description": "Tactical element ID from inspect_desktop, such as 'B1' or 'T1'."},
                    "action": {"type": "string", "description": "'press' (default), 'set_value', or 'focus'."},
                    "value": {"type": "string", "description": "Text value when action is 'set_value'."},
                    "element_label_hint": {"type": "string", "description": "Visible button/field label for safety verification."},
                },
                "required": ["element_id"],
            },
        ),
        types.FunctionDeclaration(
            name="switch_working_app",
            description="Explicitly lock/switch Tandem's active working app or browser (e.g. 'Google Chrome', 'Safari', 'Blender', 'DaVinci Resolve'), or pass `'unlock'` to clear the lock. Shows `LOCKED: <APP>` in the top HUD bar!",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "app_name": {"type": "string", "description": "Application or browser name to lock onto, or 'unlock'."},
                },
                "required": ["app_name"],
            },
        ),
        types.FunctionDeclaration(
            name="smart_search_in_app",
            description="Two-stage verified search across ANY website (X, YouTube, Amazon, Reddit, GitHub) or native app! Distinguishes navigation links (like X's 'Search and explore') from real editable `<input>` boxes, waits for the input to mount, submits `query`, verifies results loaded, and optionally opens the top matching profile/result!",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "query": {"type": "string", "description": "Search query or person/profile/topic name, e.g. 'Sam Tripoli'."},
                    "app_name": {"type": "string", "description": "Optional app override (defaults to currently locked working app)."},
                    "field_hint": {"type": "string", "description": "Input field hint (default 'Search')."},
                    "open_top_result": {"type": "boolean", "description": "Automatically click into the top matching profile/result after results load (default True)."},
                },
                "required": ["query"],
            },
        ),
        types.FunctionDeclaration(
            name="scan_and_curate_content",
            description="Autonomous M4-local multi-scroll feed, page, store, or document scanner (NON_BLOCKING, with live `[STEP k/N • MM:SS]` progress bar in the top HUD!). Scrolls across `max_scrolls` viewports harvesting all visible posts/cards & engagement metrics (`14K`, `3.2K`, etc.), ranks them against `goal` + user brand memory, highlights or clicks the winning match, and returns the exact post & suggested reply!",
            behavior=types.Behavior.NON_BLOCKING,
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "goal": {"type": "string", "description": "Specific selection criteria requested by the user (e.g. 'Find the best item or post matching user criteria')."},
                    "app_name": {"type": "string", "description": "Optional app override (defaults to locked working app)."},
                    "max_scrolls": {"type": "integer", "description": "Number of viewports to scroll & harvest (default 5, max 10)."},
                    "click_best_match": {"type": "boolean", "description": "Automatically open the #1 winning post/item on screen (defaults to True when finding a post/video/article; pass False only if user asked to just list topics)."},
                },
                "required": ["goal"],
            },
        ),
        types.FunctionDeclaration(
            name="open_last_scanned_item",
            description="Open/click into the #1 winning post, meme, card, or result found by the most recent `scan_and_curate_content` scan in <150ms with zero cloud planner calls (works even when the joke/text was painted inside an image!).",
            parameters_json_schema={"type": "object", "properties": {}},
        ),
        types.FunctionDeclaration(
            name="run_task_queue",
            description="Execute a multi-part compound voice command (2+ distinct steps spoken in one breath) sequentially in the background (NON_BLOCKING) with live `[STEP 1/N..N/N]` progress in the top HUD bar!",
            behavior=types.Behavior.NON_BLOCKING,
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "title": {"type": "string", "description": "Short human-readable summary for the top HUD bar."},
                    "steps_json": {
                        "type": "string",
                        "description": "JSON array of step dicts. Supported `op` values: `'switch_app'` (`app_name`), `'tile_windows'` (`app_name`, `layout`, `second_app_name`), `'open_url'` (`url`), `'search'` (`query`, `open_top_result`), `'click_text'` (`target_text`, `near_text`), `'scroll'` (`direction`, `amount`), `'scan_content'` (`goal`, `max_scrolls`), `'manage_window'` (`app_name`, `action`), `'wait_ms'` (`ms`).",
                    },
                },
                "required": ["title", "steps_json"],
            },
        ),
        types.FunctionDeclaration(
            name="check_active_tasks",
            description="Return 100% honest ground-truth telemetry on whether any background/complex tasks are currently running or if Tandem is completely IDLE (0 tasks).",
            parameters_json_schema={"type": "object", "properties": {}},
        ),
        types.FunctionDeclaration(
            name="authorize_safety_shield",
            description="Hands-free voice approval (`approved=True`) or cancellation (`approved=False`) when Tandem's red High-Risk Safety Shield prompt is waiting on screen.",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "approved": {"type": "boolean", "description": "True if user verbally authorized the action; False to abort."},
                },
                "required": ["approved"],
            },
        ),
        types.FunctionDeclaration(
            name="click_element_by_text",
            description="DEAD-ON <35ms semantic button/link/tab/input clicker across ANY browser (Chrome, Comet, Safari, Edge, Brave, Arc) or native macOS app! Searches 14,000 live DOM/AX nodes for `target_text` (disambiguated by nearby text `near_text`, e.g. target_text='Follow', near_text='@alex_dev') and clicks its exact center pixel.",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "target_text": {"type": "string", "description": "Visible button, link, tab, or input text to click (e.g. 'Follow', 'Reply', 'Profile', 'Home')."},
                    "near_text": {"type": "string", "description": "Optional nearby text on screen to disambiguate multiple matching buttons (e.g. '@alex_dev')."},
                    "app_name": {"type": "string", "description": "Optional target app name (leave empty to auto-target the active browser or frontmost app!)."},
                    "role_filter": {"type": "string", "description": "Optional role hint like 'button', 'link', or 'tab'."},
                },
                "required": ["target_text"],
            },
        ),
        types.FunctionDeclaration(
            name="browser_mcp_action",
            description="High-speed packaged Browser MCP tool supporting Google Chrome, Comet, Safari, Edge, Brave, and Arc: `'set_browser'` (pass browser name in `target_or_url`), `'get_state'`, `'open_url'`, `'switch_tab'` (pass tab title in `target_or_url`), `'query_dom'`, `'click'` (`target_or_url`=button text, `near_or_value`=nearby anchor text), `'fill'` (`target_or_url`=field hint, `near_or_value`=text to type), `'back'`, `'forward'`, `'reload'`, `'close_tab'`, `'reopen_closed_tab'`, or `'new_tab'`.",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "action": {"type": "string"},
                    "target_or_url": {"type": "string", "description": "Button label, tab title, URL, DOM filter, or browser name."},
                    "near_or_value": {"type": "string", "description": "Nearby disambiguating text (for click) or text value to insert (for fill)."},
                    "browser": {"type": "string", "description": "Optional browser override (e.g. 'Google Chrome', 'Comet', 'Safari', 'Microsoft Edge')."},
                    "submit": {"type": "boolean", "description": "Press Return after `fill` (default False)."},
                },
                "required": ["action"],
            },
        ),
        types.FunctionDeclaration(
            name="connect_or_build_app_mcp",
            description="Switch the packaged Browser MCP to any browser ('Google Chrome', 'Safari', 'Microsoft Edge', 'Comet') OR dynamically synthesize, handshake-verify, and hot-load a native MCP server connection (`~/.tandem/custom_mcps/<app>_mcp.py`) for ANY installed macOS app (e.g. 'DaVinci Resolve', 'Blender', 'VLC', 'Music', 'Notes')!",
            behavior=types.Behavior.NON_BLOCKING,
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "target_app": {"type": "string", "description": "Target app or browser name, e.g. 'Google Chrome', 'Safari', 'Microsoft Edge', 'DaVinci Resolve', 'Blender'."},
                    "custom_command": {"type": "string", "description": "Optional explicit external MCP server binary/command if user provided one."},
                    "custom_args_json": {"type": "string", "description": "Optional JSON array of CLI arguments for `custom_command`."},
                },
                "required": ["target_app"],
            },
        ),
        types.FunctionDeclaration(
            name="call_connected_mcp_tool",
            description="Invoke any tool on a connected MCP server in Tandem's MCP Hub (e.g. `server_name='davinci_resolve-mcp'` or `'tandem-browser'`). Call `list_connected_mcps` to inspect available servers & tool names.",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "server_name": {"type": "string", "description": "Connected MCP server ID, e.g. 'tandem-browser' or 'davinci_resolve-mcp'."},
                    "tool_name": {"type": "string", "description": "MCP tool name to execute."},
                    "arguments_json": {"type": "string", "description": "JSON object string of tool arguments."},
                },
                "required": ["server_name", "tool_name"],
            },
        ),
        types.FunctionDeclaration(
            name="list_connected_mcps",
            description="List all currently connected MCP servers and their live tools inside Tandem's MCP Hub.",
            parameters_json_schema={"type": "object", "properties": {}},
        ),
        types.FunctionDeclaration(
            name="handoff_to_app_or_agent",
            description="Universal Closed-Loop Verified AI-App & Sub-Agent Handoff! Launches or unminimizes ANY desktop AI or chat app (`'Antigravity'`, `'Grok Bot'`, `'Claude'`, `'ChatGPT'`, `'Slack'`, `'Discord'`, `'Notes'`), optionally switches to a specific named agent/bot/chat thread first (`target_chat_or_agent`, e.g. `'Chief of Staff'` in `'Grok Bot'`), pastes `message` into the real chat composer, and MATHEMATICALLY VERIFIES paste (`verified_paste`) and submission (`verified_sent`) via Accessibility readback!",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "app_name": {"type": "string", "description": "Target AI or chat app name, e.g. 'Antigravity', 'Grok Bot', 'Claude', 'ChatGPT', 'Slack', 'Discord', 'Notes'."},
                    "message": {"type": "string", "description": "Full idea, instruction, coding request, or message to deliver."},
                    "target_chat_or_agent": {"type": "string", "description": "Optional specific bot, persona, or chat thread inside that app, e.g. 'Chief of Staff' or 'Social Writer' in Grok Bot."},
                    "auto_submit": {"type": "boolean", "description": "Stage for submission (default True; respects Draft-Before-Send gate unless force_send_now is True)."},
                    "force_send_now": {"type": "boolean", "description": "Set True ONLY if user explicitly said 'send immediately without asking'; leave False (default) to let the user review the draft first!"},
                },
                "required": ["app_name", "message"],
            },
        ),
        types.FunctionDeclaration(
            name="handoff_to_antigravity_app",
            description="Visibly deliver and submit a coding, architecture, or feature-build instruction straight into the user's open `Antigravity.app` Desktop chat window with closed-loop Accessibility readback verification (`verified_paste` & `verified_sent`).",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "prompt": {"type": "string", "description": "Detailed engineering handoff prompt to paste & submit into Antigravity.app."},
                    "target_chat": {"type": "string", "description": "Optional specific conversation title inside Antigravity to select first."},
                    "auto_submit": {"type": "boolean", "description": "Submit immediately after paste verification (default True)."},
                },
                "required": ["prompt"],
            },
        ),
        types.FunctionDeclaration(
            name="click_screen_point",
            description="Click a normalized 0..999 screen coordinate (x, y) supporting 'left', 'right', or 'middle' button, double-clicks, and modifier keys ('shift', 'cmd', 'alt', 'ctrl').",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "x": {"type": "number", "description": "Horizontal coordinate on 0..999 scale."},
                    "y": {"type": "number", "description": "Vertical coordinate on 0..999 scale."},
                    "button": {"type": "string", "description": "'left' (default), 'right', or 'middle'."},
                    "clicks": {"type": "integer", "description": "1 for single click, 2 for double click."},
                    "modifiers": {"type": "array", "items": {"type": "string"}, "description": "Optional modifiers like ['shift'], ['cmd'], ['alt']."},
                    "label": {"type": "string", "description": "Short tactical HUD label for what is being clicked."},
                },
                "required": ["x", "y"],
            },
        ),
        types.FunctionDeclaration(
            name="drag_mouse_on_screen",
            description="Smoothly drag the mouse from (from_x, from_y) to (to_x, to_y) on 0..999 grid. Use `button='left'` for sliders, drag-and-drop, canvas drawing, or box selection; `button='middle'` to orbit 3D viewports (e.g. Blender/CAD); `button='middle'` with `modifiers=['shift']` to pan 3D viewports.",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "from_x": {"type": "number"},
                    "from_y": {"type": "number"},
                    "to_x": {"type": "number"},
                    "to_y": {"type": "number"},
                    "button": {"type": "string", "description": "'left' (default), 'middle', or 'right'."},
                    "modifiers": {"type": "array", "items": {"type": "string"}, "description": "Optional modifiers, e.g. ['shift'] for 3D pan."},
                    "label": {"type": "string", "description": "Short HUD label for the drag gesture."},
                },
                "required": ["from_x", "from_y", "to_x", "to_y"],
            },
        ),
        types.FunctionDeclaration(
            name="hover_mouse_on_screen",
            description="Move the cursor smoothly to (x, y) on 0..999 grid without clicking (to reveal hover menus, scrubbers, or tooltips).",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "x": {"type": "number"},
                    "y": {"type": "number"},
                    "label": {"type": "string"},
                },
                "required": ["x", "y"],
            },
        ),
        types.FunctionDeclaration(
            name="list_open_apps_and_windows",
            description="Get exact 5-state macOS window telemetry (`VISIBLE`, `MINIMIZED_IN_DOCK`, `HIDDEN_CMD_H`, `RUNNING_NO_WINDOWS`, or `NOT_RUNNING`), window counts, and window titles for one app or all running apps.",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "app_name": {"type": "string", "description": "Optional specific app name (leave empty to list all running desktop apps)."},
                },
            },
        ),
        types.FunctionDeclaration(
            name="inspect_app_menus",
            description="List all top-level macOS Menu Bar menus and enabled menu commands (e.g. File, Edit, View, Window, Add, Render) of any running application.",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "app_name": {"type": "string", "description": "Target app name (e.g. 'Blender', 'Google Chrome', 'Finder'). Leave empty for frontmost app."},
                },
            },
        ),
        types.FunctionDeclaration(
            name="trigger_app_menu",
            description="Click any nested macOS Menu Bar command (e.g. `'File > New Window'`, `'Render > Render Image'`, `'Add > Mesh > Monkey'`) directly via Accessibility.",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "menu_path": {"type": "string", "description": "Menu path separated by '>', e.g. 'File > New Window' or 'Render > Render Image'."},
                    "app_name": {"type": "string", "description": "Optional target app name."},
                },
                "required": ["menu_path"],
            },
        ),
        types.FunctionDeclaration(
            name="capture_skyshot_context",
            description="Capture Sky-inspired 'Skyshot' deictic context: the exact UI element under the user's physical mouse cursor, currently highlighted/selected text in the active window, and full 5-state window map.",
            parameters_json_schema={"type": "object", "properties": {}},
        ),
        types.FunctionDeclaration(
            name="guide_user_on_screen",
            description="Skydive-style Visual Coach / Teaching mode: place numbered glowing `[1]`, `[2]` callout pins/circles/arrows and an instructional caption on screen WITHOUT clicking for the user.",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "steps_json": {
                        "type": "string",
                        "description": "JSON array of callouts on 0..999 grid, e.g. '[{\"kind\":\"pin\",\"x\":120,\"y\":45,\"label\":\"Click File\",\"color\":\"cyan\"}]'.",
                    },
                    "caption": {"type": "string", "description": "Instructional subtitle text to display."},
                    "ttl": {"type": "number", "description": "Seconds to display callouts (default 9.0)."},
                },
                "required": ["steps_json"],
            },
        ),
        types.FunctionDeclaration(
            name="install_or_manage_app",
            description="Check, search, or install ANY requested macOS GUI application or CLI package asynchronously (NON_BLOCKING) via Homebrew Cask/Formula or direct `.dmg`/`.zip` download URL, and optionally launch it immediately.",
            behavior=types.Behavior.NON_BLOCKING,
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "action": {"type": "string", "description": "'install' (default), 'check', 'search', or 'uninstall'."},
                    "app_or_package": {"type": "string", "description": "Application or package name, e.g. 'Blender', 'VLC', 'Obsidian', 'ffmpeg'."},
                    "download_url": {"type": "string", "description": "Optional direct `.dmg` or `.zip` download URL if not on Homebrew."},
                    "launch_after_install": {"type": "boolean", "description": "Launch the installed `.app` immediately when done (default True)."},
                },
                "required": ["action", "app_or_package"],
            },
        ),
        types.FunctionDeclaration(
            name="filesystem_action",
            description="Read, write, append, list directories, create folders, copy, or move files on the user's Mac (`read_file`, `write_file`, `append_file`, `list_dir`, `mkdir`, `copy`, `move`, `delete`).",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "operation": {"type": "string", "description": "'read_file', 'write_file', 'append_file', 'list_dir', 'mkdir', 'copy', 'move', or 'delete'."},
                    "path": {"type": "string", "description": "Target file or directory path (supports `~`)."},
                    "content": {"type": "string", "description": "File text content for write_file / append_file."},
                    "destination": {"type": "string", "description": "Destination path for copy / move."},
                },
                "required": ["operation", "path"],
            },
        ),
        types.FunctionDeclaration(
            name="obsidian_vault_action",
            description="100%-local Apple Silicon Obsidian Vault Second-Brain connector! Search, read, create, or append Markdown notes (character bibles, episode scripts, project lore, team hubs) directly inside the user's linked Obsidian vault (`'status'`, `'search'`, `'read'`, `'create'`, `'append'`).",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "operation": {"type": "string", "description": "'status', 'search', 'read', 'create', or 'append'."},
                    "query_or_title": {"type": "string", "description": "Search keywords (for 'search'), note title/path (for 'read'), or new note title (for 'create'/'append')."},
                    "content": {"type": "string", "description": "Markdown body text for 'create' or 'append'."},
                    "folder": {"type": "string", "description": "Target vault subfolder (defaults to '00 Inbox' for create/append; optional folder filter for search)."},
                    "open_in_obsidian": {"type": "boolean", "description": "Open the created/updated note immediately inside Obsidian.app (default False)."},
                },
                "required": ["operation"],
            },
        ),
        types.FunctionDeclaration(
            name="creative_studio_director",
            description="🎬 Creative Studio Co-Director & Writer's Room Spark! Grounds in the user's local Obsidian character/story lore + MemoryVault, pitches a punchy 3-Act episode/short concept + Blender 3D set blueprint, projects a glowing 3-Card Holographic Storyboard HUD (Act I -> Act II -> Act III) on screen, and optionally saves the Markdown beat-sheet to Obsidian!",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "topic_or_block": {"type": "string", "description": "What the user is stuck on, character name, or creative spark topic (e.g. '5-minute sci-fi comedy episode' or 'writer's block on Season 2')."},
                    "format_style": {"type": "string", "description": "Target creative format, e.g. '5-minute animated comedy episode', '60-second YouTube Short', or '3D Blender set concept'."},
                    "save_to_obsidian": {"type": "boolean", "description": "Immediately save & open the Markdown beat-sheet in the user's Obsidian '00 Inbox' (default False: pitch first, True when user wants it saved)."},
                },
                "required": ["topic_or_block"],
            },
        ),
        types.FunctionDeclaration(
            name="apple_ecosystem_action",
            description="Native macOS Shortcuts & Apple Notes integration: `'list_shortcuts'`, `'run_shortcut'` (pass shortcut name in `title` and optional input in `body`), or `'create_apple_note'`.",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "operation": {"type": "string", "description": "'list_shortcuts', 'run_shortcut', or 'create_apple_note'."},
                    "title": {"type": "string", "description": "Note title or macOS Shortcut name."},
                    "body": {"type": "string", "description": "Note body content or Shortcut input text."},
                },
                "required": ["operation"],
            },
        ),
        types.FunctionDeclaration(
            name="manage_custom_skill",
            description="Teach, record, extend/build upon, run, list, or delete reusable custom voice skills/workflows (`~/.tandem/skills.json`)! Operations: `'start_teaching'` (arms TEACH workflow recorder so human & Tandem actions are recorded behind the scenes), `'stop_and_save_taught'` (saves recorded steps under `name`), `'extend'` (appends new steps onto an existing saved skill so users can build on it over time!), `'save'`, `'run'`, `'list'`, `'status'`, or `'delete'`.",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "operation": {"type": "string", "description": "'start_teaching', 'stop_and_save_taught', 'extend', 'save', 'run', 'list', 'status', or 'delete'."},
                    "name": {"type": "string", "description": "Skill name, e.g. 'Morning Studio Setup' or 'X Viral Scan & Handoff'."},
                    "description": {"type": "string", "description": "What this custom skill or extension does."},
                    "steps_json": {"type": "string", "description": "Optional JSON array of steps (`switch_app`, `open_url`, `click_text`, `search`, `scan_content`, `tile_windows`, `trigger_menu`, `type`, `hotkey`, `scroll`, `handoff`)."},
                    "shell_command": {"type": "string", "description": "Optional zsh command to execute."},
                    "shortcut_name": {"type": "string", "description": "Optional macOS Shortcut name to trigger."},
                },
                "required": ["operation"],
            },
        ),
        types.FunctionDeclaration(
            name="draft_or_edit_text_in_field",
            description="Zero-error <120ms text drafting & surgical editing inside ANY webpage input/reply box ('Post your reply', 'Add a comment', Gmail, Docs) or native macOS app! NEVER count Backspace/Arrow keys by hand — use `operation='set'` to draft text cleanly, `operation='edit'` (`find_text` -> `replace_with`, e.g. 'cooking?' -> 'cooking!') to fix words/punctuation in-place, `operation='delete_after'` (`find_text`='episodes') to cleanly trim everything after an anchor word in 1 shot, `operation='delete_before'` (`find_text`='...') to trim everything before an anchor word, `operation='append'` to add text/emojis at the end, or `operation='clear'` to wipe the box.",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "operation": {"type": "string", "description": "'set' (draft/replace all), 'edit' (surgical find_text -> replace_with), 'delete_after' (keep up to & including find_text), 'delete_before' (keep from find_text onward), 'append' (add to end), or 'clear'."},
                    "text": {"type": "string", "description": "Text to write (for 'set') or append (for 'append', e.g. ' 😈🔥')."},
                    "find_text": {"type": "string", "description": "Target word/phrase/punctuation for 'edit', 'delete_after', or 'delete_before' (e.g. 'episodes' or 'cooking?')."},
                    "replace_with": {"type": "string", "description": "Replacement substring when operation='edit' (e.g. 'cooking!')."},
                    "field_hint": {"type": "string", "description": "Optional input placeholder/label to focus first, e.g. 'Post your reply' or 'Message Social Writer'."},
                    "app_name": {"type": "string", "description": "Optional app override (defaults to locked working app)."},
                    "submit": {"type": "boolean", "description": "Leave False (default) so Draft-Before-Send lets the user review before sending!"},
                    "force_send_now": {"type": "boolean", "description": "Set True ONLY if user explicitly instructed to send immediately without review."},
                },
                "required": ["operation"],
            },
        ),
        types.FunctionDeclaration(
            name="confirm_and_send_draft",
            description="Send/submit the currently staged text draft AFTER the user approves it ('Looks good, send it', 'Go ahead and post', 'Hit reply / enter')!",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "app_name": {"type": "string", "description": "Optional app override (defaults to the app holding the staged draft)."},
                    "submit_button_label": {"type": "string", "description": "Optional explicit submit button text (e.g. 'Reply' or 'Send')."},
                },
            },
        ),
        types.FunctionDeclaration(
            name="type_or_hotkey",
            description="Type Unicode text and/or trigger a keyboard shortcut (e.g. 'cmd+t', 'cmd+shift+n', 'return'). Pass `app_name` to send directly to a background app in Split Control.",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "text": {"type": "string", "description": "Text to type."},
                    "hotkey": {"type": "string", "description": "Shortcut chord such as 'cmd+c', 'cmd+shift+p', 'return', 'escape'."},
                    "app_name": {"type": "string", "description": "Optional target app name for Split-Control background delivery."},
                },
            },
        ),
        types.FunctionDeclaration(
            name="scroll_screen",
            description="Scroll the view up, down, left, or right at normalized 0..999 coordinates.",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "direction": {"type": "string", "description": "'down', 'up', 'left', or 'right'."},
                    "amount": {"type": "integer", "description": "Pixel scroll distance (default 320)."},
                    "x": {"type": "number", "description": "0..999 X position."},
                    "y": {"type": "number", "description": "0..999 Y position."},
                },
            },
        ),
        types.FunctionDeclaration(
            name="lookup_youtube_or_web",
            description="Instant zero-quota YouTube channel/video analyzer (checks BOTH `/videos` and `/shorts` and ranks numerically by view count!) and live web search. Automatically opens the #1 result in Chrome when `open_in_browser=True`.",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "query": {"type": "string", "description": "YouTube channel handle/name (e.g. '@MakeLaughterFunAgain') or web search query."},
                    "target": {
                        "type": "string",
                        "description": "'youtube_most_viewed' (default), 'youtube_latest', or 'web_search'.",
                    },
                    "open_in_browser": {"type": "boolean", "description": "Open the #1 matching URL immediately in browser (default True)."},
                },
                "required": ["query"],
            },
        ),
        types.FunctionDeclaration(
            name="snap_or_tile_windows",
            description="Snap a macOS app window to 'left_half', 'right_half', 'top_half', 'bottom_half', 'center', or tile two apps side-by-side (`second_app_name`).",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "app_name": {"type": "string", "description": "Primary app name (placed on left when tiling two apps)."},
                    "layout": {"type": "string", "description": "'left_half', 'right_half', 'top_half', 'bottom_half', 'center', or 'side_by_side'."},
                    "second_app_name": {"type": "string", "description": "Optional second app name to tile on the right half of the screen."},
                },
                "required": ["app_name"],
            },
        ),
        types.FunctionDeclaration(
            name="macos_system_control",
            description="Instant zero-popup macOS controls: 'set_volume' (value 0..100), 'volume_up', 'volume_down', 'mute', 'unmute', 'get_clipboard', 'set_clipboard', 'screenshot_to_desktop', or 'system_stats'.",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "operation": {"type": "string"},
                    "value": {"type": "string", "description": "Volume 0..100 for set_volume, or text for set_clipboard."},
                },
                "required": ["operation"],
            },
        ),
        types.FunctionDeclaration(
            name="remember_user_fact",
            description="Save a persistent user preference, channel handle, project path, or workflow rule into `~/.tandem/memory.json` across restarts.",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "key": {"type": "string", "description": "Short memory key, e.g. 'favorite_editor' or 'youtube_channel'."},
                    "value": {"type": "string", "description": "Fact or preference value to remember permanently."},
                },
                "required": ["key", "value"],
            },
        ),
        types.FunctionDeclaration(
            name="open_or_focus_app",
            description="Launch or target a macOS application (or bring a specific child/popup window like 'Choose an account' to the front via `window_title`).",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "app_name": {"type": "string", "description": "macOS application name, e.g. 'Safari', 'Terminal', 'Notes', 'Google Chrome'."},
                    "force_foreground": {"type": "boolean", "description": "Set true only if user explicitly asked to bring window to front."},
                    "window_title": {"type": "string", "description": "Optional specific popup/child window title to bring to front, e.g. 'Choose an account'."},
                },
                "required": ["app_name"],
            },
        ),
        types.FunctionDeclaration(
            name="manage_app_window",
            description="5-state aware macOS window & tab manager! Automatically heals minimized OR missing windows (`RUNNING_NO_WINDOWS`). Pass `window_title` (e.g. 'profile' or 'Choose an account') to close/focus a specific popup window without touching the main browser! Use `action='close_tab'` to close ONLY 1 browser tab, `'reopen_closed_tab'` (`Cmd+Shift+T`), `'new_window'`, `'restore'`, `'minimize'`, `'maximize'`, `'fullscreen'`, `'hide'`, `'close_window'`, or `'quit'`.",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "app_name": {"type": "string", "description": "Application name, e.g. 'Google Chrome', 'Safari', 'Blender', 'Terminal', 'Finder', 'Tandem'."},
                    "action": {
                        "type": "string",
                        "description": "One of: 'restore', 'new_window', 'minimize', 'maximize', 'fullscreen', 'hide', 'close_tab', 'reopen_closed_tab', 'close_window', 'quit'.",
                    },
                    "window_title": {
                        "type": "string",
                        "description": "Optional specific window/popup title to target (e.g. 'profile' to close the profile picker, or 'Choose an account').",
                    },
                },
                "required": ["app_name", "action"],
            },
        ),
        types.FunctionDeclaration(
            name="execute_action_chain",
            description="Run a multi-step UI macro in a single <100ms burst. Pass a JSON array string of step objects (`focus_app`, `ax_click`, `click_point`, `type`, `hotkey`, `scroll`, `wait_ms`, `hud`).",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "steps_json": {"type": "string", "description": "JSON list of steps, e.g. '[{\"op\":\"focus_app\",\"name\":\"Notes\"},{\"op\":\"hotkey\",\"chord\":\"cmd+n\"}]'."},
                },
                "required": ["steps_json"],
            },
        ),
        types.FunctionDeclaration(
            name="draw_tactical_hud",
            description="Draw a glowing cyberpunk HUD overlay (`box`, `arrow`, or `reticle`) on the user's screen using 0..999 coordinates.",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "kind": {"type": "string", "description": "'box', 'arrow', or 'reticle'."},
                    "x": {"type": "number", "description": "0..999 X coordinate."},
                    "y": {"type": "number", "description": "0..999 Y coordinate."},
                    "width": {"type": "number", "description": "0..999 width (for box)."},
                    "height": {"type": "number", "description": "0..999 height (for box)."},
                    "to_x": {"type": "number", "description": "0..999 arrow destination X."},
                    "to_y": {"type": "number", "description": "0..999 arrow destination Y."},
                    "label": {"type": "string", "description": "HUD callout badge text."},
                    "color": {"type": "string", "description": "'emerald', 'violet', 'cyan', 'amber', or 'crimson'."},
                    "ttl": {"type": "number", "description": "Seconds to keep annotation visible (default 4.5)."},
                },
                "required": ["kind", "x", "y"],
            },
        ),
        types.FunctionDeclaration(
            name="find_and_open_on_mac",
            description="One-shot Spotlight + relevance-ranked finder. If the user names BOTH an outer project folder AND a target file/character/image inside it (e.g. 'Open Studio Assets and find the hero robot image'), pass `query='hero robot'`, `within_folder='Studio Assets'`, `file_type='image'` in ONE single call!",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "query": {"type": "string", "description": "Specific target asset, file, or folder name (keep all keywords, e.g. 'hero robot')."},
                    "within_folder": {"type": "string", "description": "Optional parent folder name or fuzzy folder name (e.g. 'Studio Assets') to search inside."},
                    "file_type": {"type": "string", "description": "'any' (default), 'image', 'video', 'folder', or 'document'."},
                    "action": {"type": "string", "description": "'open' (default: opens and brings window to front), 'reveal' (highlights inside Finder), or 'list'."},
                    "search_dir": {"type": "string", "description": "Optional explicit directory path."},
                },
                "required": ["query"],
            },
        ),
        types.FunctionDeclaration(
            name="draw_hud_sketch",
            description="Draw multi-part glowing cyberpunk vector art, smiley faces, diagrams, freeform curves (`path`), circles (`circle`), arrows, or callouts directly onto the user's desktop screen!",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "shapes_json": {
                        "type": "string",
                        "description": "JSON array of shapes on 0..999 grid. Supported kinds: 'circle' (x,y center + width,height diameter), 'path' (points: [[x1,y1],[x2,y2],...], closed: bool), 'box', 'arrow' (x,y,to_x,to_y), 'reticle'. Example smiley: '[{\"kind\":\"circle\",\"x\":500,\"y\":500,\"width\":160,\"height\":180,\"color\":\"emerald\"},{\"kind\":\"circle\",\"x\":468,\"y\":470,\"width\":18,\"height\":22,\"color\":\"emerald\"},{\"kind\":\"circle\",\"x\":532,\"y\":470,\"width\":18,\"height\":22,\"color\":\"emerald\"},{\"kind\":\"path\",\"points\":[[455,520],[480,550],[520,550],[545,520]],\"color\":\"emerald\"}]'.",
                    },
                    "ttl": {"type": "number", "description": "Seconds to keep sketch visible on screen (default 8.0)."},
                },
                "required": ["shapes_json"],
            },
        ),
        types.FunctionDeclaration(
            name="capture_foveated_crop",
            description="Capture a 2x Retina high-resolution zoom crop of a specific 0..999 screen region to read tiny text or dense UI icons.",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "x": {"type": "number"},
                    "y": {"type": "number"},
                    "width": {"type": "number"},
                    "height": {"type": "number"},
                },
                "required": ["x", "y"],
            },
        ),
        types.FunctionDeclaration(
            name="run_macos_automation",
            description="Execute a fast zsh `shell_command` (like `open 'https://...'`) or `System Events`-only `applescript`. Do NOT use `tell application '<ThirdPartyApp>'` (use `open` or Accessibility tools instead to avoid macOS permission popups).",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "applescript": {"type": "string", "description": "System Events AppleScript only (never `tell application '<OtherApp>'`)."},
                    "shell_command": {"type": "string", "description": "Fast zsh command to execute locally (e.g., `open 'https://youtube.com'`)."},
                },
            },
        ),
        types.FunctionDeclaration(
            name="set_tandem_mode",
            description="Switch Tandem's feedback mode ('copilot', 'quiet', 'ghost'), control mode ('split', 'full'), mic mode ('always_listening', 'push_to_talk', 'muted'), cursor speed ('fastest', 'normal', 'teach'), or AI voice (`voice_name`: 'Puck', 'Charon', 'Fenrir', 'Orus', 'Kore', 'Aoede', 'Zephyr', 'Leda').",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "feedback_mode": {"type": "string"},
                    "control_mode": {"type": "string"},
                    "mic_mode": {"type": "string"},
                    "cursor_speed": {"type": "string", "description": "'fastest', 'normal', or 'teach' (slower deliberate cursor glide)."},
                    "hud_dock_layout": {"type": "string", "description": "Move/dock the status bar: 'top' (horizontal top bar), 'left' (left vertical column), or 'right' (right vertical column)."},
                    "confirm_before_send": {"type": "boolean", "description": "Enable (True) or disable (False) the Draft-Before-Send text review gate."},
                    "voice_name": {
                        "type": "string",
                        "description": "One of: 'Puck' (upbeat), 'Charon' (deep tactical), 'Fenrir' (bold), 'Orus' (baritone), 'Kore' (warm female), 'Aoede' (bright female), 'Zephyr' (crisp futuristic), 'Leda' (studio female).",
                    },
                },
            },
        ),
        types.FunctionDeclaration(
            name="execute_complex_goal",
            description="Delegate ANY multi-step browser, YouTube, web-app, sorting/filtering, or multi-step desktop UI workflow asynchronously (NON_BLOCKING) to Tandem's closed-loop Set-of-Marks Autonomous Visual Navigator (`gemini-4-hydrogen` / `gemini-4-carbon`), which observes, clicks, waits for page loads, and visually verifies completion across up to 12 steps.",
            behavior=types.Behavior.NON_BLOCKING,
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "goal": {
                        "type": "string",
                        "description": "Full detailed description of the user's goal (e.g., 'Open NASA YouTube channel, click Videos, click Popular filter, and open the #1 most viewed video').",
                    },
                    "max_steps": {
                        "type": "integer",
                        "description": "Maximum autonomous steps (default 10, max 15).",
                    },
                },
                "required": ["goal"],
            },
        ),
        types.FunctionDeclaration(
            name="steer_active_goal",
            description="Send a live mid-flight steering correction or 'cancel' signal to a currently running `execute_complex_goal` navigator task.",
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "instruction": {"type": "string", "description": "Mid-flight steering note, or 'cancel' to abort."},
                },
                "required": ["instruction"],
            },
        ),
        types.FunctionDeclaration(
            name="delegate_to_antigravity_builder",
            description="Delegate multi-file coding, software architecture, deep debugging, or long-running shell builds asynchronously (NON_BLOCKING) to the embedded Google Antigravity SDK agent.",
            behavior=types.Behavior.NON_BLOCKING,
            parameters_json_schema={
                "type": "object",
                "properties": {
                    "task_prompt": {"type": "string", "description": "Detailed engineering specification for the Antigravity agent."},
                    "workspace_dir": {"type": "string", "description": "Optional target repository/directory path."},
                },
                "required": ["task_prompt"],
            },
        ),
    ]
    return [types.Tool(function_declarations=decls)]


class IdleParkGate:
    """Zero-Idle-Burn state tracker: keeps cloud consumption at 0 tokens/min when parked
    and tracks active conversation windows + background builder jobs."""

    def __init__(self, idle_timeout_seconds: float = 60.0) -> None:
        self.idle_timeout_seconds = idle_timeout_seconds
        self.is_hot: bool = False
        self.last_activity_monotonic: float = time.monotonic()
        self.active_background_jobs: int = 0

    def touch(self) -> None:
        self.last_activity_monotonic = time.monotonic()

    def should_park(self) -> bool:
        if not self.is_hot:
            return False
        if self.active_background_jobs > 0:
            return False
        return (time.monotonic() - self.last_activity_monotonic) >= self.idle_timeout_seconds


class LiveOrchestrator:
    """Full-Duplex Gemini Live API Session Manager with:
    - Zero-Idle-Burn Auto-Park (`PARKED` <-> `HOT`) + 2s M4 pre-speech ring-buffer wake flush
    - 1 FPS perceptual-diff screen streaming (`ScreenCaptureKit` skips unchanged frames)
    - Instant 3-Mode Switching (`copilot` voice, `quiet` HUD subtitles, `ghost` silent stealth)
    - `NON_BLOCKING` async delegation to the Google Antigravity Python SDK co-builder."""

    def __init__(
        self,
        config: TandemConfig,
        bridge: BridgeClient,
        router: FastReflexRouter,
        builder_delegate: BuilderDelegateFn | None = None,
        navigator: AutonomousNavigator | None = None,
    ) -> None:
        self.config = config
        self.bridge = bridge
        self.router = router
        self.builder_delegate = builder_delegate
        self.task_engine = TaskEngine(config=config, bridge=bridge, router=router)
        self.navigator = navigator or AutonomousNavigator(
            config=config,
            bridge=bridge,
            router=router,
            task_engine=self.task_engine,
        )
        self.gate = IdleParkGate(idle_timeout_seconds=config.idle_park_seconds)

        self._client: genai.Client | None = None
        self._live_model: str = ""
        self._session: Any = None
        self._session_task: asyncio.Task[None] | None = None
        self._wake_lock = asyncio.Lock()
        self._outbound_audio_queue: asyncio.Queue[bytes] = asyncio.Queue(maxsize=250)
        self._outbound_text_queue: asyncio.Queue[str] = asyncio.Queue(maxsize=50)
        self._running = False
        self._transcript_accumulator: list[str] = []
        self._input_transcript_accumulator: list[str] = []
        self._pcm_play_buffer = bytearray()

    async def start(self) -> None:
        self._running = True
        has_key = bool(self.config.api_key)
        self._key_provider = detect_provider_from_api_key(self.config.api_key)
        if has_key and self._key_provider == "gemini":
            self._live_model = discover_best_live_model(self.config.api_key, self.config.live_model)
            # Gemini Live BidiGenerateContent WebSockets require `v1beta` in google-genai 3.x
            self._client = genai.Client(
                api_key=self.config.api_key,
                http_options={"api_version": "v1beta"},
            )
        else:
            self._live_model = ""

        caps = describe_capabilities_for_key(
            api_key=self.config.api_key,
            live_model=self._live_model,
            voice_name=self.config.voice_name,
        )

        self.bridge.on_event(self._on_bridge_event)
        status = await self.bridge.call("get_status")
        if isinstance(status, dict) and "confirm_before_send" in status:
            self.router.confirm_before_send = bool(status.get("confirm_before_send", True))

        obs_st = self.router.obsidian.vault_status()
        await self.bridge.call(
            "set_modes",
            {
                "feedback_mode": self.router.feedback_mode,
                "control_mode": self.router.control_mode,
                "brain_status": "parked",
                "key_provider": caps["provider"],
                "live_model": caps["live_model"],
                "navigator_model": caps["navigator_model"],
                "voice_display": caps["voice_display"],
                "api_key_configured": has_key,
                "obsidian_vault_name": obs_st.get("vault_name", ""),
                "obsidian_note_count": int(obs_st.get("note_count", 0)),
                "memory_fact_count": len(self.router.memory.all_memories()),
            },
        )
        await self.router.mcp_hub.sync_hud_badge()
        await self.bridge.call(
            "append_log",
            {
                "category": "SYS",
                "message": (
                    f"Orchestrator armed [{caps['provider']} // LIVE={caps['live_model']} • NAV={caps['navigator_model']}] "
                    "// Parked at 0 tokens/min until speech or command."
                ),
            },
        )

        while self._running:
            await asyncio.sleep(0.5)

    async def stop(self) -> None:
        self._running = False
        await self._park_session(reason="Shutting down Tandem Core.")

    async def _on_bridge_event(self, event_type: str, payload: dict[str, Any]) -> None:
        if event_type == "audio_chunk":
            b64 = payload.get("pcm_base64", "")
            if not b64:
                return
            pcm_bytes = base64.b64decode(b64)
            self.gate.touch()
            if not self.gate.is_hot:
                await self._wake_session(reason="M4 VAD detected speech (flushing 2s pre-speech buffer)")
            try:
                self._outbound_audio_queue.put_nowait(pcm_bytes)
            except asyncio.QueueFull:
                _ = self._outbound_audio_queue.get_nowait()
                self._outbound_audio_queue.put_nowait(pcm_bytes)

        elif event_type == "user_command":
            text = str(payload.get("text", "")).strip()
            if not text:
                return
            self.gate.touch()
            self.router.last_user_transcript = text
            await self.bridge.call("set_modes", {"last_heard": text[:88]})
            if getattr(self, "_key_provider", "gemini") not in ("gemini", "none") and self.config.api_key:
                asyncio.create_task(self._run_byok_non_gemini_command(text))
                return
            if not self.gate.is_hot:
                await self._wake_session(reason="Command Console instruction submitted")
            await self._outbound_text_queue.put(text)

        elif event_type == "mode_changed":
            fm = str(payload.get("feedback_mode", self.router.feedback_mode))
            cm = str(payload.get("control_mode", self.router.control_mode))
            new_voice = str(payload.get("voice_name", "")).strip()
            if "confirm_before_send" in payload:
                self.router.confirm_before_send = bool(payload.get("confirm_before_send", True))
            self.router.feedback_mode = fm
            self.router.control_mode = cm

            if new_voice and new_voice != self.config.voice_name:
                await self._apply_voice_switch(new_voice, announce=self.gate.is_hot)
                return

            if self.gate.is_hot and self._session is not None:
                directive = (
                    "[SYSTEM MODE: GHOST STEALTH — emit zero spoken chatter; only call tools silently]"
                    if fm == "ghost"
                    else f"[SYSTEM MODE: feedback={fm}, control={cm}]"
                )
                try:
                    await self._session.send_realtime_input(text=directive)
                except Exception:
                    pass

        elif event_type == "skyshot_captured":
            self.gate.touch()
            if not self.gate.is_hot:
                await self._wake_session(reason="Skyshot (⌘⇧S) deictic target locked")
            if self._session is not None:
                el = payload.get("element_under_mouse") or {}
                sel = str(payload.get("selected_text", "")).strip()
                note = (
                    f"[SKYSHOT CONTEXT LOCKED AT USER CURSOR ({payload.get('mouse_x')},{payload.get('mouse_y')}) "
                    f"in {payload.get('frontmost_app')} ('{payload.get('focused_window_title')}'): "
                    f"element={el.get('role')} '{el.get('title')}' val='{el.get('value')}'"
                    + (f", selected_text='{sel[:500]}'" if sel else "")
                    + "]"
                )
                try:
                    await self._session.send_realtime_input(text=note)
                except Exception:
                    pass

        elif event_type == "mouse_yield":
            cooldown = float(payload.get("cooldown_sec", 1.8))
            self.router.human_mouse_yield_until = time.monotonic() + cooldown

        elif event_type == "emergency_kill":
            self.router.aborted = True
            self.navigator.cancel()
            self.task_engine.cancel_all()
            await self.bridge.call(
                "set_modes",
                {"active_task_count": 0, "task_title": "", "task_detail": "", "task_step": 0, "task_total_steps": 0},
            )
            await self._park_session(reason="Human emergency override (Esc×2).")

    async def _run_byok_non_gemini_command(self, text: str) -> None:
        """Executes console/skill commands seamlessly when the user plugged in a non-Gemini BYOK key
        (OpenAI, Anthropic Claude, xAI Grok, OpenRouter, or Local M4 Ollama), speaking feedback via macOS TTS."""
        await self.bridge.call("set_modes", {"brain_status": "acting"})
        low = text.lower().strip()
        try:
            if low.startswith("run skill:"):
                sk_name = text.split(":", 1)[1].strip()
                res = await self.router.manage_custom_skill(operation="run", name=sk_name)
                reply = f"Executed saved workflow skill '{sk_name}'." if res.get("success") else str(res.get("error", "Skill failed"))
            else:
                nav_res = await self.navigator.execute_goal(goal=text, max_steps=8)
                reply = str(nav_res.get("summary") or nav_res.get("error") or "Completed command.")
            await self.bridge.call("append_log", {"category": "LIVE", "message": f"Tandem ({self._key_provider.upper()}): {reply}"})
            if self.router.feedback_mode != "ghost":
                await self.bridge.call("show_subtitle", {"speaker": "TANDEM", "text": reply[:260], "duration": 5.5})
            if self.router.feedback_mode == "copilot":
                proc = await asyncio.create_subprocess_exec("/usr/bin/say", reply[:240])
                await proc.communicate()
        finally:
            await self.bridge.call("set_modes", {"brain_status": "parked"})

    async def _wake_session(self, reason: str) -> None:
        async with self._wake_lock:
            if self.gate.is_hot:
                return
            if getattr(self, "_key_provider", "gemini") not in ("gemini", "none") and self.config.api_key:
                await self.bridge.call(
                    "show_subtitle",
                    {
                        "speaker": "HARNESS",
                        "text": f"{self._key_provider.upper()} key active — type commands in TANDEM> or ⌘⇧Space (full-duplex mic streaming uses a free Gemini key).",
                        "duration": 5.0,
                    },
                )
                return
            if not self._client or not self.config.api_key:
                await self.bridge.call(
                    "show_subtitle",
                    {
                        "speaker": "SYS",
                        "text": "Paste your Google AI Studio GEMINI_API_KEY in Tandem Control Deck to go live!",
                        "duration": 5.0,
                    },
                )
                await self.bridge.call(
                    "append_log",
                    {"category": "SHLD", "message": "Wake requested, but GEMINI_API_KEY is not configured yet."},
                )
                return

            self.gate.is_hot = True
            self.gate.touch()
            await self.bridge.call("set_modes", {"brain_status": "listening"})
            await self.bridge.call("append_log", {"category": "LIVE", "message": f"Waking Gemini Live session: {reason}"})
            self._session_task = asyncio.create_task(self._run_live_session_lifecycle())

    async def _park_session(self, reason: str) -> None:
        self.gate.is_hot = False
        if self._session_task and not self._session_task.done():
            self._session_task.cancel()
            try:
                await self._session_task
            except (asyncio.CancelledError, Exception):
                pass
        self._session = None
        self._session_task = None
        await self.bridge.call("set_modes", {"brain_status": "parked"})
        await self.bridge.call("append_log", {"category": "SYS", "message": f"Parked -> 0 tokens/min ({reason})"})

    async def _apply_voice_switch(self, voice_name: str, announce: bool = True) -> None:
        """Persists the new Gemini Live HD voice to `~/.tandem/.env` and hot-reconnects if currently live."""
        from .config import USER_TANDEM_DIR
        import os

        self.config.voice_name = voice_name
        USER_TANDEM_DIR.mkdir(parents=True, exist_ok=True)
        env_file = USER_TANDEM_DIR / ".env"
        lines: list[str] = []
        if env_file.exists():
            lines = [
                ln for ln in env_file.read_text(encoding="utf-8").splitlines()
                if ln.strip() and not ln.startswith("TANDEM_VOICE_NAME=")
            ]
        lines.append(f"TANDEM_VOICE_NAME={voice_name}")
        env_file.write_text("\n".join(lines) + "\n", encoding="utf-8")
        os.chmod(env_file, 0o600)

        await self.bridge.call("set_modes", {"voice_name": voice_name})
        await self.bridge.call("append_log", {"category": "LIVE", "message": f"Active AI Voice -> {voice_name}"})

        if self.gate.is_hot:
            await self._park_session(reason=f"Hot-swapping voice to {voice_name}")
            if announce:
                await self._wake_session(reason=f"Voice switched to {voice_name}")
                await self._outbound_text_queue.put(f"Say in 4 words that your voice is now {voice_name}.")

    async def _run_live_session_lifecycle(self) -> None:
        assert self._client is not None
        reconnect_attempts = 0

        while self.gate.is_hot and self._running:
            mode_note = (
                "\nACTIVE MODE: GHOST STEALTH (do not speak aloud; execute tool calls immediately)."
                if self.router.feedback_mode == "ghost"
                else f"\nACTIVE MODE: feedback={self.router.feedback_mode}, control={self.router.control_mode}."
            )
            mem_block = "\n\n" + self.router.memory.format_for_prompt() + "\n" + self.router.workspace.format_for_prompt()
            obs_txt = self.router.obsidian.compact_prompt_summary()
            if obs_txt:
                mem_block += "\n\n" + obs_txt
            skills_txt = self.router.skills.format_for_prompt()
            if skills_txt:
                mem_block += "\n\n" + skills_txt

            # Inject live ground-truth 5-state window snapshot on wake so Tandem immediately knows which apps
            # are VISIBLE, MINIMIZED_IN_DOCK, HIDDEN_CMD_H, or RUNNING_NO_WINDOWS (open with 0 windows!)
            win_block = ""
            if type(self.bridge).__name__ == "BridgeClient":
                try:
                    w_res = await self.bridge.call("list_windows", {})
                    w_lines = [
                        f"- {a.get('app_name')}: {a.get('state')} (visible={a.get('visible_window_count')}, minimized={a.get('minimized_window_count')})"
                        + (" [FRONTMOST]" if a.get("is_frontmost") else "")
                        for a in (w_res.get("apps") or [])[:14]
                    ]
                    if w_lines:
                        win_block = "\n\nLIVE DESKTOP APP & WINDOW STATES AT SESSION WAKE:\n" + "\n".join(w_lines)
                except Exception:
                    pass

            live_cfg = types.LiveConnectConfig(
                http_options=types.HttpOptions(api_version="v1beta"),
                response_modalities=[types.Modality.AUDIO],
                system_instruction=TANDEM_SYSTEM_INSTRUCTION + mem_block + win_block + mode_note,
                tools=build_live_tool_declarations(),
                input_audio_transcription=types.AudioTranscriptionConfig(),
                output_audio_transcription=types.AudioTranscriptionConfig(),
                speech_config=types.SpeechConfig(
                    voice_config=types.VoiceConfig(
                        prebuilt_voice_config=types.PrebuiltVoiceConfig(voice_name=self.config.voice_name)
                    )
                ),
            )

            try:
                async with self._client.aio.live.connect(model=self._live_model, config=live_cfg) as session:
                    self._session = session
                    reconnect_attempts = 0
                    await self.bridge.call("append_log", {"category": "LIVE", "message": f"Connected to {self._live_model} full-duplex stream (voice={self.config.voice_name})."})

                    await self._capture_and_push_frame(session, force=True)

                    tasks = [
                        asyncio.create_task(self._audio_uplink_loop(session)),
                        asyncio.create_task(self._text_uplink_loop(session)),
                        asyncio.create_task(self._screen_stream_loop(session)),
                        asyncio.create_task(self._downlink_receive_loop(session)),
                        asyncio.create_task(self._idle_watchdog_loop()),
                    ]
                    done, pending = await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
                    for p in pending:
                        p.cancel()
                    if pending:
                        await asyncio.gather(*pending, return_exceptions=True)
                    for d in done:
                        if not d.cancelled():
                            if exc := d.exception():
                                if not isinstance(exc, asyncio.CancelledError):
                                    raise exc

                    # If idle watchdog set `self.gate.is_hot = False`, exit cleanly without reconnecting
                    if not self.gate.is_hot:
                        break
            except asyncio.CancelledError:
                raise
            except Exception as exc:
                reconnect_attempts += 1
                await self.bridge.call("append_log", {"category": "SHLD", "message": f"Live WebSocket interruption ({exc})"})
                if not self.gate.is_hot or reconnect_attempts > 2:
                    break
                await asyncio.sleep(0.8 * reconnect_attempts)
                await self.bridge.call("append_log", {"category": "LIVE", "message": f"Auto-recovering Gemini Live stream (attempt {reconnect_attempts}/2)..."})
            finally:
                self._session = None

        if self.gate.is_hot:
            self.gate.is_hot = False
            await self.bridge.call("set_modes", {"brain_status": "parked"})

    async def _audio_uplink_loop(self, session: Any) -> None:
        # Stream live mic PCM immediately; when local M4 VAD stops sending packets,
        # feed a smooth 1.4s 16kHz comfort-silence tail so Gemini 4 Live's semantic
        # turn-detector triggers fast on complete commands WITHOUT cutting off mid-sentence pauses!
        silence_100ms = b"\x00\x00" * 1600  # 100ms at 16kHz mono Int16
        silence_ticks_remaining = 0
        need_stream_end = False

        while self.gate.is_hot:
            try:
                pcm = await asyncio.wait_for(self._outbound_audio_queue.get(), timeout=0.10)
                silence_ticks_remaining = 18  # 1.8s semantic silence cushion (prevents mid-dictation pause cutoff!)
                need_stream_end = True
                self.gate.touch()
                await session.send_realtime_input(
                    audio=types.Blob(data=pcm, mime_type="audio/pcm;rate=16000")
                )
            except asyncio.TimeoutError:
                if silence_ticks_remaining > 0:
                    silence_ticks_remaining -= 1
                    await session.send_realtime_input(
                        audio=types.Blob(data=silence_100ms, mime_type="audio/pcm;rate=16000")
                    )
                elif need_stream_end:
                    need_stream_end = False
                    await session.send_realtime_input(audio_stream_end=True)

    async def _text_uplink_loop(self, session: Any) -> None:
        while self.gate.is_hot:
            text = await self._outbound_text_queue.get()
            self.gate.touch()
            await self._capture_and_push_frame(session, force=True)
            await session.send_client_content(
                turns=types.Content(role="user", parts=[types.Part(text=text)]),
                turn_complete=True,
            )

    async def _screen_stream_loop(self, session: Any) -> None:
        interval = 1.0 / max(0.2, self.config.screen_fps)
        while self.gate.is_hot:
            await asyncio.sleep(interval)
            await self._capture_and_push_frame(session, force=False)

    async def _capture_and_push_frame(self, session: Any, force: bool = False) -> None:
        frame = await self.bridge.call(
            "capture_frame",
            {
                "max_dimension": 1344,
                "jpeg_quality": 0.78,
                "diff_threshold": self.config.diff_threshold_percent,
                "force": force,
            },
        )
        if frame.get("skipped") or not frame.get("jpeg_base64"):
            return
        jpeg_bytes = base64.b64decode(frame["jpeg_base64"])
        await session.send_realtime_input(
            video=types.Blob(data=jpeg_bytes, mime_type="image/jpeg")
        )

    async def _idle_watchdog_loop(self) -> None:
        while self.gate.is_hot:
            await asyncio.sleep(2.0)
            if self.gate.should_park():
                await self.bridge.call(
                    "append_log",
                    {"category": "SYS", "message": f"Idle for {int(self.config.idle_park_seconds)}s -> Auto-parking stream to 0 tokens/min."},
                )
                self.gate.is_hot = False
                return

    async def _downlink_receive_loop(self, session: Any) -> None:
        # In google-genai, `session.receive()` yields one complete model turn and returns.
        # Loop continuously across turns while `self.gate.is_hot` remains True!
        while self.gate.is_hot:
            got_any_message = False
            async for message in session.receive():
                got_any_message = True
                self.gate.touch()

                server_content = getattr(message, "server_content", None)
                if server_content is not None:
                    if getattr(server_content, "interrupted", False):
                        self._transcript_accumulator.clear()
                        self._pcm_play_buffer.clear()
                        await self.bridge.call("flush_audio")
                        await self.bridge.call("append_log", {"category": "LIVE", "message": "User barge-in — flushed audio buffer (<5ms)."})

                    input_tx = getattr(server_content, "input_transcription", None)
                    if input_tx and getattr(input_tx, "text", None):
                        self._input_transcript_accumulator.append(input_tx.text)

                    output_tx = getattr(server_content, "output_transcription", None)
                    if output_tx and getattr(output_tx, "text", None):
                        if self._input_transcript_accumulator:
                            full_heard = "".join(self._input_transcript_accumulator).strip()
                            self._input_transcript_accumulator.clear()
                            if full_heard:
                                self.router.last_user_transcript = full_heard
                                await self.bridge.call("set_modes", {"last_heard": full_heard[:88]})
                                await self.bridge.call("append_log", {"category": "LIVE", "message": f"You: {full_heard}"})
                        chunk_txt = output_tx.text
                        self._transcript_accumulator.append(chunk_txt)
                        joined = "".join(self._transcript_accumulator).strip()
                        if joined and self.router.feedback_mode != "ghost":
                            await self.bridge.call(
                                "show_subtitle",
                                {"speaker": "TANDEM", "text": joined[-320:], "duration": 5.0},
                            )

                    model_turn = getattr(server_content, "model_turn", None)
                    if model_turn and getattr(model_turn, "parts", None):
                        for part in model_turn.parts:
                            inline = getattr(part, "inline_data", None)
                            if inline and getattr(inline, "data", None):
                                if self.router.feedback_mode == "copilot":
                                    self._pcm_play_buffer.extend(inline.data)
                                    if len(self._pcm_play_buffer) >= 4800:
                                        pcm_b64 = base64.b64encode(bytes(self._pcm_play_buffer)).decode("ascii")
                                        self._pcm_play_buffer.clear()
                                        await self.bridge.call("play_audio", {"pcm_base64": pcm_b64})
                            elif getattr(part, "text", None) and self.router.feedback_mode != "ghost":
                                txt = part.text.strip()
                                if txt:
                                    await self.bridge.call("show_subtitle", {"speaker": "TANDEM", "text": txt[:320], "duration": 5.0})

                    if getattr(server_content, "turn_complete", False):
                        if self._pcm_play_buffer and self.router.feedback_mode == "copilot":
                            if len(self._pcm_play_buffer) >= 480:
                                pcm_b64 = base64.b64encode(bytes(self._pcm_play_buffer)).decode("ascii")
                                await self.bridge.call("play_audio", {"pcm_base64": pcm_b64})
                            self._pcm_play_buffer.clear()
                        if self._transcript_accumulator:
                            final_msg = "".join(self._transcript_accumulator).strip()
                            self._transcript_accumulator.clear()
                            if final_msg:
                                await self.bridge.call("append_log", {"category": "LIVE", "message": f"Tandem: {final_msg}"})
                        if self.gate.active_background_jobs == 0:
                            await self.bridge.call("set_modes", {"brain_status": "listening"})

                tool_call = getattr(message, "tool_call", None)
                if tool_call and getattr(tool_call, "function_calls", None):
                    if self._input_transcript_accumulator:
                        full_heard = "".join(self._input_transcript_accumulator).strip()
                        self._input_transcript_accumulator.clear()
                        if full_heard:
                            self.router.last_user_transcript = full_heard
                            await self.bridge.call("set_modes", {"last_heard": full_heard[:88]})
                            await self.bridge.call("append_log", {"category": "LIVE", "message": f"You: {full_heard}"})
                    for fc in tool_call.function_calls:
                        fc_norm = fc.name.strip().lower().replace("-", "_").replace(" ", "_")
                        if fc_norm == "delegate_to_antigravity_builder":
                            asyncio.create_task(self._handle_async_builder_call(session, fc))
                        elif fc_norm == "execute_complex_goal":
                            asyncio.create_task(self._handle_async_navigator_call(session, fc))
                        elif fc_norm == "install_or_manage_app":
                            asyncio.create_task(self._handle_async_installer_call(session, fc))
                        elif fc_norm == "connect_or_build_app_mcp":
                            asyncio.create_task(self._handle_async_mcp_connect_call(session, fc))
                        elif fc_norm == "scan_and_curate_content":
                            asyncio.create_task(self._handle_async_scan_call(session, fc))
                        elif fc_norm == "run_task_queue":
                            asyncio.create_task(self._handle_async_queue_call(session, fc))
                        else:
                            await self._handle_fast_reflex_call(session, fc)

            if not got_any_message:
                # Underlying WebSocket reached EOF
                break

    async def _handle_fast_reflex_call(self, session: Any, fc: Any) -> None:
        raw_name = fc.name
        norm_name = raw_name.strip().lower().replace("-", "_").replace(" ", "_")
        args = dict(fc.args or {})

        # Turn-level physical mouse-grab cancel latch: if the user grabbed the mouse, immediately skip queued cursor/scroll calls!
        if norm_name in ("scroll_screen", "click_screen_point", "drag_mouse_on_screen", "hover_mouse_on_screen") and (
            time.monotonic() < self.router.human_mouse_yield_until
        ):
            result: dict[str, Any] = {
                "success": False,
                "halted_by_user_mouse": True,
                "CRITICAL_GROUND_TRUTH": "Halted remaining queued cursor/scroll calls because the user took control of the physical mouse.",
            }
            fn_resp = types.FunctionResponse(id=fc.id, name=raw_name, response={"result": result})
            await session.send_tool_response(function_responses=[fn_resp])
            return

        await self.bridge.call("set_modes", {"brain_status": "acting"})
        await self.bridge.call("append_log", {"category": "RFLX", "message": f"{norm_name}({args})"})

        try:
            result = await self._dispatch_tool(norm_name, args, session)
        except Exception as exc:
            result = {"success": False, "error": str(exc)}

        if result.get("success") is False and "CRITICAL_GROUND_TRUTH" not in result:
            result = {
                **result,
                "CRITICAL_GROUND_TRUTH": "THIS ACTION FAILED — DO NOT CLAIM IT SUCCEEDED! Tell the user honestly what failed or try an alternative tool.",
            }

        if not result.get("success", True) or (
            isinstance(result.get("applescript"), dict) and not result["applescript"].get("success", True)
        ):
            err_detail = result.get("error") or result.get("output") or result.get("applescript", {}).get("output", "")
            if err_detail:
                await self.bridge.call("append_log", {"category": "SHLD", "message": f"{norm_name} detail: {str(err_detail)[:180]}"})

        # Push an immediate fresh desktop vision frame after any UI/window-changing tool call
        # so Gemini sees the newly opened app/folder immediately on its very next step!
        if norm_name in (
            "open_or_focus_app",
            "manage_app_window",
            "snap_or_tile_windows",
            "find_and_open_on_mac",
            "lookup_youtube_or_web",
            "click_ui_element",
            "click_element_by_text",
            "browser_mcp_action",
            "call_connected_mcp_tool",
            "handoff_to_app_or_agent",
            "handoff_to_antigravity_app",
            "open_last_scanned_item",
            "click_screen_point",
            "drag_mouse_on_screen",
            "trigger_app_menu",
            "draft_or_edit_text_in_field",
            "confirm_and_send_draft",
            "type_or_hotkey",
            "execute_action_chain",
            "run_macos_automation",
        ):
            await asyncio.sleep(0.18)
            await self._capture_and_push_frame(session, force=True)

        scheduling = (
            types.FunctionResponseScheduling.SILENT
            if self.router.feedback_mode == "ghost"
            else None
        )
        fn_resp = types.FunctionResponse(
            id=fc.id,
            name=raw_name,
            response={"result": result},
            scheduling=scheduling,
        )
        await session.send_tool_response(function_responses=[fn_resp])
        if self.gate.active_background_jobs == 0:
            await self.bridge.call("set_modes", {"brain_status": "listening"})

    async def _handle_async_builder_call(self, session: Any, fc: Any) -> None:
        args = dict(fc.args or {})
        task_prompt = str(args.get("task_prompt", ""))
        workspace_dir = str(args.get("workspace_dir", "") or self.config.default_workspace)

        self.gate.active_background_jobs += 1
        await self.bridge.call(
            "set_modes",
            {"brain_status": "building", "builder_task": task_prompt[:80]},
        )
        await self.bridge.call(
            "append_log",
            {"category": "AGY", "message": f"Spawned NON_BLOCKING Antigravity SDK Builder -> {task_prompt[:120]}"},
        )

        try:
            if self.builder_delegate is not None:
                res = await self.builder_delegate(task_prompt, workspace_dir)
            else:
                res = {"success": False, "error": "Antigravity SDK builder delegate not wired."}
        except Exception as exc:
            res = {"success": False, "error": str(exc)}
        finally:
            self.gate.active_background_jobs = max(0, self.gate.active_background_jobs - 1)
            self.gate.touch()
            await self.bridge.call(
                "set_modes",
                {
                    "brain_status": "listening" if self.gate.is_hot else "parked",
                    "builder_task": "",
                },
            )

        if self._session is session and self.gate.is_hot:
            sched = (
                types.FunctionResponseScheduling.SILENT
                if self.router.feedback_mode == "ghost"
                else types.FunctionResponseScheduling.WHEN_IDLE
            )
            try:
                await session.send_tool_response(
                    function_responses=[
                        types.FunctionResponse(
                            id=fc.id,
                            name=fc.name,
                            response={"result": res},
                            scheduling=sched,
                        )
                    ]
                )
            except Exception:
                pass

    async def _handle_async_scan_call(self, session: Any, fc: Any) -> None:
        args = dict(fc.args or {})
        goal = str(args.get("goal", "Scan content"))
        app_name = str(args.get("app_name", ""))
        max_scrolls = int(args.get("max_scrolls", 5))
        raw_click_best = args.get("click_best_match")
        click_best = None if raw_click_best is None else bool(raw_click_best)

        self.gate.active_background_jobs += 1
        await self.bridge.call("append_log", {"category": "AGY", "message": f"scan_and_curate_content({args})"})
        try:
            res = await self.task_engine.scan_and_curate_content(
                goal=goal,
                app_name=app_name,
                max_scrolls=max_scrolls,
                click_best_match=click_best,
            )
            await self._capture_and_push_frame(session, force=True)
        except Exception as exc:
            res = {"success": False, "error": str(exc)}
        finally:
            self.gate.active_background_jobs = max(0, self.gate.active_background_jobs - 1)
            self.gate.touch()

        if self._session is session and self.gate.is_hot:
            sched = (
                types.FunctionResponseScheduling.SILENT
                if self.router.feedback_mode == "ghost"
                else types.FunctionResponseScheduling.WHEN_IDLE
            )
            try:
                await session.send_tool_response(
                    function_responses=[
                        types.FunctionResponse(id=fc.id, name=fc.name, response={"result": res}, scheduling=sched)
                    ]
                )
            except Exception:
                pass

    async def _handle_async_queue_call(self, session: Any, fc: Any) -> None:
        args = dict(fc.args or {})
        title = str(args.get("title", "Multi-Step Queue"))
        steps_json = str(args.get("steps_json", "[]"))

        self.gate.active_background_jobs += 1
        await self.bridge.call("append_log", {"category": "AGY", "message": f"run_task_queue('{title}')"})
        try:
            res = await self.task_engine.run_task_queue(title=title, steps_json=steps_json)
            await self._capture_and_push_frame(session, force=True)
        except Exception as exc:
            res = {"success": False, "error": str(exc)}
        finally:
            self.gate.active_background_jobs = max(0, self.gate.active_background_jobs - 1)
            self.gate.touch()

        if self._session is session and self.gate.is_hot:
            sched = (
                types.FunctionResponseScheduling.SILENT
                if self.router.feedback_mode == "ghost"
                else types.FunctionResponseScheduling.WHEN_IDLE
            )
            try:
                await session.send_tool_response(
                    function_responses=[
                        types.FunctionResponse(id=fc.id, name=fc.name, response={"result": res}, scheduling=sched)
                    ]
                )
            except Exception:
                pass

    async def _handle_async_mcp_connect_call(self, session: Any, fc: Any) -> None:
        args = dict(fc.args or {})
        target_app = str(args.get("target_app", ""))
        custom_cmd = str(args.get("custom_command", ""))
        custom_args = str(args.get("custom_args_json", "[]"))

        self.gate.active_background_jobs += 1
        await self.bridge.call(
            "set_modes",
            {"brain_status": "building", "builder_task": f"MCP // {target_app[:48]}"},
        )
        await self.bridge.call("append_log", {"category": "AGY", "message": f"Building/Connecting MCP Bridge -> {target_app}"})
        try:
            res = await self.router.mcp_hub.connect_or_build_app_mcp(
                target_app=target_app,
                custom_command=custom_cmd,
                custom_args_json=custom_args,
            )
            msg = res.get("message") or res.get("error") or f"MCP status for {target_app}"
            await self.bridge.call("append_log", {"category": "AGY", "message": str(msg)[:200]})
            await self.bridge.call("show_subtitle", {"speaker": "MCP HUB", "text": str(msg)[:200], "duration": 4.5})
        except Exception as exc:
            res = {"success": False, "error": str(exc)}
        finally:
            self.gate.active_background_jobs = max(0, self.gate.active_background_jobs - 1)
            self.gate.touch()
            await self.bridge.call(
                "set_modes",
                {
                    "brain_status": "listening" if self.gate.is_hot else "parked",
                    "builder_task": "",
                },
            )

        if self._session is session and self.gate.is_hot:
            sched = (
                types.FunctionResponseScheduling.SILENT
                if self.router.feedback_mode == "ghost"
                else types.FunctionResponseScheduling.WHEN_IDLE
            )
            try:
                await session.send_tool_response(
                    function_responses=[
                        types.FunctionResponse(
                            id=fc.id,
                            name=fc.name,
                            response={"result": res},
                            scheduling=sched,
                        )
                    ]
                )
            except Exception:
                pass

    async def _handle_async_installer_call(self, session: Any, fc: Any) -> None:
        args = dict(fc.args or {})
        action = str(args.get("action", "install"))
        pkg = str(args.get("app_or_package", ""))
        dl_url = str(args.get("download_url", ""))
        launch_after = bool(args.get("launch_after_install", True))

        self.gate.active_background_jobs += 1
        await self.bridge.call(
            "set_modes",
            {"brain_status": "building", "builder_task": f"INSTALL // {pkg[:48]}"},
        )
        await self.bridge.call("append_log", {"category": "RFLX", "message": f"install_or_manage_app({args})"})

        try:
            res = await self.router.install_or_manage_app(
                action=action,
                app_or_package=pkg,
                download_url=dl_url,
                launch_after_install=launch_after,
            )
            await asyncio.sleep(0.4)
            await self._capture_and_push_frame(session, force=True)
        except Exception as exc:
            res = {"success": False, "error": str(exc)}
        finally:
            self.gate.active_background_jobs = max(0, self.gate.active_background_jobs - 1)
            self.gate.touch()
            await self.bridge.call(
                "set_modes",
                {
                    "brain_status": "listening" if self.gate.is_hot else "parked",
                    "builder_task": "",
                },
            )

        if self._session is session and self.gate.is_hot:
            sched = (
                types.FunctionResponseScheduling.SILENT
                if self.router.feedback_mode == "ghost"
                else types.FunctionResponseScheduling.WHEN_IDLE
            )
            try:
                await session.send_tool_response(
                    function_responses=[
                        types.FunctionResponse(
                            id=fc.id,
                            name=fc.name,
                            response={"result": res},
                            scheduling=sched,
                        )
                    ]
                )
            except Exception:
                pass

    async def _handle_async_navigator_call(self, session: Any, fc: Any) -> None:
        args = dict(fc.args or {})
        goal = str(args.get("goal", ""))
        max_steps = min(15, max(3, int(args.get("max_steps", 10))))

        self.gate.active_background_jobs += 1
        try:
            res = await self.navigator.execute_goal(goal=goal, max_steps=max_steps)
            await self._capture_and_push_frame(session, force=True)
        except Exception as exc:
            res = {"success": False, "error": str(exc)}
        finally:
            self.gate.active_background_jobs = max(0, self.gate.active_background_jobs - 1)
            self.gate.touch()
            await self.bridge.call(
                "set_modes",
                {
                    "brain_status": "listening" if self.gate.is_hot else "parked",
                    "builder_task": "",
                },
            )

        if self._session is session and self.gate.is_hot:
            sched = (
                types.FunctionResponseScheduling.SILENT
                if self.router.feedback_mode == "ghost"
                else types.FunctionResponseScheduling.WHEN_IDLE
            )
            try:
                await session.send_tool_response(
                    function_responses=[
                        types.FunctionResponse(
                            id=fc.id,
                            name=fc.name,
                            response={"result": res},
                            scheduling=sched,
                        )
                    ]
                )
            except Exception:
                pass

    async def _dispatch_tool(self, name: str, args: dict[str, Any], session: Any) -> dict[str, Any]:
        name = name.strip().lower().replace("-", "_").replace(" ", "_")
        if name == "inspect_desktop":
            return await self.router.inspect_desktop(app_name=str(args.get("app_name", "")))
        if name == "click_ui_element":
            return await self.router.click_ui_element(
                element_id=str(args.get("element_id", "")),
                action=str(args.get("action", "press")),
                value=str(args.get("value", "")),
                element_label_hint=str(args.get("element_label_hint", "")),
            )
        if name == "switch_working_app":
            return await self.router.switch_working_app(app_name=str(args.get("app_name", "")))
        if name == "smart_search_in_app":
            return await self.task_engine.smart_search_in_app(
                query=str(args.get("query", "")),
                app_name=str(args.get("app_name", "")),
                field_hint=str(args.get("field_hint", "Search")),
                open_top_result=bool(args.get("open_top_result", True)),
            )
        if name == "scan_and_curate_content":
            raw_cb = args.get("click_best_match")
            return await self.task_engine.scan_and_curate_content(
                goal=str(args.get("goal", "")),
                app_name=str(args.get("app_name", "")),
                max_scrolls=int(args.get("max_scrolls", 5)),
                click_best_match=None if raw_cb is None else bool(raw_cb),
            )
        if name == "open_last_scanned_item":
            return await self.task_engine.open_last_curated_match()
        if name == "run_task_queue":
            return await self.task_engine.run_task_queue(
                title=str(args.get("title", "Multi-Step Task")),
                steps_json=str(args.get("steps_json", "[]")),
            )
        if name == "check_active_tasks":
            return self.task_engine.ground_truth_status()
        if name == "authorize_safety_shield":
            return await self.router.authorize_safety_shield(approved=bool(args.get("approved", True)))
        if name == "click_element_by_text":
            return await self.router.click_element_by_text(
                target_text=str(args.get("target_text", "")),
                near_text=str(args.get("near_text", "")),
                app_name=str(args.get("app_name", "")),
                role_filter=str(args.get("role_filter", "")),
            )
        if name == "browser_mcp_action":
            return await self.router.browser_mcp_action(
                action=str(args.get("action", "get_state")),
                target_or_url=str(args.get("target_or_url", "")),
                near_or_value=str(args.get("near_or_value", "")),
                browser=str(args.get("browser", "")),
                submit=bool(args.get("submit", False)),
            )
        if name == "connect_or_build_app_mcp":
            return await self.router.mcp_hub.connect_or_build_app_mcp(
                target_app=str(args.get("target_app", "")),
                custom_command=str(args.get("custom_command", "")),
                custom_args_json=str(args.get("custom_args_json", "[]")),
            )
        if name == "call_connected_mcp_tool":
            return await self.router.mcp_hub.call_tool(
                server_name=str(args.get("server_name", "")),
                tool_name=str(args.get("tool_name", "")),
                arguments_json=str(args.get("arguments_json", "{}")),
            )
        if name == "list_connected_mcps":
            return await self.router.mcp_hub.list_servers_and_tools()
        if name == "handoff_to_app_or_agent":
            return await self.router.handoff_to_app_or_agent(
                app_name=str(args.get("app_name", "Antigravity")),
                message=str(args.get("message", "")),
                target_chat_or_agent=str(args.get("target_chat_or_agent", "")),
                auto_submit=bool(args.get("auto_submit", True)),
                force_send_now=bool(args.get("force_send_now", False)),
            )
        if name == "handoff_to_antigravity_app":
            return await self.router.handoff_to_antigravity_app(
                prompt=str(args.get("prompt", "")),
                target_chat=str(args.get("target_chat", "")),
                auto_submit=bool(args.get("auto_submit", True)),
            )
        if name == "click_screen_point":
            mods = args.get("modifiers") if isinstance(args.get("modifiers"), list) else None
            return await self.router.click_screen_point(
                x=float(args.get("x", 500)),
                y=float(args.get("y", 500)),
                button=str(args.get("button", "left")),
                clicks=int(args.get("clicks", 1)),
                modifiers=mods,
                label=str(args.get("label", "")),
            )
        if name == "drag_mouse_on_screen":
            mods = args.get("modifiers") if isinstance(args.get("modifiers"), list) else None
            return await self.router.drag_mouse_on_screen(
                from_x=float(args.get("from_x", 400)),
                from_y=float(args.get("from_y", 400)),
                to_x=float(args.get("to_x", 600)),
                to_y=float(args.get("to_y", 400)),
                button=str(args.get("button", "left")),
                modifiers=mods,
                label=str(args.get("label", "")),
            )
        if name == "hover_mouse_on_screen":
            return await self.router.hover_mouse_on_screen(
                x=float(args.get("x", 500)),
                y=float(args.get("y", 500)),
                label=str(args.get("label", "")),
            )
        if name == "list_open_apps_and_windows":
            return await self.router.list_open_apps_and_windows(app_name=str(args.get("app_name", "")))
        if name == "inspect_app_menus":
            return await self.router.inspect_app_menus(app_name=str(args.get("app_name", "")))
        if name == "trigger_app_menu":
            return await self.router.trigger_app_menu(
                menu_path=str(args.get("menu_path", "")),
                app_name=str(args.get("app_name", "")),
            )
        if name == "capture_skyshot_context":
            return await self.router.capture_skyshot_context()
        if name == "guide_user_on_screen":
            return await self.router.guide_user_on_screen(
                steps_json=str(args.get("steps_json", "[]")),
                caption=str(args.get("caption", "")),
                ttl=float(args.get("ttl", 9.0)),
            )
        if name == "install_or_manage_app":
            return await self.router.install_or_manage_app(
                action=str(args.get("action", "install")),
                app_or_package=str(args.get("app_or_package", "")),
                download_url=str(args.get("download_url", "")),
                launch_after_install=bool(args.get("launch_after_install", True)),
            )
        if name == "filesystem_action":
            return await self.router.filesystem_action(
                operation=str(args.get("operation", "list_dir")),
                path=str(args.get("path", "~")),
                content=str(args.get("content", "")),
                destination=str(args.get("destination", "")),
            )
        if name == "obsidian_vault_action":
            return await self.router.obsidian_vault_action(
                operation=str(args.get("operation", "status")),
                query_or_title=str(args.get("query_or_title", "")),
                content=str(args.get("content", "")),
                folder=str(args.get("folder", "00 Inbox")),
                open_in_obsidian=bool(args.get("open_in_obsidian", False)),
            )
        if name == "creative_studio_director":
            return await self.router.creative_studio_director(
                topic_or_block=str(args.get("topic_or_block", "")),
                format_style=str(args.get("format_style", "5-minute animated comedy episode")),
                save_to_obsidian=bool(args.get("save_to_obsidian", False)),
            )
        if name == "apple_ecosystem_action":
            return await self.router.apple_ecosystem_action(
                operation=str(args.get("operation", "list_shortcuts")),
                title=str(args.get("title", "")),
                body=str(args.get("body", "")),
            )
        if name == "manage_custom_skill":
            return await self.router.manage_custom_skill(
                operation=str(args.get("operation", "list")),
                name=str(args.get("name", "")),
                description=str(args.get("description", "")),
                steps_json=str(args.get("steps_json", "[]")),
                shell_command=str(args.get("shell_command", "")),
                shortcut_name=str(args.get("shortcut_name", "")),
            )
        if name == "draft_or_edit_text_in_field":
            return await self.router.draft_or_edit_text_in_field(
                operation=str(args.get("operation", "set")),
                text=str(args.get("text", "")),
                find_text=str(args.get("find_text", "")),
                replace_with=str(args.get("replace_with", "")),
                field_hint=str(args.get("field_hint", "")),
                app_name=str(args.get("app_name", "")),
                submit=bool(args.get("submit", False)),
                force_send_now=bool(args.get("force_send_now", False)),
            )
        if name == "confirm_and_send_draft":
            return await self.router.confirm_and_send_draft(
                app_name=str(args.get("app_name", "")),
                submit_button_label=str(args.get("submit_button_label", "")),
            )
        if name == "type_or_hotkey":
            return await self.router.type_or_hotkey(
                text=str(args.get("text", "")),
                hotkey=str(args.get("hotkey", "")),
                app_name=str(args.get("app_name", "")),
            )
        if name == "scroll_screen":
            return await self.router.scroll_screen(
                direction=str(args.get("direction", "down")),
                amount=int(args.get("amount", 320)),
                x=float(args.get("x", 500)),
                y=float(args.get("y", 500)),
            )
        if name == "open_or_focus_app":
            return await self.router.open_or_focus_app(
                app_name=str(args.get("app_name", "Finder")),
                force_foreground=bool(args.get("force_foreground", True)),
                window_title=str(args.get("window_title", "")),
            )
        if name == "find_and_open_on_mac":
            return await self.router.find_and_open_on_mac(
                query=str(args.get("query", "")),
                action=str(args.get("action", "open")),
                search_dir=str(args.get("search_dir", "")),
                within_folder=str(args.get("within_folder", "")),
                file_type=str(args.get("file_type", "any")),
            )
        if name == "draw_hud_sketch":
            return await self.router.draw_hud_sketch(
                shapes_json=str(args.get("shapes_json", "[]")),
                ttl=float(args.get("ttl", 8.0)),
            )
        if name == "manage_app_window":
            return await self.router.manage_app_window(
                app_name=str(args.get("app_name", "Finder")),
                action=str(args.get("action", "minimize")),
                window_title=str(args.get("window_title", "")),
            )
        if name == "execute_action_chain":
            return await self.router.execute_action_chain(str(args.get("steps_json", "[]")))
        if name == "draw_tactical_hud":
            return await self.router.draw_tactical_hud(
                kind=str(args.get("kind", "box")),
                x=float(args.get("x", 400)),
                y=float(args.get("y", 300)),
                width=float(args.get("width", 180)),
                height=float(args.get("height", 80)),
                to_x=args.get("to_x"),
                to_y=args.get("to_y"),
                label=str(args.get("label", "")),
                color=str(args.get("color", "emerald")),
                ttl=float(args.get("ttl", 4.5)),
            )
        if name == "capture_foveated_crop":
            crop = await self.router.capture_foveated_crop(
                x=float(args.get("x", 400)),
                y=float(args.get("y", 300)),
                width=float(args.get("width", 260)),
                height=float(args.get("height", 200)),
            )
            if crop.get("jpeg_base64"):
                await session.send_realtime_input(
                    video=types.Blob(data=base64.b64decode(crop["jpeg_base64"]), mime_type="image/jpeg")
                )
            return {
                "success": not crop.get("skipped", True),
                "width": crop.get("width", 0),
                "height": crop.get("height", 0),
                "injected_into_vision_stream": bool(crop.get("jpeg_base64")),
            }
        if name == "run_macos_automation":
            return await self.router.run_macos_automation(
                applescript=str(args.get("applescript", "")),
                shell_command=str(args.get("shell_command", "")),
            )
        if name == "set_tandem_mode":
            raw_cbs = args.get("confirm_before_send")
            res = await self.router.set_tandem_mode(
                feedback_mode=str(args.get("feedback_mode", "")),
                control_mode=str(args.get("control_mode", "")),
                mic_mode=str(args.get("mic_mode", "")),
                voice_name=str(args.get("voice_name", "")),
                cursor_speed=str(args.get("cursor_speed", "")),
                hud_dock_layout=str(args.get("hud_dock_layout", "")),
                confirm_before_send=None if raw_cbs is None else bool(raw_cbs),
            )
            if res.get("voice_name") and res["voice_name"] != self.config.voice_name:
                asyncio.create_task(self._apply_voice_switch(str(res["voice_name"]), announce=True))
            return res
        if name == "lookup_youtube_or_web":
            q = str(args.get("query", "")).strip()
            if not q:
                q = self.router.memory.all_memories().get("user_youtube_channel", "")
            return await self.router.lookup_youtube_or_web(
                query=q,
                target=str(args.get("target", "youtube_most_viewed")),
                open_in_browser=bool(args.get("open_in_browser", True)),
            )
        if name == "snap_or_tile_windows":
            return await self.router.snap_or_tile_windows(
                app_name=str(args.get("app_name", "Finder")),
                layout=str(args.get("layout", "left_half")),
                second_app_name=str(args.get("second_app_name", "")),
            )
        if name == "macos_system_control":
            return await self.router.macos_system_control(
                operation=str(args.get("operation", "")),
                value=str(args.get("value", "")),
            )
        if name == "remember_user_fact":
            res = self.router.memory.remember(
                key=str(args.get("key", "")),
                value=str(args.get("value", "")),
            )
            await self.bridge.call("set_modes", {"memory_fact_count": len(self.router.memory.all_memories())})
            return res
        if name == "steer_active_goal":
            instr = str(args.get("instruction", "")).strip()
            if instr.lower() in ("cancel", "stop", "abort", "halt"):
                self.navigator.cancel()
                return {"success": True, "action": "cancelled_active_goal"}
            self.navigator.add_steering_note(instr)
            return {"success": True, "action": "queued_steering_note", "note": instr}
        return {"success": False, "error": f"Unknown tool '{name}'"}
