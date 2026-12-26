---
name: tandem-control
description: Control macOS desktop applications, inspect Accessibility UI trees, capture ScreenCaptureKit frames, and draw cyberpunk HUD overlays using Tandem's Split Control or Full Takeover engines.
---

# Tandem macOS Control Skill

Use the `tandem-macos-mcp` MCP server tools whenever the user asks you to look at their Mac desktop, guide them visually on screen with HUD highlights, or operate macOS applications:

1. **Zero-Focus-Stealing & Dead-On Semantic Clicking (`<35ms`)**:
   - Call `tandem_click_by_text(target_text="Follow", near_text="@alex_dev")` to click any button, link, or tab across any browser (`Chrome`, `Comet`, `Safari`, `Edge`, `Brave`, `Arc`) or native app by its label in `<35ms` with 0-pixel error!
   - Call `tandem_browser_mcp(action="get_state"|"switch_tab"|"open_url"|"query_dom"|"click"|"fill"|"set_browser", target_or_url="...", near_or_value="...")` for packaged multi-browser MCP control.
   - Or call `tandem_inspect_ui(app_name="...")` and `tandem_split_action(element_id="B1")` so the user keeps uninterrupted control of their physical mouse cursor.
2. **Visual Guidance (`Cyberpunk HUD`)**:
   - Call `tandem_draw_hud(kind="box"|"circle"|"arrow"|"reticle"|"pin"|"path", x=..., y=..., points_json="[[200,200],[400,250]]", label="...", color="emerald"|"violet"|"cyan")` using normalized `0..999` screen coordinates to highlight UI elements or sketch smooth Bezier paths directly on screen.
   - Call `tandem_show_subtitle(text="...")` to display crisp floating captions in Quiet mode.
3. **5-State Window Management, Menus, Tiling & Universal App Install**:
   - Call `tandem_list_windows()` to distinguish `VISIBLE`, `MINIMIZED_IN_DOCK`, `HIDDEN_CMD_H`, `RUNNING_NO_WINDOWS` (open in Dock with 0 windows!), and `NOT_RUNNING`.
   - Call `tandem_manage_window(app_name="...", action="open_or_focus"|"restore"|"new_window"|"minimize"|"maximize"|"close_tab"|"reopen_closed_tab"|"quit")` and `tandem_tile_windows(app_name="...", layout="left_half"|"side_by_side", second_app_name="...")`.
   - Call `tandem_menu_action(app_name="...", menu_path="File > New Window")` to inspect or click any app's macOS Menu Bar, and `tandem_install_app(app_or_package="...")` to install requested macOS software.
   - Call `tandem_youtube_or_web(query="@ChannelOrTopic", target="youtube_most_viewed"|"youtube_latest"|"web_search")` for `<1.2s` zero-quota YouTube (`Popular` chip + `/videos` + `/shorts`) view-count ranking or web lookup.
4. **Canvas, 3D Viewport & Drag Fallback (`Full Takeover`)**:
   - For canvas or 3D apps, call `tandem_capture_screen()` to inspect normalized `0..999` visual coordinates, `tandem_full_click(x=..., y=..., label="...")`, and `tandem_drag_mouse(from_x=..., from_y=..., to_x=..., to_y=..., button="left"|"middle"|"right", modifiers_csv="shift")` for drag-and-drop, sliders, 3D orbit, and 3D pan.
