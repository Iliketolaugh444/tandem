import SwiftUI
import AppKit

struct ControlDeckView: View {
    @ObservedObject var state: AppState
    @State private var apiKeyInput: String = ""
    @State private var showKeySavedToast: Bool = false
    @State private var showLogsCopiedToast: Bool = false
    @State private var consoleInput: String = ""
    @State private var jarvisPulse: Bool = false
    @State private var showReadMeSheet: Bool = false
    @State private var showSkillsSheet: Bool = false
    @State private var showMCPSheet: Bool = false
    @State private var showBrainSheet: Bool = false
    @State private var showLocalAISheet: Bool = false
    @State private var localOllamaModelLabel: String = ""
    @State private var savedSkillsCount: Int = 0
    @State private var pendingSkillsApprovalCount: Int = 0

    private let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    var body: some View {
        ZStack {
            HackerTheme.voidBlack.ignoresSafeArea()

            VStack(spacing: 12) {
                headerBar
                apiKeyVaultBar
                permissionsStripBar
                modeMatrixRow
                bottomConsoleSplit
            }
            .padding(16)
        }
        .frame(minWidth: 1120, minHeight: 760)
        .preferredColorScheme(.dark)
        .onAppear {
            loadSavedKeyIndicator()
            refreshSkillsBadgeCount()
            Task { await refreshLocalOllamaBadge() }
            _ = ScreenCaptureEngine.shared.checkPermission(promptIfNeeded: false)
            _ = AccessibilityMapper.shared.checkPermission(prompt: false)
            withAnimation(.easeInOut(duration: 2.1).repeatForever(autoreverses: true)) {
                jarvisPulse = true
            }
        }
        .onChange(of: state.logRevision) { _, _ in
            refreshSkillsBadgeCount()
        }
        .onChange(of: state.activeNavigatorModel) { _, _ in
            Task { await refreshLocalOllamaBadge() }
        }
        .sheet(isPresented: $showReadMeSheet) {
            ReadMeGuideSheetView(isPresented: $showReadMeSheet)
        }
        .sheet(isPresented: $showLocalAISheet, onDismiss: { Task { await refreshLocalOllamaBadge() } }) {
            LocalAIHybridSheetView(state: state, isPresented: $showLocalAISheet) {
                loadSavedKeyIndicator()
                Task { await refreshLocalOllamaBadge() }
            }
        }
        .sheet(isPresented: $showSkillsSheet, onDismiss: { refreshSkillsBadgeCount() }) {
            SkillsVaultSheetView(state: state, isPresented: $showSkillsSheet) { cmd in
                dispatchDirectTextCommand(cmd)
            }
        }
        .sheet(isPresented: $showMCPSheet) {
            MCPHubSheetView(state: state, isPresented: $showMCPSheet) { cmd in
                dispatchDirectTextCommand(cmd)
            }
        }
        .sheet(isPresented: $showBrainSheet) {
            MemoryAndObsidianSheetView(state: state, isPresented: $showBrainSheet) { cmd in
                dispatchDirectTextCommand(cmd)
            }
        }
    }

    // MARK: - 1. Top Tactical Telemetry Header

    private var headerBar: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 10) {
                    // Alive Jarvis Breathing Neural Core Orb
                    ZStack {
                        Circle()
                            .stroke(state.brainStatus.color.opacity(jarvisPulse ? 0.55 : 0.15), lineWidth: 1.6)
                            .frame(width: 22, height: 22)
                            .scaleEffect(jarvisPulse ? 1.18 : 0.86)
                        Circle()
                            .fill(state.brainStatus.color)
                            .frame(width: 10, height: 10)
                            .shadow(color: state.brainStatus.color, radius: jarvisPulse ? 10 : 4)
                    }

                    Text("TANDEM")
                        .font(.system(size: 22, weight: .black, design: .monospaced))
                        .foregroundStyle(HackerTheme.neonEmerald)

                    Text("// NEURAL MAC CO-PILOT")
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundStyle(HackerTheme.cyberViolet)

                    Text("v1.0")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(HackerTheme.cyberViolet.opacity(0.2)))
                        .foregroundStyle(HackerTheme.cyberViolet)
                }

                let voiceText = state.activeVoiceDisplay.isEmpty ? state.selectedVoice.rawValue.uppercased() : state.activeVoiceDisplay
                Text("LIVE: \(state.activeLiveModel) • NAV: \(state.activeNavigatorModel) • MCP: \(state.activeMCPSummary) • VOICE: \(voiceText)")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(HackerTheme.textSecondary)
                    .lineLimit(1)
            }
            .layoutPriority(1)

            Spacer(minLength: 6)

            // Live Efficiency Metrics (Gracefully scales 4 -> 2 -> 0 via ViewThatFits so header buttons NEVER wrap!)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    metricBadge(label: "FRAMES SENT", value: "\(state.framesCaptured)", color: HackerTheme.electricCyan)
                    metricBadge(label: "DIFF SKIPPED", value: "\(state.framesSkippedByDiff)", color: HackerTheme.neonEmerald)
                    metricBadge(label: "TOKENS SAVED", value: "~\(state.estimatedTokensSaved)", color: HackerTheme.cyberViolet)
                    metricBadge(label: "OVERRIDES", value: "\(state.humanOverridesCount)", color: HackerTheme.warningAmber)
                }
                HStack(spacing: 8) {
                    metricBadge(label: "DIFF SKIPPED", value: "\(state.framesSkippedByDiff)", color: HackerTheme.neonEmerald)
                    metricBadge(label: "TOKENS SAVED", value: "~\(state.estimatedTokensSaved)", color: HackerTheme.cyberViolet)
                }
                EmptyView()
            }

            // One-Click GUI Engine Lifecycle Controls (No Terminal Required!) + HUD Demo
            HStack(spacing: 6) {
                if state.pythonCoreConnected || state.managedEngineRunning {
                    Button {
                        CoreProcessManager.shared.stopEngine()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "stop.fill")
                            Text("STOP")
                                .font(.system(size: 11, weight: .heavy, design: .monospaced))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 8).fill(HackerTheme.dangerCrimson.opacity(0.22)))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(HackerTheme.dangerCrimson, lineWidth: 1.2))
                        .foregroundStyle(HackerTheme.textPrimary)
                    }
                    .buttonStyle(.plain)

                    Button {
                        CoreProcessManager.shared.restartEngine()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .bold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 9)
                            .background(RoundedRectangle(cornerRadius: 8).fill(HackerTheme.elevatedBg))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(HackerTheme.neonEmerald.opacity(0.6), lineWidth: 1))
                            .foregroundStyle(HackerTheme.neonEmerald)
                    }
                    .buttonStyle(.plain)
                    .help("Restart Neural Engine")
                } else {
                    Button {
                        CoreProcessManager.shared.startEngineInBackground()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "play.fill")
                            Text("START ENGINE")
                                .font(.system(size: 11.5, weight: .heavy, design: .monospaced))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 8).fill(HackerTheme.neonEmerald.opacity(0.28)))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(HackerTheme.neonEmerald, lineWidth: 1.4))
                        .foregroundStyle(HackerTheme.neonEmerald)
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    CoreProcessManager.shared.launchInTerminalWindow()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "terminal")
                        Text("TERM")
                            .font(.system(size: 10.5, weight: .heavy, design: .monospaced))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 8).fill(HackerTheme.obsidian))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(HackerTheme.cyberViolet.opacity(0.55), lineWidth: 1))
                    .foregroundStyle(HackerTheme.cyberViolet)
                }
                .buttonStyle(.plain)
                .help("Optional: Run Engine inside a visible macOS Terminal.app window")

                Button {
                    showMCPSheet = true
                } label: {
                    let mcpOn = state.activeMCPCount > 0
                    HStack(spacing: 5) {
                        Image(systemName: "cable.connector.horizontal")
                        Text(mcpOn ? "MCP (\(state.activeMCPCount))" : "MCP (OFF)")
                            .font(.system(size: 11, weight: .heavy, design: .monospaced))
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 8).fill((mcpOn ? HackerTheme.electricCyan : HackerTheme.textMuted).opacity(0.18)))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(mcpOn ? HackerTheme.electricCyan : HackerTheme.textMuted.opacity(0.5), lineWidth: 1.2))
                    .foregroundStyle(mcpOn ? HackerTheme.electricCyan : HackerTheme.textSecondary)
                }
                .buttonStyle(.plain)
                .help("Manage Live MCP Connections, Default Browser Target, CPU-Saver Toggles & Custom App MCP Builder")

                Button {
                    refreshSkillsBadgeCount()
                    showSkillsSheet = true
                } label: {
                    let hasPending = pendingSkillsApprovalCount > 0
                    HStack(spacing: 5) {
                        Image(systemName: hasPending ? "bolt.badge.exclamationmark.fill" : "bolt.badge.clock.fill")
                        Text(savedSkillsCount > 0 ? "SKILLS (\(savedSkillsCount))" : "SKILLS")
                            .font(.system(size: 11, weight: .heavy, design: .monospaced))
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 8).fill((hasPending ? HackerTheme.warningAmber : HackerTheme.neonEmerald).opacity(0.18)))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(hasPending ? HackerTheme.warningAmber : HackerTheme.neonEmerald.opacity(0.75), lineWidth: 1.2))
                    .foregroundStyle(hasPending ? HackerTheme.warningAmber : HackerTheme.neonEmerald)
                }
                .buttonStyle(.plain)
                .help("Open Versioned Skills Vault (Replay, Approve, Upgrade V1/V2/V3 & History)")

                Button {
                    showBrainSheet = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "brain.head.profile")
                        Text("BRAIN")
                            .font(.system(size: 11, weight: .heavy, design: .monospaced))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 8).fill(HackerTheme.cyberViolet.opacity(0.20)))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(HackerTheme.cyberViolet.opacity(0.85), lineWidth: 1.2))
                    .foregroundStyle(HackerTheme.textPrimary)
                }
                .buttonStyle(.plain)
                .help("Open 100%-Local Persistent Memory Vault (~/.tandem/memory.json), Linked Obsidian Second-Brain & 🎬 Creative Studio Co-Director")

                Button {
                    showReadMeSheet = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "book.pages.fill")
                        Text("READ ME")
                            .font(.system(size: 11, weight: .heavy, design: .monospaced))
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 8).fill(HackerTheme.elevatedBg))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(HackerTheme.electricCyan.opacity(0.8), lineWidth: 1.2))
                    .foregroundStyle(HackerTheme.electricCyan)
                }
                .buttonStyle(.plain)
                .help("High-Level Operator Guide (Modes, Multi-Provider API Keys, Skills & Handoffs)")

                Button {
                    Task { await DemoShowcase.runVisualHUDShowcase() }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "sparkles.tv.fill")
                        Text("DEMO")
                            .font(.system(size: 11, weight: .heavy, design: .monospaced))
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 8).fill(HackerTheme.elevatedBg))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(HackerTheme.electricCyan.opacity(0.6), lineWidth: 1))
                    .foregroundStyle(HackerTheme.textPrimary)
                }
                .buttonStyle(.plain)
            }
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(3)
        }
        .hackerCard(accent: HackerTheme.neonEmerald, glow: 0.16)
    }

    private func metricBadge(label: String, value: String, color: Color) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(label)
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                .foregroundStyle(HackerTheme.textMuted)
            Text(value)
                .font(.system(size: 15, weight: .heavy, design: .monospaced))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7).fill(HackerTheme.obsidian))
        .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: - 2A. Dedicated Responsive API Keychain Vault Bar (`SAVE KEY` Never Disappears at Any Window Size!)

    private var apiKeyVaultBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !state.apiKeyConfigured {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(HackerTheme.warningAmber)
                    Text("API KEY REQUIRED — Paste your Google AI Studio GEMINI_API_KEY below and click SAVE KEY (encrypted with AES-256 in your macOS Keychain).")
                        .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(HackerTheme.warningAmber)
                        .lineLimit(2)
                }
            }

            HStack(spacing: 10) {
                // Prominent Key Status Visual Cue Badge
                HStack(spacing: 6) {
                    Circle()
                        .fill(state.apiKeyConfigured ? HackerTheme.neonEmerald : HackerTheme.dangerCrimson)
                        .frame(width: 8, height: 8)
                        .shadow(color: state.apiKeyConfigured ? HackerTheme.neonEmerald : HackerTheme.dangerCrimson, radius: 5)

                    Image(systemName: state.apiKeyConfigured ? "lock.shield.fill" : "key.slash.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(state.apiKeyConfigured ? HackerTheme.neonEmerald : HackerTheme.dangerCrimson)

                    Text(
                        state.apiKeyConfigured
                            ? "KEY ACTIVE • \(state.activeKeyProvider) \(state.apiKeyMaskedHint)"
                            : "NO API KEY"
                    )
                    .font(.system(size: 11, weight: .heavy, design: .monospaced))
                    .foregroundStyle(state.apiKeyConfigured ? HackerTheme.neonEmerald : HackerTheme.dangerCrimson)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill((state.apiKeyConfigured ? HackerTheme.neonEmerald : HackerTheme.dangerCrimson).opacity(0.14))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder((state.apiKeyConfigured ? HackerTheme.neonEmerald : HackerTheme.dangerCrimson).opacity(0.75), lineWidth: 1.2)
                )
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(2)

                // Flexible Secure Input Field (shrinks/expands smoothly without ever pushing SAVE KEY off screen)
                SecureField(
                    state.apiKeyConfigured
                        ? "Encrypted in macOS Keychain — paste Gemini, OpenAI, Claude, Grok, OpenRouter, or ollama:<model> key to switch..."
                        : "Paste Gemini (AIza...), OpenAI, Claude, xAI Grok, OpenRouter, or ollama:<model> key...",
                    text: $apiKeyInput
                )
                .textFieldStyle(.plain)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(HackerTheme.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(minWidth: 90, maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 7).fill(HackerTheme.obsidian))
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(
                            state.apiKeyConfigured ? HackerTheme.cyberViolet.opacity(0.45) : HackerTheme.warningAmber.opacity(0.85),
                            lineWidth: 1.1
                        )
                )
                .onSubmit {
                    saveAPIKeyToVault()
                }

                // Always-Visible High-Priority SAVE KEY Button
                Button {
                    saveAPIKeyToVault()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: showKeySavedToast ? "checkmark.shield.fill" : "key.fill")
                        Text(showKeySavedToast ? "ENCRYPTED ✓" : "SAVE KEY")
                            .font(.system(size: 11, weight: .black, design: .monospaced))
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 7)
                            .fill(HackerTheme.neonEmerald.opacity(state.apiKeyConfigured ? 0.22 : 0.34))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .strokeBorder(HackerTheme.neonEmerald, lineWidth: 1.4)
                    )
                    .foregroundStyle(HackerTheme.neonEmerald)
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(3)

                // 1-Click Local Apple Silicon AI & $0 Hybrid Co-Brain Setup Button
                Button {
                    showLocalAISheet = true
                } label: {
                    let hasLocal = !localOllamaModelLabel.isEmpty
                    let shortLabel = localOllamaModelLabel.replacingOccurrences(of: "-instruct", with: "")
                    HStack(spacing: 5) {
                        Image(systemName: hasLocal ? "cpu.fill" : "bolt.shield.fill")
                        Text(hasLocal ? "LOCAL AI: \(shortLabel)" : "FREE LOCAL AI ($0 HYBRID)")
                            .font(.system(size: 10.5, weight: .black, design: .monospaced))
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 7)
                            .fill((hasLocal ? HackerTheme.electricCyan : HackerTheme.cyberViolet).opacity(0.22))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .strokeBorder(hasLocal ? HackerTheme.electricCyan : HackerTheme.cyberViolet, lineWidth: 1.2)
                    )
                    .foregroundStyle(hasLocal ? HackerTheme.electricCyan : HackerTheme.textPrimary)
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(2)
                .help("1-Click Setup for $0 Hybrid Mode (Free Gemini Voice + Local Apple Silicon Vision Brain) or 100% Offline Local Ollama")

                if state.apiKeyConfigured {
                    Button {
                        clearAPIKeyFromVault()
                    } label: {
                        Text("CLEAR")
                            .font(.system(size: 10, weight: .heavy, design: .monospaced))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 7).fill(HackerTheme.obsidian))
                            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(HackerTheme.dangerCrimson.opacity(0.55), lineWidth: 1))
                            .foregroundStyle(HackerTheme.dangerCrimson)
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(2)
                    .help("Remove GEMINI_API_KEY from macOS Keychain")
                }
            }

            // Helpful 1-line Hybrid Status / Discovery Hint directly under the API Key bar
            HStack(spacing: 6) {
                Image(systemName: localOllamaModelLabel.isEmpty ? "sparkles" : "checkmark.seal.fill")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(localOllamaModelLabel.isEmpty ? HackerTheme.cyberViolet : HackerTheme.electricCyan)
                Text(
                    localOllamaModelLabel.isEmpty
                        ? "Using a Free-Tier Gemini key (429 rate limits) or have no paid key? Click 'FREE LOCAL AI ($0 HYBRID)' above for 1-click local Apple Silicon AI setup!"
                        : (state.activeKeyProvider == "LOCAL OLLAMA"
                            ? "100% Offline Local Apple Silicon Mode active (\(localOllamaModelLabel)) — zero cloud tokens used."
                            : "$0 Hybrid Co-Brain active: Cloud Voice + Local Apple Silicon GPU (\(localOllamaModelLabel)) automatic 429 failover!")
                )
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(localOllamaModelLabel.isEmpty ? HackerTheme.textSecondary : HackerTheme.electricCyan)
                .lineLimit(1)
            }
        }
        .hackerCard(
            accent: state.apiKeyConfigured ? HackerTheme.neonEmerald : HackerTheme.warningAmber,
            glow: state.apiKeyConfigured ? 0.12 : 0.24
        )
    }

    // MARK: - 2B. Permissions Doctor & Engine Link Strip

    private var permissionsStripBar: some View {
        HStack(spacing: 10) {
            permissionPill(
                title: "SCREEN CAPTURE",
                ok: state.screenPermissionGranted,
                actionLabel: "GRANT"
            ) {
                _ = ScreenCaptureEngine.shared.checkPermission(promptIfNeeded: true)
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                    NSWorkspace.shared.open(url)
                }
            }

            permissionPill(
                title: "ACCESSIBILITY",
                ok: state.accessibilityPermissionGranted,
                actionLabel: "GRANT"
            ) {
                _ = AccessibilityMapper.shared.checkPermission(prompt: true)
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                    NSWorkspace.shared.open(url)
                }
            }

            HStack(spacing: 6) {
                Circle()
                    .fill(state.pythonCoreConnected ? HackerTheme.neonEmerald : HackerTheme.warningAmber)
                    .frame(width: 7, height: 7)
                Text(state.pythonCoreConnected ? "CORE LINKED • \(state.activeMCPCount) MCP" : "CORE STANDBY (:\(state.bridgePort))")
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(state.pythonCoreConnected ? HackerTheme.neonEmerald : HackerTheme.warningAmber)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 7).fill(HackerTheme.obsidian))

            Spacer(minLength: 4)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.lock.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(HackerTheme.cyberViolet)
                    Text("MACOS KEYCHAIN AES-256")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(HackerTheme.textSecondary)
                }
                EmptyView()
            }
        }
        .hackerCard(accent: HackerTheme.cyberViolet, glow: 0.06)
    }

    private func permissionPill(title: String, ok: Bool, actionLabel: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 7) {
            Circle()
                .fill(ok ? HackerTheme.neonEmerald : HackerTheme.dangerCrimson)
                .frame(width: 7, height: 7)
            Text("\(title): \(ok ? "OK" : "LOCKED")")
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .foregroundStyle(ok ? HackerTheme.textPrimary : HackerTheme.dangerCrimson)
            if !ok {
                Button(actionLabel, action: action)
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .heavy, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4).fill(HackerTheme.dangerCrimson.opacity(0.25)))
                    .foregroundStyle(HackerTheme.textPrimary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 7).fill(HackerTheme.obsidian))
    }

    // MARK: - 3. Three-Column Mode & Audio Matrix

    private var modeMatrixRow: some View {
        HStack(alignment: .top, spacing: 14) {
            // Column 1: 3 Feedback Modes
            VStack(alignment: .leading, spacing: 9) {
                sectionHeader(icon: "speaker.wave.2.bubble.fill", title: "FEEDBACK MODE (⌘⇧M)", accent: HackerTheme.neonEmerald)

                ForEach(FeedbackMode.allCases) { mode in
                    let active = state.feedbackMode == mode
                    Button {
                        state.feedbackMode = mode
                        if mode != .copilot { AudioEngineManager.shared.flushPlayback() }
                        state.log(.system, "Switched Feedback Mode -> \(mode.title)")
                        state.onModeChanged?()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: mode.icon)
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(active ? mode.accent : HackerTheme.textMuted)
                                .frame(width: 22)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(mode.title)
                                    .font(.system(size: 12, weight: .heavy, design: .monospaced))
                                    .foregroundStyle(active ? HackerTheme.textPrimary : HackerTheme.textSecondary)
                                Text(mode.subtitle)
                                    .font(.system(size: 11))
                                    .foregroundStyle(HackerTheme.textMuted)
                            }
                            Spacer()
                            if active {
                                Text("ACTIVE")
                                    .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(mode.accent.opacity(0.22)))
                                    .foregroundStyle(mode.accent)
                            }
                        }
                        .padding(9)
                        .background(RoundedRectangle(cornerRadius: 8).fill(active ? HackerTheme.elevatedBg : HackerTheme.obsidian))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(active ? mode.accent : Color.clear, lineWidth: 1.2)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity)
            .hackerCard(accent: state.feedbackMode.accent)

            // Column 2: Desktop Control Engine (Split vs Full)
            VStack(alignment: .leading, spacing: 9) {
                sectionHeader(icon: "cpu.fill", title: "CONTROL ENGINE (⌘⇧K)", accent: HackerTheme.cyberViolet)

                ForEach(ControlMode.allCases) { mode in
                    let active = state.controlMode == mode
                    Button {
                        state.controlMode = mode
                        state.log(.system, "Switched Control Mode -> \(mode.title)")
                        state.onModeChanged?()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: mode.icon)
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(active ? mode.accent : HackerTheme.textMuted)
                                .frame(width: 22)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(mode.title)
                                    .font(.system(size: 12, weight: .heavy, design: .monospaced))
                                    .foregroundStyle(active ? HackerTheme.textPrimary : HackerTheme.textSecondary)
                                Text(mode.subtitle)
                                    .font(.system(size: 11))
                                    .foregroundStyle(HackerTheme.textMuted)
                            }
                            Spacer()
                            if active {
                                Circle().fill(mode.accent).frame(width: 8, height: 8)
                            }
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 8).fill(active ? HackerTheme.elevatedBg : HackerTheme.obsidian))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(active ? mode.accent : Color.clear, lineWidth: 1.2)
                        )
                    }
                    .buttonStyle(.plain)
                }

                // Skydive-style Cursor Speed Tiers + Skyshot (⌘⇧S) Pointer Lock
                HStack(spacing: 6) {
                    Text("SPEED:")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(HackerTheme.textMuted)
                    ForEach(CursorSpeed.allCases) { spd in
                        let isSel = state.cursorSpeed == spd
                        Button {
                            state.cursorSpeed = spd
                            if spd == .teach {
                                WorkflowRecorder.shared.startRecording(clearExisting: false)
                            } else if WorkflowRecorder.shared.isRecording {
                                _ = WorkflowRecorder.shared.stopRecording()
                            }
                            state.log(.system, "Cursor Glide Speed -> \(spd.rawValue.uppercased())\(spd == .teach ? " (Workflow Learning Recorder ON)" : "")")
                        } label: {
                            Text(spd == .fastest ? "FAST" : (spd == .normal ? "BALANCED" : "TEACH"))
                                .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(RoundedRectangle(cornerRadius: 5).fill(isSel ? HackerTheme.neonEmerald.opacity(0.22) : HackerTheme.obsidian))
                                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(isSel ? HackerTheme.neonEmerald : Color.clear, lineWidth: 1))
                                .foregroundStyle(isSel ? HackerTheme.neonEmerald : HackerTheme.textSecondary)
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                    Text("⌘⇧S SKYSHOT")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(HackerTheme.electricCyan)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7).fill(HackerTheme.obsidian))

                // v1.0: Draft-Before-Send Text Gate + Draggable Top/Column HUD Dock Controls
                HStack(spacing: 6) {
                    Button {
                        state.confirmBeforeSend.toggle()
                        state.log(
                            .system,
                            state.confirmBeforeSend
                                ? "Draft-Before-Send Gate -> ON (asks approval before sending written replies; clicks stay instant)"
                                : "Draft-Before-Send Gate -> OFF (auto-submits written replies immediately)"
                        )
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: state.confirmBeforeSend ? "checkmark.bubble.fill" : "bolt.horizontal.fill")
                                .font(.system(size: 10, weight: .bold))
                            Text(state.confirmBeforeSend ? "DRAFT: ASK FIRST" : "DRAFT: AUTO-SEND")
                                .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4.5)
                        .background(
                            RoundedRectangle(cornerRadius: 5)
                                .fill((state.confirmBeforeSend ? HackerTheme.electricCyan : HackerTheme.warningAmber).opacity(0.20))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5)
                                .strokeBorder(state.confirmBeforeSend ? HackerTheme.electricCyan : HackerTheme.warningAmber.opacity(0.75), lineWidth: 1)
                        )
                        .foregroundStyle(state.confirmBeforeSend ? HackerTheme.electricCyan : HackerTheme.warningAmber)
                    }
                    .buttonStyle(.plain)
                    .help("When ON (default), Tandem types replies visibly first and asks before pressing Send so pauses never send half-finished thoughts.")

                    Spacer(minLength: 2)

                    Text("HUD:")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(HackerTheme.textMuted)

                    ForEach(HUDDockLayout.allCases) { dock in
                        let active = (state.hudDockLayout == dock)
                        Button {
                            state.hudDockLayout = dock
                            state.log(.system, "HUD Command Bar Dock -> \(dock.rawValue.uppercased())")
                        } label: {
                            Image(systemName: dock == .leftColumn ? "sidebar.left" : (dock == .topBar ? "menubar.rectangle" : "sidebar.right"))
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 4.5)
                                .background(RoundedRectangle(cornerRadius: 4.5).fill(active ? HackerTheme.neonEmerald.opacity(0.22) : HackerTheme.voidBlack))
                                .overlay(RoundedRectangle(cornerRadius: 4.5).strokeBorder(active ? HackerTheme.neonEmerald : Color.clear, lineWidth: 1))
                                .foregroundStyle(active ? HackerTheme.neonEmerald : HackerTheme.textSecondary)
                        }
                        .buttonStyle(.plain)
                        .help(dock == .topBar ? "Top Horizontal Command Bar (Draggable)" : "Dock HUD as \(dock.rawValue.capitalized) Vertical Column (Draggable)")
                    }

                    Button {
                        state.resetHUDPosition()
                        state.log(.system, "Reset draggable HUD Command Bar to default \(state.hudDockLayout.rawValue.uppercased()) anchor.")
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 9.5, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 4.5)
                            .background(RoundedRectangle(cornerRadius: 4.5).fill(HackerTheme.voidBlack))
                            .foregroundStyle(HackerTheme.textMuted)
                    }
                    .buttonStyle(.plain)
                    .help("Snap draggable HUD bar back to default anchor")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7).fill(HackerTheme.obsidian))

                // Kill-switch & Console shortcut callout
                HStack(spacing: 8) {
                    Image(systemName: "bolt.shield.fill")
                        .foregroundStyle(HackerTheme.dangerCrimson)
                    Text("KILL-SWITCH: Double-Tap ESC (⎋⎋) or Move Mouse")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(HackerTheme.textSecondary)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(HackerTheme.obsidian))
            }
            .frame(maxWidth: .infinity)
            .hackerCard(accent: state.controlMode.accent)

            // Column 3: M4 Voice Gate, AI Voice Selector & Spectrum Visualizer
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    sectionHeader(icon: "waveform", title: "M4 VOICE GATE (⌘⇧L)", accent: HackerTheme.electricCyan)
                    Spacer()
                    Menu {
                        ForEach(GeminiVoice.allCases) { v in
                            Button {
                                state.persistVoiceToEnv(v)
                            } label: {
                                Text(state.selectedVoice == v ? "✓ \(v.label)" : v.label)
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "person.wave.2.fill")
                            Text("VOICE: \(state.selectedVoice.rawValue.uppercased())")
                                .font(.system(size: 10, weight: .heavy, design: .monospaced))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 5).fill(HackerTheme.cyberViolet.opacity(0.22)))
                        .foregroundStyle(HackerTheme.cyberViolet)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }

                HStack(spacing: 6) {
                    ForEach(MicMode.allCases) { m in
                        let active = state.micMode == m
                        Button {
                            state.micMode = m
                            state.log(.voice, "Mic Mode -> \(m.title)")
                            state.onModeChanged?()
                        } label: {
                            Text(m == .alwaysListening ? "ALWAYS ON" : (m == .pushToTalk ? "PTT (⌥)" : "MUTED"))
                                .font(.system(size: 10.5, weight: .heavy, design: .monospaced))
                                .padding(.vertical, 7)
                                .frame(maxWidth: .infinity)
                                .background(RoundedRectangle(cornerRadius: 7).fill(active ? HackerTheme.elevatedBg : HackerTheme.obsidian))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7)
                                        .strokeBorder(active ? HackerTheme.electricCyan : Color.clear, lineWidth: 1.2)
                                )
                                .foregroundStyle(active ? HackerTheme.electricCyan : HackerTheme.textSecondary)
                        }
                        .buttonStyle(.plain)
                    }
                }

                // Live 24-Bar Cyberpunk Spectrum
                HStack(alignment: .bottom, spacing: 3) {
                    ForEach(0..<state.waveformBars.count, id: \.self) { idx in
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(
                                LinearGradient(
                                    colors: [HackerTheme.neonEmerald, HackerTheme.cyberViolet],
                                    startPoint: .bottom,
                                    endPoint: .top
                                )
                            )
                            .frame(maxWidth: .infinity)
                            .frame(height: max(5, state.waveformBars[idx] * 54))
                    }
                }
                .frame(height: 58)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8).fill(HackerTheme.obsidian))

                HStack {
                    Circle()
                        .fill(state.micConnected ? HackerTheme.neonEmerald : HackerTheme.warningAmber)
                        .frame(width: 7, height: 7)
                    Text(state.micDeviceName)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(HackerTheme.textSecondary)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        AudioEngineManager.shared.playTestChime()
                        state.log(.voice, "Played headset output verification chime.")
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "speaker.wave.2.fill")
                            Text("TEST")
                        }
                        .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 4).fill(HackerTheme.neonEmerald.opacity(0.20)))
                        .foregroundStyle(HackerTheme.neonEmerald)
                    }
                    .buttonStyle(.plain)

                    Text("VAD: \(String(format: "%.3f", state.vadThreshold))")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(HackerTheme.textMuted)
                }

                Slider(value: Binding(
                    get: { Double(state.vadThreshold) },
                    set: { state.vadThreshold = Float($0) }
                ), in: 0.006...0.060)
                .tint(HackerTheme.neonEmerald)
            }
            .frame(maxWidth: .infinity)
            .hackerCard(accent: HackerTheme.electricCyan)
        }
    }

    // MARK: - 4. Bottom Split: Live Activity Terminal + Accessibility UI Map

    private var bottomConsoleSplit: some View {
        HStack(spacing: 14) {
            // Left: Live Tactical Event & Antigravity Builder Stream
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    sectionHeader(icon: "terminal.fill", title: "LIVE NEURAL & REFLEX STREAM", accent: HackerTheme.neonEmerald)
                    Spacer()
                    if !state.activeBuilderTask.isEmpty {
                        Text("AGY BUILDING: \(state.activeBuilderTask)")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(HackerTheme.cyberViolet)
                            .lineLimit(1)
                    }

                    Button {
                        let transcript = state.formattedTranscript()
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(transcript, forType: .string)
                        showLogsCopiedToast = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                            showLogsCopiedToast = false
                        }
                    } label: {
                        Text(showLogsCopiedToast ? "COPIED ✓" : "COPY ALL")
                            .font(.system(size: 10, weight: .heavy, design: .monospaced))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 5).fill(HackerTheme.neonEmerald.opacity(0.20)))
                            .foregroundStyle(HackerTheme.neonEmerald)
                    }
                    .buttonStyle(.plain)

                    Button {
                        state.clearLogs()
                    } label: {
                        Text("CLEAR")
                            .font(.system(size: 10, weight: .heavy, design: .monospaced))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 5).fill(HackerTheme.elevatedBg))
                            .foregroundStyle(HackerTheme.textSecondary)
                    }
                    .buttonStyle(.plain)
                }

                SelectableLogStreamView(logs: state.logs, revision: state.logRevision, timeFormatter: timeFormatter)
                    .background(RoundedRectangle(cornerRadius: 8).fill(HackerTheme.obsidian))
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                // Direct Command Bar inside Control Deck
                HStack(spacing: 8) {
                    Text("TANDEM>")
                        .font(.system(size: 12, weight: .heavy, design: .monospaced))
                        .foregroundStyle(HackerTheme.neonEmerald)

                    TextField("Type any desktop command or coding task (or press ⌘⇧Space anywhere)...", text: $consoleInput)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(HackerTheme.textPrimary)
                        .onSubmit {
                            submitConsoleCommand()
                        }

                    Button("SEND") {
                        submitConsoleCommand()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .heavy, design: .monospaced))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 6).fill(HackerTheme.neonEmerald.opacity(0.22)))
                    .foregroundStyle(HackerTheme.neonEmerald)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 8).fill(HackerTheme.obsidian))
            }
            .frame(maxWidth: .infinity)
            .hackerCard(accent: HackerTheme.neonEmerald, glow: 0.08)

            // Right: Live Accessibility UI Tree Inspector & Hotkeys
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    sectionHeader(icon: "viewfinder", title: "ACCESSIBILITY UI MAP (\(state.activeFrontmostApp))", accent: HackerTheme.cyberViolet)
                    Spacer()
                    Button {
                        let found = AccessibilityMapper.shared.scanApplication(maxNodes: 80)
                        state.log(.vision, "Scanned \(found.count) actionable AX controls.")
                    } label: {
                        Text("SCAN NOW")
                            .font(.system(size: 10, weight: .heavy, design: .monospaced))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 5).fill(HackerTheme.cyberViolet.opacity(0.24)))
                            .foregroundStyle(HackerTheme.cyberViolet)
                    }
                    .buttonStyle(.plain)
                }

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        if state.axElements.isEmpty {
                            Text("Click SCAN NOW (with Accessibility granted) to inspect zero-focus-stealing Split-Control targets.")
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(HackerTheme.textMuted)
                                .padding(10)
                        } else {
                            ForEach(state.axElements) { elem in
                                HStack(spacing: 8) {
                                    Text(elem.id)
                                        .font(.system(size: 11, weight: .heavy, design: .monospaced))
                                        .foregroundStyle(HackerTheme.neonEmerald)
                                        .frame(width: 34, alignment: .leading)

                                    Text(elem.role)
                                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(HackerTheme.cyberViolet)
                                        .frame(width: 78, alignment: .leading)

                                    Text(elem.title.isEmpty ? "(untitled)" : elem.title)
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundStyle(HackerTheme.textPrimary)
                                        .lineLimit(1)

                                    Spacer()

                                    Text("\(elem.normX),\(elem.normY)")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(HackerTheme.textMuted)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(RoundedRectangle(cornerRadius: 5).fill(HackerTheme.panelBg.opacity(0.5)))
                            }
                        }
                    }
                    .padding(6)
                }
                .background(RoundedRectangle(cornerRadius: 8).fill(HackerTheme.obsidian))

                // Tactical Hotkey Legend
                HStack(spacing: 12) {
                    hotkeyTag("⌘⇧Space", "Console")
                    hotkeyTag("⌘⇧M", "3 Modes")
                    hotkeyTag("⌘⇧K", "Split/Full")
                    hotkeyTag("Right ⌥", "PTT")
                    hotkeyTag("⎋⎋", "Kill")
                }
                .padding(.top, 2)
            }
            .frame(width: 390)
            .hackerCard(accent: HackerTheme.cyberViolet, glow: 0.08)
        }
    }

    private func sectionHeader(icon: String, title: String, accent: Color) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(accent)
            Text(title)
                .font(.system(size: 11.5, weight: .heavy, design: .monospaced))
                .foregroundStyle(HackerTheme.textPrimary)
        }
    }

    private func hotkeyTag(_ keys: String, _ desc: String) -> some View {
        HStack(spacing: 4) {
            Text(keys)
                .font(.system(size: 10, weight: .heavy, design: .monospaced))
                .foregroundStyle(HackerTheme.neonEmerald)
            Text(desc)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(HackerTheme.textMuted)
        }
    }

    private func submitConsoleCommand() {
        let trimmed = consoleInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        consoleInput = ""
        dispatchDirectTextCommand(trimmed)
    }

    private func dispatchDirectTextCommand(_ trimmed: String) {
        state.log(.voice, "Console > \(trimmed)")
        if state.pythonCoreConnected {
            state.onUserCommandSubmitted?(trimmed)
        } else if CoreProcessManager.shared.hasConfiguredAPIKey() {
            state.log(.system, "Auto-starting Tandem Engine and dispatching command...")
            CoreProcessManager.shared.startEngineInBackground()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                state.onUserCommandSubmitted?(trimmed)
            }
        } else {
            state.showSubtitle("Paste an API key in the SAVE KEY bar above first!", speaker: "SYS", duration: 4.5)
        }
    }

    private func refreshSkillsBadgeCount() {
        let loaded = SkillsFileStore.loadSkills()
        savedSkillsCount = loaded.count
        pendingSkillsApprovalCount = loaded.filter { !$0.approved }.count
    }

    @MainActor
    private func refreshLocalOllamaBadge() async {
        let snap = await LocalOllamaManager.probeStatus()
        localOllamaModelLabel = snap.daemonRunning ? snap.activeVisionModel : ""
    }

    private func loadSavedKeyIndicator() {
        if let hint = KeychainVault.maskedHint() {
            state.apiKeyConfigured = true
            state.apiKeyMaskedHint = hint
            state.applyStaticCapabilityPreview(provider: KeychainVault.detectedProviderLabel())
        } else {
            state.apiKeyConfigured = false
            state.apiKeyMaskedHint = ""
            state.applyStaticCapabilityPreview(provider: "NONE")
        }
    }

    private func saveAPIKeyToVault() {
        let key = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            state.showSubtitle("Paste your API key into the text box before clicking SAVE KEY.", speaker: "VAULT", duration: 3.5)
            return
        }
        guard KeychainVault.saveAPIKey(key) else {
            state.log(.shield, "Failed to write API key to macOS Keychain.")
            return
        }

        apiKeyInput = ""
        state.apiKeyConfigured = true
        state.apiKeyMaskedHint = KeychainVault.maskedHint() ?? "••••"
        let prov = KeychainVault.detectedProviderLabel()
        state.applyStaticCapabilityPreview(provider: prov)
        showKeySavedToast = true
        state.log(.system, "Encrypted \(prov) API key into macOS Login Keychain (AES-256) — restarting engine...")
        CoreProcessManager.shared.restartEngine()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) {
            showKeySavedToast = false
        }
    }

    private func clearAPIKeyFromVault() {
        _ = KeychainVault.deleteAPIKey()
        apiKeyInput = ""
        state.apiKeyConfigured = false
        state.apiKeyMaskedHint = ""
        state.applyStaticCapabilityPreview(provider: "NONE")
        CoreProcessManager.shared.stopEngine()
        state.log(.shield, "Removed API key from macOS Keychain — paste a key and click SAVE KEY to activate.")
    }
}

// MARK: - Native Multi-Line Selectable Cyberpunk Log View (NSTextView)

struct SelectableLogStreamView: NSViewRepresentable {
    let logs: [ActivityLogEntry]
    let revision: Int
    let timeFormatter: DateFormatter

    final class Coordinator {
        var renderedCount: Int = 0
        var lastFirstId: UUID? = nil
        var lastRevision: Int = -1
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.drawsBackground = true
        scrollView.backgroundColor = NSColor(calibratedRed: 0.047, green: 0.059, blue: 0.094, alpha: 1.0)
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        if let textView = scrollView.documentView as? NSTextView {
            textView.isEditable = false
            textView.isSelectable = true
            textView.isRichText = true
            textView.importsGraphics = false
            textView.drawsBackground = true
            textView.backgroundColor = NSColor(calibratedRed: 0.047, green: 0.059, blue: 0.094, alpha: 1.0)
            textView.textContainerInset = NSSize(width: 10, height: 10)
            textView.isAutomaticLinkDetectionEnabled = false
            textView.selectedTextAttributes = [
                .backgroundColor: HackerTheme.nsEmerald.withAlphaComponent(0.28),
                .foregroundColor: NSColor.white
            ]
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard context.coordinator.lastRevision != revision,
              let textView = scrollView.documentView as? NSTextView,
              let storage = textView.textStorage else { return }

        context.coordinator.lastRevision = revision

        // Check whether user currently has an active drag-selection or scrolled away from bottom
        let hasActiveSelection = textView.selectedRange().length > 0
        let clipBounds = scrollView.contentView.bounds
        let docHeight = textView.bounds.height
        let isNearBottom = (docHeight - clipBounds.maxY) < 48.0

        let firstId = logs.first?.id
        let canIncrementalAppend = (
            firstId != nil &&
            firstId == context.coordinator.lastFirstId &&
            logs.count >= context.coordinator.renderedCount &&
            context.coordinator.renderedCount > 0
        )

        storage.beginEditing()
        if canIncrementalAppend {
            for i in context.coordinator.renderedCount..<logs.count {
                storage.append(formatEntry(logs[i]))
            }
        } else {
            storage.setAttributedString(NSAttributedString())
            for item in logs {
                storage.append(formatEntry(item))
            }
        }
        storage.endEditing()

        context.coordinator.renderedCount = logs.count
        context.coordinator.lastFirstId = firstId

        // Preserve user's active text selection & scroll inspection when highlighting mistakes!
        if !hasActiveSelection && isNearBottom {
            textView.scrollToEndOfDocument(nil)
        }
    }

    private func formatEntry(_ item: ActivityLogEntry) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.paragraphSpacing = 3
        paragraph.headIndent = 116

        let timeFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        let tagFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .heavy)
        let msgFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

        let mutedColor = NSColor(calibratedRed: 0.412, green: 0.471, blue: 0.580, alpha: 1.0)
        let primaryColor = NSColor(calibratedRed: 0.945, green: 0.965, blue: 0.988, alpha: 1.0)

        let result = NSMutableAttributedString()
        let timeStr = timeFormatter.string(from: item.timestamp) + "  "
        let paddedCat = "[\(item.category.rawValue)]".padding(toLength: 7, withPad: " ", startingAt: 0)

        result.append(NSAttributedString(string: timeStr, attributes: [
            .font: timeFont,
            .foregroundColor: mutedColor,
            .paragraphStyle: paragraph
        ]))
        result.append(NSAttributedString(string: paddedCat, attributes: [
            .font: tagFont,
            .foregroundColor: item.nsColor,
            .paragraphStyle: paragraph
        ]))
        result.append(NSAttributedString(string: item.message + "\n", attributes: [
            .font: msgFont,
            .foregroundColor: primaryColor,
            .paragraphStyle: paragraph
        ]))
        return result
    }
}
