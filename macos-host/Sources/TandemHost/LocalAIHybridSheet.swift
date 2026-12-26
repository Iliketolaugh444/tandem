import SwiftUI
import AppKit

// MARK: - Local Apple Silicon Ollama Probe, Installer & `~/.tandem/.env` Wiring Helper

struct LocalVisionModelOption: Identifiable {
    let id: String
    let title: String
    let sizeBadge: String
    let ramRecommendation: String
    let summary: String
}

struct LocalOllamaStatusSnapshot: Sendable {
    let binaryPath: String?
    let hasHomebrew: Bool
    let daemonRunning: Bool
    let daemonVersion: String
    let installedModels: [String]
    let configuredHybridModel: String
    let macMemoryGB: Int

    var bestRecommendedModel: String {
        macMemoryGB >= 16 ? "qwen3-vl:8b-instruct" : "qwen3-vl:4b-instruct"
    }

    var isExplicitlyDisabled: Bool {
        ["off", "none", "disabled", "false", "0"].contains(configuredHybridModel.lowercased())
    }

    var activeVisionModel: String {
        if isExplicitlyDisabled {
            return ""
        }
        if !configuredHybridModel.isEmpty && installedModels.contains(configuredHybridModel) {
            return configuredHybridModel
        }
        let priority = ["qwen3-vl:8b-instruct", "qwen3-vl:4b-instruct", "qwen3-vl", "qwen2.5vl:7b", "qwen2.5vl", "gemma3", "llama3.2-vision"]
        for pref in priority {
            if let hit = installedModels.first(where: { $0.lowercased() == pref || $0.lowercased().hasPrefix(pref) }) {
                return hit
            }
        }
        return installedModels.first ?? ""
    }
}

enum LocalOllamaManager {
    static let curatedModels: [LocalVisionModelOption] = [
        LocalVisionModelOption(
            id: "qwen3-vl:8b-instruct",
            title: "Qwen3-VL 8B Instruct",
            sizeBadge: "6.2 GB",
            ramRecommendation: "Best for 16GB–24GB+ Macs",
            summary: "Top-ranked Apple Silicon GUI vision & structured JSON planner (~1.2s response on M4, leaves ~18GB free on 24GB Macs)."
        ),
        LocalVisionModelOption(
            id: "qwen3-vl:4b-instruct",
            title: "Qwen3-VL 4B Instruct",
            sizeBadge: "3.1 GB",
            ramRecommendation: "Best for 8GB–12GB Macs",
            summary: "Ultra-fast, lightweight Apple Silicon vision & JSON planner tailored for 8GB MacBook Air / Mac Mini."
        ),
        LocalVisionModelOption(
            id: "qwen2.5vl:7b",
            title: "Qwen2.5-VL 7B",
            sizeBadge: "5.5 GB",
            ramRecommendation: "16GB+ Alternative",
            summary: "Classic open-weight screen OCR & desktop grounding model (compatible with older Ollama versions)."
        )
    ]

    static func macPhysicalMemoryGB() -> Int {
        Int((ProcessInfo.processInfo.physicalMemory + 536_870_912) / 1_073_741_824)
    }

    static func findOllamaBinary() -> String? {
        let candidates = [
            "/opt/homebrew/bin/ollama",
            "/usr/local/bin/ollama",
            "/Applications/Ollama.app/Contents/Resources/ollama"
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func findBrewBinary() -> String? {
        let candidates = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func readConfiguredEnvModel() -> String {
        let envURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".tandem/.env")
        guard let txt = try? String(contentsOf: envURL, encoding: .utf8) else { return "" }
        for line in txt.components(separatedBy: .newlines) {
            let s = line.trimmingCharacters(in: .whitespaces)
            if s.hasPrefix("TANDEM_OLLAMA_MODEL=") {
                return String(s.dropFirst("TANDEM_OLLAMA_MODEL=".count)).trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
            }
        }
        return ""
    }

    static func writeConfiguredEnvModel(_ model: String) {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".tandem")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let envURL = dir.appendingPathComponent(".env")
        var lines: [String] = []
        if let existing = try? String(contentsOf: envURL, encoding: .utf8) {
            lines = existing.components(separatedBy: .newlines).filter {
                let s = $0.trimmingCharacters(in: .whitespaces)
                return !s.isEmpty && !s.hasPrefix("TANDEM_OLLAMA_MODEL=")
            }
        }
        if !model.isEmpty {
            lines.append("TANDEM_OLLAMA_MODEL=\(model)")
        }
        let body = lines.isEmpty ? "" : (lines.joined(separator: "\n") + "\n")
        try? body.write(to: envURL, atomically: true, encoding: .utf8)
        chmod(envURL.path, 0o600)
    }

    static func probeStatus() async -> LocalOllamaStatusSnapshot {
        let bin = findOllamaBinary()
        let hasBrew = (findBrewBinary() != nil)
        let memGB = macPhysicalMemoryGB()
        let envModel = readConfiguredEnvModel()

        var running = false
        var version = ""
        var models: [String] = []

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 0.65
        cfg.timeoutIntervalForResource = 0.85
        let session = URLSession(configuration: cfg)

        if let vURL = URL(string: "http://127.0.0.1:11434/api/version"),
           let (vData, vResp) = try? await session.data(from: vURL),
           (vResp as? HTTPURLResponse)?.statusCode == 200,
           let vObj = (try? JSONSerialization.jsonObject(with: vData)) as? [String: Any] {
            running = true
            version = (vObj["version"] as? String) ?? ""
        }

        if running,
           let tURL = URL(string: "http://127.0.0.1:11434/api/tags"),
           let (tData, tResp) = try? await session.data(from: tURL),
           (tResp as? HTTPURLResponse)?.statusCode == 200,
           let tObj = (try? JSONSerialization.jsonObject(with: tData)) as? [String: Any],
           let arr = tObj["models"] as? [[String: Any]] {
            models = arr.compactMap { $0["name"] as? String }
        }

        return LocalOllamaStatusSnapshot(
            binaryPath: bin,
            hasHomebrew: hasBrew,
            daemonRunning: running,
            daemonVersion: version,
            installedModels: models,
            configuredHybridModel: envModel,
            macMemoryGB: memGB
        )
    }

    /// Runs a shell script asynchronously while streaming clean non-ANSI progress lines to `onOutput`.
    static func runStreamingShell(
        script: String,
        onLine: @escaping @Sendable (String) -> Void
    ) async -> Int32 {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
                proc.arguments = ["-c", "export PATH=\"/opt/homebrew/bin:/usr/local/bin:$PATH\"; \(script)"]

                let pipe = Pipe()
                proc.standardOutput = pipe
                proc.standardError = pipe

                pipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    guard !data.isEmpty, let raw = String(data: data, encoding: .utf8) else { return }
                    let cleaned = stripANSI(raw)
                    for part in cleaned.components(separatedBy: CharacterSet(charactersIn: "\r\n")) {
                        let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            onLine(trimmed)
                        }
                    }
                }

                do {
                    try proc.run()
                    proc.waitUntilExit()
                    pipe.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(returning: proc.terminationStatus)
                } catch {
                    pipe.fileHandleForReading.readabilityHandler = nil
                    onLine("Error: \(error.localizedDescription)")
                    continuation.resume(returning: -1)
                }
            }
        }
    }

    private static func stripANSI(_ s: String) -> String {
        guard let re = try? NSRegularExpression(pattern: "\\x1B\\[[0-9;?]*[A-Za-z]") else { return s }
        let range = NSRange(s.startIndex..<s.endIndex, in: s)
        return re.stringByReplacingMatches(in: s, range: range, withTemplate: "")
    }
}

// MARK: - Interactive 1-Click `🖥️ LOCAL AI & $0 HYBRID` Setup Sheet

struct LocalAIHybridSheetView: View {
    @ObservedObject var state: AppState
    @Binding var isPresented: Bool
    var onKeyUpdated: () -> Void

    @State private var snapshot = LocalOllamaStatusSnapshot(
        binaryPath: LocalOllamaManager.findOllamaBinary(),
        hasHomebrew: LocalOllamaManager.findBrewBinary() != nil,
        daemonRunning: false,
        daemonVersion: "",
        installedModels: [],
        configuredHybridModel: LocalOllamaManager.readConfiguredEnvModel(),
        macMemoryGB: LocalOllamaManager.macPhysicalMemoryGB()
    )
    @State private var selectedModelID: String = LocalOllamaManager.macPhysicalMemoryGB() >= 16
        ? "qwen3-vl:8b-instruct"
        : "qwen3-vl:4b-instruct"
    @State private var isBusy: Bool = false
    @State private var liveProgressLine: String = "Ready — zero Terminal commands required."
    @State private var progressHistory: [String] = []

    var body: some View {
        ZStack {
            HackerTheme.voidBlack.ignoresSafeArea()

            VStack(alignment: .leading, spacing: 13) {
                // Header
                HStack(spacing: 12) {
                    Image(systemName: "cpu.fill")
                        .font(.system(size: 21, weight: .bold))
                        .foregroundStyle(HackerTheme.electricCyan)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("LOCAL APPLE SILICON AI // $0 HYBRID & OFFLINE SETUP")
                            .font(.system(size: 15.5, weight: .black, design: .monospaced))
                            .foregroundStyle(HackerTheme.neonEmerald)
                        Text("Detected Mac: \(snapshot.macMemoryGB) GB Unified Memory • Recommended: \(snapshot.bestRecommendedModel)")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(HackerTheme.electricCyan)
                    }

                    Spacer()

                    Button {
                        Task { await refreshStatus() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .bold))
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 7).fill(HackerTheme.elevatedBg))
                            .foregroundStyle(HackerTheme.electricCyan)
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)

                    Button("DONE • CLOSE") {
                        isPresented = false
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .black, design: .monospaced))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 7).fill(HackerTheme.obsidian))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(HackerTheme.textMuted.opacity(0.5), lineWidth: 1))
                    .foregroundStyle(HackerTheme.textPrimary)
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        // Why Hybrid Explainer Card
                        VStack(alignment: .leading, spacing: 6) {
                            Text("WHY USE $0 HYBRID MODE WITH A FREE-TIER API KEY?")
                                .font(.system(size: 11.5, weight: .black, design: .monospaced))
                                .foregroundStyle(HackerTheme.warningAmber)

                            Text("▸ Free Google AI Studio keys give awesome real-time hands-free voice (gemini-4-live), but quickly hit 429 quota limits on heavy visual planning.\n▸ $0 HYBRID SOLUTION: Install a free local vision model on your Mac's Apple Silicon GPU below! Keep your Free Gemini key for instant two-way voice, while Tandem automatically routes visual planning & 429 failovers to your local Mac GPU — $0 cost, zero rate limits.\n▸ 100% OFFLINE OPTION: No cloud key at all? Click 'USE 100% OFFLINE MODE' in Step 3 to auto-wire 'ollama:<model>' directly into Keychain.")
                                .font(.system(size: 11.2, design: .monospaced))
                                .foregroundStyle(HackerTheme.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .hackerCard(accent: HackerTheme.warningAmber, glow: 0.08)

                        // Step 1: Ollama Engine Card
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("STEP 1 // LOCAL OLLAMA ENGINE (127.0.0.1:11434)")
                                    .font(.system(size: 11.5, weight: .black, design: .monospaced))
                                    .foregroundStyle(HackerTheme.electricCyan)

                                Spacer()

                                let statusText: String = {
                                    if snapshot.daemonRunning {
                                        return "● RUNNING\(snapshot.daemonVersion.isEmpty ? "" : " (v\(snapshot.daemonVersion))")"
                                    }
                                    return snapshot.binaryPath != nil ? "◐ INSTALLED (STOPPED)" : "○ NOT INSTALLED"
                                }()
                                let statusColor: Color = snapshot.daemonRunning
                                    ? HackerTheme.neonEmerald
                                    : (snapshot.binaryPath != nil ? HackerTheme.warningAmber : HackerTheme.dangerCrimson)

                                Text(statusText)
                                    .font(.system(size: 10.5, weight: .black, design: .monospaced))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 3)
                                    .background(Capsule().fill(statusColor.opacity(0.18)))
                                    .foregroundStyle(statusColor)
                            }

                            HStack(spacing: 10) {
                                if snapshot.binaryPath == nil {
                                    if snapshot.hasHomebrew {
                                        Button {
                                            installOrStartOllama(viaBrewInstall: true)
                                        } label: {
                                            labelPill(icon: "arrow.down.circle.fill", text: "1-CLICK INSTALL & START OLLAMA (HOMEBREW)", color: HackerTheme.neonEmerald)
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(isBusy)
                                    }

                                    Button {
                                        if let url = URL(string: "https://ollama.com/download") {
                                            NSWorkspace.shared.open(url)
                                        }
                                    } label: {
                                        labelPill(icon: "safari.fill", text: "DOWNLOAD OLLAMA.APP (MAC INSTALLER)", color: HackerTheme.electricCyan)
                                    }
                                    .buttonStyle(.plain)
                                } else {
                                    Button {
                                        installOrStartOllama(viaBrewInstall: false)
                                    } label: {
                                        labelPill(
                                            icon: snapshot.daemonRunning ? "checkmark.circle.fill" : "play.fill",
                                            text: snapshot.daemonRunning ? "RESTART / UPDATE OLLAMA DAEMON" : "START OLLAMA ENGINE NOW",
                                            color: snapshot.daemonRunning ? HackerTheme.electricCyan : HackerTheme.neonEmerald
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(isBusy)

                                    if !snapshot.installedModels.isEmpty {
                                        Text("Installed: \(snapshot.installedModels.joined(separator: ", "))")
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(HackerTheme.textSecondary)
                                            .lineLimit(1)
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .hackerCard(accent: HackerTheme.electricCyan, glow: 0.08)

                        // Step 2: Select & 1-Click Download Apple Silicon Vision Model
                        VStack(alignment: .leading, spacing: 8) {
                            Text("STEP 2 // PICK & 1-CLICK DOWNLOAD APPLE SILICON VISION MODEL")
                                .font(.system(size: 11.5, weight: .black, design: .monospaced))
                                .foregroundStyle(HackerTheme.cyberViolet)

                            ForEach(LocalOllamaManager.curatedModels) { opt in
                                let selected = (selectedModelID == opt.id)
                                let isInstalled = snapshot.installedModels.contains(opt.id)
                                let isRecommended = (opt.id == snapshot.bestRecommendedModel)

                                Button {
                                    selectedModelID = opt.id
                                } label: {
                                    HStack(alignment: .top, spacing: 10) {
                                        Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                                            .font(.system(size: 13, weight: .bold))
                                            .foregroundStyle(selected ? HackerTheme.neonEmerald : HackerTheme.textMuted)
                                            .padding(.top, 2)

                                        VStack(alignment: .leading, spacing: 3) {
                                            HStack(spacing: 7) {
                                                Text(opt.title)
                                                    .font(.system(size: 12, weight: .black, design: .monospaced))
                                                    .foregroundStyle(HackerTheme.textPrimary)
                                                Text(opt.id)
                                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                                    .foregroundStyle(HackerTheme.electricCyan)
                                                Text(opt.sizeBadge)
                                                    .font(.system(size: 9.5, weight: .black, design: .monospaced))
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 1.5)
                                                    .background(Capsule().fill(HackerTheme.cyberViolet.opacity(0.25)))
                                                    .foregroundStyle(HackerTheme.cyberViolet)
                                                if isRecommended {
                                                    Text("RECOMMENDED FOR YOUR MAC")
                                                        .font(.system(size: 9, weight: .black, design: .monospaced))
                                                        .padding(.horizontal, 6)
                                                        .padding(.vertical, 1.5)
                                                        .background(Capsule().fill(HackerTheme.neonEmerald.opacity(0.22)))
                                                        .foregroundStyle(HackerTheme.neonEmerald)
                                                }
                                                if isInstalled {
                                                    Text("INSTALLED ✓")
                                                        .font(.system(size: 9.5, weight: .black, design: .monospaced))
                                                        .padding(.horizontal, 7)
                                                        .padding(.vertical, 1.5)
                                                        .background(Capsule().fill(HackerTheme.neonEmerald.opacity(0.28)))
                                                        .foregroundStyle(HackerTheme.neonEmerald)
                                                }
                                            }
                                            Text("\(opt.ramRecommendation) — \(opt.summary)")
                                                .font(.system(size: 10.8, design: .monospaced))
                                                .foregroundStyle(HackerTheme.textSecondary)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                        Spacer()
                                    }
                                    .padding(9)
                                    .background(RoundedRectangle(cornerRadius: 8).fill(selected ? HackerTheme.elevatedBg : HackerTheme.obsidian))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8)
                                            .strokeBorder(selected ? HackerTheme.neonEmerald : HackerTheme.cyberViolet.opacity(0.25), lineWidth: 1.2)
                                    )
                                }
                                .buttonStyle(.plain)
                            }

                            HStack(spacing: 10) {
                                let alreadyPulled = snapshot.installedModels.contains(selectedModelID)
                                Button {
                                    pullAndWireSelectedModel()
                                } label: {
                                    labelPill(
                                        icon: isBusy ? "hourglass" : (alreadyPulled ? "checkmark.seal.fill" : "arrow.down.to.line.circle.fill"),
                                        text: isBusy
                                            ? "WORKING... SEE LIVE STREAM BELOW"
                                            : (alreadyPulled ? "RE-VERIFY & SET '\(selectedModelID)' AS ACTIVE LOCAL MODEL" : "1-CLICK DOWNLOAD & AUTO-WIRE '\(selectedModelID)'"),
                                        color: HackerTheme.neonEmerald
                                    )
                                }
                                .buttonStyle(.plain)
                                .disabled(isBusy)
                            }
                            .padding(.top, 2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .hackerCard(accent: HackerTheme.cyberViolet, glow: 0.08)

                        // Step 3: 1-Click Mode Wiring ($0 Hybrid vs 100% Pure Offline)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("STEP 3 // ONE-CLICK WIRING MODE (NO MANUAL CONFIG NEEDED)")
                                .font(.system(size: 11.5, weight: .black, design: .monospaced))
                                .foregroundStyle(HackerTheme.neonEmerald)

                            let targetModel = snapshot.installedModels.contains(selectedModelID)
                                ? selectedModelID
                                : (snapshot.activeVisionModel.isEmpty ? selectedModelID : snapshot.activeVisionModel)

                            HStack(spacing: 10) {
                                Button {
                                    activateHybridMode(model: targetModel)
                                } label: {
                                    labelPill(
                                        icon: "bolt.shield.fill",
                                        text: "ENABLE $0 HYBRID (VOICE + LOCAL \(targetModel.uppercased()))",
                                        color: HackerTheme.neonEmerald
                                    )
                                }
                                .buttonStyle(.plain)
                                .disabled(isBusy)

                                Button {
                                    activatePureOfflineMode(model: targetModel)
                                } label: {
                                    labelPill(
                                        icon: "lock.laptopcomputer",
                                        text: "100% OFFLINE ('ollama:\(targetModel)')",
                                        color: HackerTheme.electricCyan
                                    )
                                }
                                .buttonStyle(.plain)
                                .disabled(isBusy)

                                if !snapshot.activeVisionModel.isEmpty || !snapshot.configuredHybridModel.isEmpty {
                                    Button {
                                        disableLocalHybridMode()
                                    } label: {
                                        labelPill(
                                            icon: "icloud.fill",
                                            text: "CLOUD ONLY (UNLINK)",
                                            color: HackerTheme.textSecondary
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(isBusy)
                                }
                            }

                            Text("• $0 Hybrid Mode keeps your Free Gemini key ('AIza...') in Keychain for Always-Listening Voice while auto-wiring local '\(targetModel)' for $0 rate-limit-free planning.\n• 100% Offline Mode writes 'ollama:\(targetModel)' into Keychain so zero cloud requests are ever made (use TANDEM> or ⌘⇧Space + macOS voice).")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(HackerTheme.textMuted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .hackerCard(accent: HackerTheme.neonEmerald, glow: 0.08)

                        // Live Installer / Pull Progress Console
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text("LIVE SETUP TELEMETRY:")
                                    .font(.system(size: 10, weight: .black, design: .monospaced))
                                    .foregroundStyle(HackerTheme.electricCyan)
                                Text(liveProgressLine)
                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(HackerTheme.neonEmerald)
                                    .lineLimit(1)
                            }
                            if !progressHistory.isEmpty {
                                Text(progressHistory.suffix(4).joined(separator: "\n"))
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(HackerTheme.textSecondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 8).fill(HackerTheme.obsidian))
                    }
                    .padding(2)
                }
            }
            .padding(20)
        }
        .frame(width: 850, height: 630)
        .onAppear {
            Task { await refreshStatus() }
        }
    }

    private func labelPill(icon: String, text: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
            Text(text)
                .font(.system(size: 10.5, weight: .black, design: .monospaced))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 7).fill(color.opacity(0.22)))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(color, lineWidth: 1.2))
        .foregroundStyle(color)
    }

    @MainActor
    private func appendProgress(_ line: String) {
        liveProgressLine = line
        if progressHistory.last != line {
            progressHistory.append(line)
            if progressHistory.count > 40 {
                progressHistory.removeFirst(progressHistory.count - 40)
            }
        }
    }

    @MainActor
    private func refreshStatus() async {
        let snap = await LocalOllamaManager.probeStatus()
        snapshot = snap
        if !snap.activeVisionModel.isEmpty {
            selectedModelID = snap.activeVisionModel
        }
    }

    private func installOrStartOllama(viaBrewInstall: Bool) {
        isBusy = true
        progressHistory.removeAll()
        let cmd: String
        if viaBrewInstall {
            cmd = "echo 'Installing Ollama via Homebrew...'; brew install ollama && (brew services start ollama || true); sleep 1.5; if ! curl -s http://127.0.0.1:11434/api/version >/dev/null; then nohup ollama serve >/tmp/ollama_serve.log 2>&1 & sleep 1.5; fi; curl -s http://127.0.0.1:11434/api/version"
        } else {
            cmd = "echo 'Starting / checking local Ollama daemon...'; (brew upgrade ollama >/dev/null 2>&1 || true); (brew services restart ollama >/dev/null 2>&1 || true); sleep 1.2; if ! curl -s http://127.0.0.1:11434/api/version >/dev/null; then nohup ollama serve >/tmp/ollama_serve.log 2>&1 & sleep 1.5; fi; curl -s http://127.0.0.1:11434/api/version"
        }

        Task {
            let rc = await LocalOllamaManager.runStreamingShell(script: cmd) { ln in
                Task { @MainActor in appendProgress(ln) }
            }
            await refreshStatus()
            await MainActor.run {
                isBusy = false
                appendProgress(rc == 0 && snapshot.daemonRunning ? "✓ Ollama daemon running on 127.0.0.1:11434!" : "Finished (status \(rc)) — check Step 1 status badge.")
            }
        }
    }

    private func pullAndWireSelectedModel() {
        let model = selectedModelID
        isBusy = true
        progressHistory.removeAll()
        let cmd = """
        if ! command -v ollama >/dev/null 2>&1 && [ ! -x /Applications/Ollama.app/Contents/Resources/ollama ]; then
          if command -v brew >/dev/null 2>&1; then
            echo "Installing Ollama via Homebrew first..."
            brew install ollama
          else
            echo "Ollama is not installed yet — click 'DOWNLOAD OLLAMA.APP' in Step 1 first."
            exit 1
          fi
        fi
        OLLAMA_BIN="$(command -v ollama || echo /Applications/Ollama.app/Contents/Resources/ollama)"
        if ! curl -s http://127.0.0.1:11434/api/version >/dev/null 2>&1; then
          echo "Starting local Ollama server..."
          (brew services start ollama >/dev/null 2>&1 || nohup "$OLLAMA_BIN" serve >/tmp/ollama_serve.log 2>&1 &)
          sleep 1.8
        fi
        echo "Downloading \(model) to local Apple Silicon storage..."
        if ! "$OLLAMA_BIN" pull "\(model)"; then
          if command -v brew >/dev/null 2>&1; then
            echo "Updating Ollama for latest model format & retrying..."
            brew upgrade ollama || true
            pkill -f "ollama serve" 2>/dev/null || true
            (brew services restart ollama >/dev/null 2>&1 || nohup "$OLLAMA_BIN" serve >/tmp/ollama_serve.log 2>&1 &)
            sleep 1.8
            "$OLLAMA_BIN" pull "\(model)"
          else
            exit 1
          fi
        fi
        echo "✓ Model \(model) downloaded & verified!"
        """

        Task {
            let rc = await LocalOllamaManager.runStreamingShell(script: cmd) { ln in
                Task { @MainActor in appendProgress(ln) }
            }
            await refreshStatus()
            await MainActor.run {
                isBusy = false
                if rc == 0 {
                    LocalOllamaManager.writeConfiguredEnvModel(model)
                    state.log(.system, "Local Apple Silicon model '\(model)' wired into ~/.tandem/.env — restarting Neural Engine...")
                    appendProgress("✓ Auto-wired '\(model)' & restarted Tandem Neural Engine!")
                    onKeyUpdated()
                    CoreProcessManager.shared.restartEngine()
                } else {
                    appendProgress("Model pull exited with code \(rc). Check network or Ollama version.")
                }
            }
        }
    }

    private func activateHybridMode(model: String) {
        LocalOllamaManager.writeConfiguredEnvModel(model)
        let currentProv = KeychainVault.detectedProviderLabel()
        if currentProv == "LOCAL OLLAMA" || currentProv == "NONE" {
            appendProgress("Pinned local brain '\(model)'. Now paste a free Google AI Studio 'AIza...' key in the main SAVE KEY bar for live voice!")
            state.log(.system, "Hybrid brain pinned to '\(model)' — paste a free Gemini 'AIza...' key in SAVE KEY for two-way live voice.")
        } else {
            appendProgress("✓ $0 Hybrid Mode active: \(currentProv) Voice + Local M4 (\(model)) Brain! Restarting engine...")
            state.log(.system, "Activated $0 Hybrid Mode (\(currentProv) + Local '\(model)') — restarting engine...")
            CoreProcessManager.shared.restartEngine()
        }
        onKeyUpdated()
        Task { await refreshStatus() }
    }

    private func activatePureOfflineMode(model: String) {
        let keyStr = "ollama:\(model)"
        guard KeychainVault.saveAPIKey(keyStr) else {
            appendProgress("Failed to write '\(keyStr)' to macOS Keychain.")
            return
        }
        LocalOllamaManager.writeConfiguredEnvModel(model)
        onKeyUpdated()
        state.log(.system, "Switched to 100% Pure Offline Local Mode ('\(keyStr)') — restarting engine...")
        appendProgress("✓ Switched to 100% Offline Local Mode ('\(keyStr)')!")
        CoreProcessManager.shared.restartEngine()
        Task { await refreshStatus() }
    }

    private func disableLocalHybridMode() {
        LocalOllamaManager.writeConfiguredEnvModel("off")
        onKeyUpdated()
        state.log(.system, "Disabled Local Ollama Hybrid Co-Brain (Cloud-Only Mode) — restarting engine...")
        appendProgress("✓ Switched to Cloud-Only Mode (TANDEM_OLLAMA_MODEL=off).")
        CoreProcessManager.shared.restartEngine()
        Task { await refreshStatus() }
    }
}
