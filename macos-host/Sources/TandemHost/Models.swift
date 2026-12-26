import Foundation
import SwiftUI

enum FeedbackMode: String, Codable, CaseIterable, Identifiable {
    case copilot = "copilot"   // Mode 1: Live Voice + Tactical HUD
    case quiet   = "quiet"     // Mode 2: Muted Audio + Floating HUD Subtitles
    case ghost   = "ghost"     // Mode 3: Silent Stealth Execution (8px beacon only, zero chatter)

    var id: String { rawValue }

    var title: String {
        switch self {
        case .copilot: return "CO-PILOT"
        case .quiet:   return "QUIET HUD"
        case .ghost:   return "GHOST STEALTH"
        }
    }

    var subtitle: String {
        switch self {
        case .copilot: return "Full Voice + Tactical Overlays"
        case .quiet:   return "Silent Audio + On-Screen Captions"
        case .ghost:   return "Zero Chatter + Pure Execution"
        }
    }

    var icon: String {
        switch self {
        case .copilot: return "waveform.badge.mic"
        case .quiet:   return "captions.bubble.fill"
        case .ghost:   return "eye.slash.circle.fill"
        }
    }

    var accent: Color {
        switch self {
        case .copilot: return HackerTheme.neonEmerald
        case .quiet:   return HackerTheme.electricCyan
        case .ghost:   return HackerTheme.cyberViolet
        }
    }

    func next() -> FeedbackMode {
        switch self {
        case .copilot: return .quiet
        case .quiet:   return .ghost
        case .ghost:   return .copilot
        }
    }
}

enum ControlMode: String, Codable, CaseIterable, Identifiable {
    case split = "split"       // Background AXUIElement + PostToPid (zero focus steal)
    case full  = "full"        // Physical Cursor & Keyboard CGEvent takeover (Esc-Esc / mouse yield)

    var id: String { rawValue }

    var title: String {
        switch self {
        case .split: return "SPLIT CONTROL"
        case .full:  return "FULL TAKEOVER"
        }
    }

    var subtitle: String {
        switch self {
        case .split: return "Background AX + PID (Keep Your Cursor)"
        case .full:  return "Hardware Mouse/Keys (Move Mouse to Yield)"
        }
    }

    var icon: String {
        switch self {
        case .split: return "rectangle.split.2x1.fill"
        case .full:  return "cursorarrow.motionlines"
        }
    }

    var accent: Color {
        switch self {
        case .split: return HackerTheme.cyberViolet
        case .full:  return HackerTheme.neonEmerald
        }
    }

    func toggled() -> ControlMode {
        self == .split ? .full : .split
    }
}

enum MicMode: String, Codable, CaseIterable, Identifiable {
    case alwaysListening = "always_listening"
    case pushToTalk      = "push_to_talk"
    case muted           = "muted"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .alwaysListening: return "ALWAYS LISTENING"
        case .pushToTalk:      return "PUSH-TO-TALK"
        case .muted:           return "MUTED"
        }
    }

    var subtitle: String {
        switch self {
        case .alwaysListening: return "Local M4 VAD + 60s Zero-Token Auto-Park"
        case .pushToTalk:      return "Hold Right Option (⌥) to Speak"
        case .muted:           return "Console Input Only (⌘⇧Space)"
        }
    }

    var icon: String {
        switch self {
        case .alwaysListening: return "mic.fill"
        case .pushToTalk:      return "hand.tap.fill"
        case .muted:           return "mic.slash.fill"
        }
    }
}

enum GeminiVoice: String, Codable, CaseIterable, Identifiable {
    case puck   = "Puck"
    case charon = "Charon"
    case fenrir = "Fenrir"
    case orus   = "Orus"
    case kore   = "Kore"
    case aoede  = "Aoede"
    case zephyr = "Zephyr"
    case leda   = "Leda"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .puck:   return "Puck — Upbeat & Quick"
        case .charon: return "Charon — Deep Tactical"
        case .fenrir: return "Fenrir — Bold & Punchy"
        case .orus:   return "Orus — Calm Baritone"
        case .kore:   return "Kore — Confident & Warm"
        case .aoede:  return "Aoede — Bright & Natural"
        case .zephyr: return "Zephyr — Crisp Futuristic"
        case .leda:   return "Leda — Studio Articulate"
        }
    }
}

enum HUDDockLayout: String, Codable, CaseIterable, Identifiable {
    case topBar      = "top"
    case leftColumn  = "left"
    case rightColumn = "right"

    var id: String { rawValue }
}

enum CursorSpeed: String, Codable, CaseIterable, Identifiable {
    case fastest = "fastest"
    case normal  = "normal"
    case teach   = "teach"

    var id: String { rawValue }

    var steps: Int {
        switch self {
        case .fastest: return 2
        case .normal:  return 4
        case .teach:   return 16
        }
    }

    var stepDelayMicros: useconds_t {
        switch self {
        case .fastest: return 2_500
        case .normal:  return 3_500
        case .teach:   return 11_000
        }
    }
}

struct GhostCursorOverlay: Equatable {
    var x: Double
    var y: Double
    var fromX: Double?
    var fromY: Double?
    var label: String
    var color: String
    var createdAt: Date = Date()
    var expiresAt: Date
}

enum BrainStatus: String, Codable {
    case parked               = "PARKED // 0 TOKENS"
    case listening            = "LIVE // LISTENING"
    case thinking             = "REFLEX // PROCESSING"
    case acting               = "EXECUTING // ACTION"
    case building             = "ANTIGRAVITY // BUILDING"
    case awaitingConfirmation = "SHIELD // CONFIRM REQUIRED"
    case halted               = "OVERRIDE // HALTED"
    case demo                 = "DEMO // LOCAL SANDBOX"

    var color: Color {
        switch self {
        case .parked:               return HackerTheme.warningAmber
        case .listening:            return HackerTheme.neonEmerald
        case .thinking:             return HackerTheme.electricCyan
        case .acting:               return HackerTheme.neonEmerald
        case .building:             return HackerTheme.cyberViolet
        case .awaitingConfirmation: return HackerTheme.dangerCrimson
        case .halted:               return HackerTheme.dangerCrimson
        case .demo:                 return HackerTheme.cyberViolet
        }
    }
}

struct HUDAnnotation: Identifiable, Codable, Equatable {
    enum Kind: String, Codable {
        case box     = "box"
        case circle  = "circle"
        case arrow   = "arrow"
        case reticle = "reticle"
        case pulse   = "pulse"
        case path    = "path"
        case pin     = "pin"
    }

    var id: String
    var kind: Kind
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var toX: Double?
    var toY: Double?
    var points: [[Double]]? = nil
    var closed: Bool? = nil
    var smooth: Bool? = nil
    var label: String
    var color: String
    var createdAt: Date = Date()
    var expiresAt: Date
}

struct AXElementNode: Identifiable, Codable, Equatable {
    var id: String
    var role: String
    var title: String
    var value: String
    var enabled: Bool
    var focused: Bool
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var normX: Int
    var normY: Int
    var appName: String
    var pid: Int32
}

struct SafetyPrompt: Identifiable, Codable, Equatable {
    var id: String
    var actionSummary: String
    var riskReason: String
    var commandPreview: String
    var createdAt: Date
}

struct ActivityLogEntry: Identifiable, Equatable {
    enum Category: String {
        case system  = "SYS"
        case voice   = "LIVE"
        case vision  = "VIS"
        case reflex  = "RFLX"
        case builder = "AGY"
        case shield  = "SHLD"
    }

    let id = UUID()
    let timestamp: Date
    let category: Category
    let message: String

    var color: Color {
        switch category {
        case .system:  return HackerTheme.textSecondary
        case .voice:   return HackerTheme.electricCyan
        case .vision:  return HackerTheme.neonEmerald
        case .reflex:  return HackerTheme.matrixGreen
        case .builder: return HackerTheme.cyberViolet
        case .shield:  return HackerTheme.dangerCrimson
        }
    }

    var nsColor: NSColor {
        switch category {
        case .system:  return NSColor(calibratedRed: 0.631, green: 0.686, blue: 0.784, alpha: 1.0)
        case .voice:   return HackerTheme.nsCyan
        case .vision:  return HackerTheme.nsEmerald
        case .reflex:  return HackerTheme.nsEmerald
        case .builder: return HackerTheme.nsViolet
        case .shield:  return HackerTheme.nsCrimson
        }
    }
}

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    // Core Modes (persisted across launches in UserDefaults when not running headless tests)
    @Published var feedbackMode: FeedbackMode = .copilot {
        didSet { saveUserPreferences() }
    }
    @Published var controlMode: ControlMode = .split {
        didSet { saveUserPreferences() }
    }
    @Published var micMode: MicMode = .alwaysListening {
        didSet { saveUserPreferences() }
    }
    @Published var selectedVoice: GeminiVoice = .puck
    @Published var brainStatus: BrainStatus = .parked

    // HUD & Subtitle State
    @Published var annotations: [HUDAnnotation] = []
    @Published var ghostCursor: GhostCursorOverlay? = nil
    @Published var hudDisplayQuartzOrigin: CGPoint = .zero
    @Published var cursorSpeed: CursorSpeed = .normal
    @Published var hudDockLayout: HUDDockLayout = .topBar {
        didSet {
            saveUserPreferences()
            onHUDLayoutChanged?()
        }
    }
    @Published var confirmBeforeSend: Bool = true {
        didSet {
            saveUserPreferences()
            onModeChanged?()
        }
    }
    @Published var linkedObsidianVaultName: String = ""
    @Published var linkedObsidianNoteCount: Int = 0
    @Published var memoryFactCount: Int = 0
    @Published var activeSubtitle: String = ""
    @Published var subtitleSpeaker: String = "TANDEM"
    @Published var subtitleExpiresAt: Date = .distantPast
    @Published var activeSafetyPrompt: SafetyPrompt? = nil
    @Published var isCommandBarVisible: Bool = false
    @Published var commandBarText: String = ""

    // Audio & VAD Telemetry
    @Published var micConnected: Bool = false
    @Published var micDeviceName: String = "Scanning Audio Hardware..."
    @Published var isPushToTalkHeld: Bool = false
    @Published var isVoiceDetected: Bool = false
    @Published var waveformBars: [CGFloat] = Array(repeating: 0.08, count: 24)
    @Published var vadThreshold: Float = 0.016 {
        didSet { saveUserPreferences() }
    }

    // Vision & Efficiency Telemetry
    @Published var framesCaptured: Int = 0
    @Published var framesSkippedByDiff: Int = 0
    @Published var lastFrameDiffPercent: Double = 0.0
    @Published var estimatedTokensSaved: Int = 0
    @Published var axElements: [AXElementNode] = []
    @Published var activeFrontmostApp: String = "Finder"

    // Performance, Permissions & Brain Telemetry
    @Published var screenPermissionGranted: Bool = false
    @Published var accessibilityPermissionGranted: Bool = false
    @Published var pythonCoreConnected: Bool = false
    @Published var managedEngineRunning: Bool = false
    @Published var activeKeyProvider: String = "NONE"
    @Published var activeLiveModel: String = "NO API KEY"
    @Published var activeNavigatorModel: String = "STANDBY"
    @Published var activeVoiceDisplay: String = "STANDBY"
    @Published var activeMCPCount: Int = 1
    @Published var activeMCPSummary: String = "BROWSER (AUTO)"
    @Published var lastReflexLatencyMs: Int = 0
    @Published var humanOverridesCount: Int = 0
    @Published var activeBuilderTask: String = ""

    // v0.6 Live Top-Bar Command & Task Telemetry (Always-visible human clarity)
    @Published var pinnedAppName: String = ""
    @Published var lastHeardCommand: String = ""
    @Published var activeTaskTitle: String = ""
    @Published var activeTaskDetail: String = ""
    @Published var activeTaskStep: Int = 0
    @Published var activeTaskTotalSteps: Int = 0
    @Published var activeTaskStartedAt: Date? = nil
    @Published var activeTaskCount: Int = 0
    @Published var lastCompletedSummary: String = ""
    @Published var lastCompletedAt: Date = .distantPast
    @Published var isTeachRecording: Bool = false
    @Published var teachRecordedStepCount: Int = 0

    @Published var apiKeyConfigured: Bool = false
    @Published var apiKeyMaskedHint: String = ""
    @Published var bridgePort: UInt16 = 47777

    // Terminal Activity Feed
    @Published var logs: [ActivityLogEntry] = []
    @Published var logRevision: Int = 0

    private let logFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    // Action execution callback hooks
    var onUserCommandSubmitted: ((String) -> Void)?
    var onModeChanged: (() -> Void)?
    var onHUDLayoutChanged: (() -> Void)?
    var onSafetyDecision: ((String, Bool) -> Void)?
    var onEmergencyKill: (() -> Void)?

    private let isHeadlessTest = CommandLine.arguments.contains("--headless-hud")
    private var isLoadingPrefs = false

    private init() {
        loadUserPreferences()
        loadSavedVoiceFromEnv()
        if !isHeadlessTest, let hint = KeychainVault.maskedHint() {
            apiKeyConfigured = true
            apiKeyMaskedHint = hint
            let prov = KeychainVault.detectedProviderLabel()
            applyStaticCapabilityPreview(provider: prov)
        }
        log(.system, "Tandem Host booted on Apple Silicon // Zero-Idle-Burn Gate armed.")
    }

    func applyStaticCapabilityPreview(provider: String) {
        activeKeyProvider = provider
        switch provider {
        case "NONE":
            activeLiveModel = "NO API KEY"
            activeNavigatorModel = "STANDBY"
            activeVoiceDisplay = "STANDBY"
        case "GEMINI":
            activeLiveModel = "gemini-4-live"
            activeNavigatorModel = "gemini-4-hydrogen"
            activeVoiceDisplay = selectedVoice.rawValue.uppercased()
        case "OPENAI":
            activeLiveModel = "CONSOLE (OPENAI KEY)"
            activeNavigatorModel = "openai:gpt-4.1-mini"
            activeVoiceDisplay = "MACOS SYSTEM TTS"
        case "ANTHROPIC":
            activeLiveModel = "CONSOLE (ANTHROPIC KEY)"
            activeNavigatorModel = "anthropic:claude-sonnet-4-5"
            activeVoiceDisplay = "MACOS SYSTEM TTS"
        case "XAI GROK":
            activeLiveModel = "CONSOLE (XAI GROK KEY)"
            activeNavigatorModel = "xai:grok-3-mini"
            activeVoiceDisplay = "MACOS SYSTEM TTS"
        case "OPENROUTER":
            activeLiveModel = "CONSOLE (OPENROUTER KEY)"
            activeNavigatorModel = "openrouter:auto"
            activeVoiceDisplay = "MACOS SYSTEM TTS"
        case "LOCAL OLLAMA":
            activeLiveModel = "CONSOLE + M4 LOCAL"
            activeNavigatorModel = "ollama:qwen2.5vl"
            activeVoiceDisplay = "MACOS SYSTEM TTS"
        default:
            activeLiveModel = "gemini-4-live"
            activeNavigatorModel = "gemini-4-hydrogen"
            activeVoiceDisplay = selectedVoice.rawValue.uppercased()
        }
    }

    private func loadUserPreferences() {
        guard !isHeadlessTest else { return }
        isLoadingPrefs = true
        defer { isLoadingPrefs = false }
        let defaults = UserDefaults.standard
        if let fm = defaults.string(forKey: "tandem.feedbackMode"), let mode = FeedbackMode(rawValue: fm) {
            feedbackMode = mode
        }
        if let cm = defaults.string(forKey: "tandem.controlMode"), let mode = ControlMode(rawValue: cm) {
            controlMode = mode
        }
        if let mm = defaults.string(forKey: "tandem.micMode"), let mode = MicMode(rawValue: mm) {
            micMode = mode
        }
        let savedVad = defaults.float(forKey: "tandem.vadThreshold")
        if savedVad >= 0.005 && savedVad <= 0.080 {
            vadThreshold = savedVad
        }
        if let hl = defaults.string(forKey: "tandem.hudDockLayout"), let layout = HUDDockLayout(rawValue: hl) {
            hudDockLayout = layout
        }
        if defaults.object(forKey: "tandem.confirmBeforeSend") != nil {
            confirmBeforeSend = defaults.bool(forKey: "tandem.confirmBeforeSend")
        }
    }

    private func saveUserPreferences() {
        guard !isHeadlessTest && !isLoadingPrefs else { return }
        let defaults = UserDefaults.standard
        defaults.set(feedbackMode.rawValue, forKey: "tandem.feedbackMode")
        defaults.set(controlMode.rawValue, forKey: "tandem.controlMode")
        defaults.set(micMode.rawValue, forKey: "tandem.micMode")
        defaults.set(vadThreshold, forKey: "tandem.vadThreshold")
        defaults.set(hudDockLayout.rawValue, forKey: "tandem.hudDockLayout")
        defaults.set(confirmBeforeSend, forKey: "tandem.confirmBeforeSend")
    }

    func resetHUDPosition() {
        if !isHeadlessTest {
            UserDefaults.standard.removeObject(forKey: "tandem.beaconOrigin.\(hudDockLayout.rawValue)")
        }
        onHUDLayoutChanged?()
    }

    private func loadSavedVoiceFromEnv() {
        let envFile = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".tandem/.env")
        guard let content = try? String(contentsOf: envFile, encoding: .utf8) else { return }
        for line in content.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("TANDEM_VOICE_NAME=") {
                let val = String(trimmed.dropFirst("TANDEM_VOICE_NAME=".count))
                if let matched = GeminiVoice.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(val) == .orderedSame }) {
                    selectedVoice = matched
                }
            }
        }
    }

    func persistVoiceToEnv(_ voice: GeminiVoice) {
        selectedVoice = voice
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".tandem", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let envFile = dir.appendingPathComponent(".env")
        var lines: [String] = []
        if let existing = try? String(contentsOf: envFile, encoding: .utf8) {
            lines = existing.components(separatedBy: .newlines).filter { !$0.hasPrefix("TANDEM_VOICE_NAME=") && !$0.isEmpty }
        }
        lines.append("TANDEM_VOICE_NAME=\(voice.rawValue)")
        let output = lines.joined(separator: "\n") + "\n"
        try? output.write(to: envFile, atomically: true, encoding: .utf8)
        chmod(envFile.path, 0o600)
        log(.voice, "Switched AI Voice -> \(voice.label)")
        onModeChanged?()
    }

    func log(_ category: ActivityLogEntry.Category, _ message: String) {
        let entry = ActivityLogEntry(timestamp: Date(), category: category, message: message)
        logs.append(entry)
        if logs.count > 2000 {
            logs.removeFirst(logs.count - 2000)
        }
        logRevision &+= 1
        appendLogToDisk(entry)
    }

    func clearLogs() {
        logs.removeAll()
        logRevision &+= 1
    }

    func formattedTranscript() -> String {
        logs.map { item in
            "\(logFormatter.string(from: item.timestamp)) [\(item.category.rawValue)] \(item.message)"
        }.joined(separator: "\n")
    }

    private func appendLogToDisk(_ entry: ActivityLogEntry) {
        guard !isHeadlessTest else { return }
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".tandem", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("tandem.log")
        let line = "\(logFormatter.string(from: entry.timestamp)) [\(entry.category.rawValue)] \(entry.message)\n"
        guard let data = line.data(using: .utf8) else { return }
        if FileManager.default.fileExists(atPath: file.path),
           let handle = try? FileHandle(forWritingTo: file) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: file)
        }
    }

    func showSubtitle(_ text: String, speaker: String = "TANDEM", duration: TimeInterval = 5.5) {
        guard feedbackMode != .ghost || speaker == "OVERRIDE" || speaker == "SHIELD" else { return }
        activeSubtitle = text
        subtitleSpeaker = speaker
        subtitleExpiresAt = Date().addingTimeInterval(duration)
    }

    func addAnnotation(_ annotation: HUDAnnotation) {
        annotations.removeAll { $0.id == annotation.id }
        annotations.append(annotation)
    }

    func clearExpiredOverlays() {
        let now = Date()
        if !annotations.isEmpty {
            annotations.removeAll { $0.expiresAt <= now }
        }
        if let gc = ghostCursor, gc.expiresAt <= now {
            ghostCursor = nil
        }
        if !activeSubtitle.isEmpty && now >= subtitleExpiresAt {
            activeSubtitle = ""
        }
    }
}
