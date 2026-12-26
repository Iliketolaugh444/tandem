import SwiftUI
import AppKit

// MARK: - Data Models for `~/.tandem/skills.json` GUI Vault

struct SavedSkillHistoryItem: Identifiable {
    var id: Int { version }
    let version: Int
    let displayTitle: String
    let date: String
    let description: String
    let stepCount: Int
    let stepsSummary: [String]
    let rawSteps: [[String: Any]]
}

struct SavedSkillRecord: Identifiable {
    let key: String
    var id: String { key }
    let name: String
    let displayTitle: String
    let description: String
    let version: Int
    let updatedDate: String
    let approved: Bool
    let stepCount: Int
    let stepsSummary: [String]
    let history: [SavedSkillHistoryItem]
}

enum SkillsFileStore {
    static var vaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".tandem/skills.json")
    }

    static func summarizeStep(_ step: [String: Any], index: Int) -> String {
        let op = (step["op"] as? String ?? "step").uppercased()
        if let lbl = step["label"] as? String, !lbl.isEmpty {
            return "\(index). [\(op)] \(lbl)"
        }
        if let target = step["target_text"] as? String, !target.isEmpty {
            let app = (step["app_name"] as? String) ?? ""
            return "\(index). [\(op)] '\(target)'\(app.isEmpty ? "" : " in \(app)")"
        }
        if let app = (step["app_name"] as? String) ?? (step["name"] as? String), !app.isEmpty {
            return "\(index). [\(op)] \(app)"
        }
        if let url = step["url"] as? String, !url.isEmpty {
            return "\(index). [\(op)] \(url)"
        }
        return "\(index). [\(op)]"
    }

    static func loadSkills() -> [SavedSkillRecord] {
        guard let data = try? Data(contentsOf: vaultURL),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: [String: Any]] else {
            return []
        }
        var items: [SavedSkillRecord] = []
        for (k, dict) in root {
            let baseName = (dict["name"] as? String) ?? k
            let ver = (dict["version"] as? Int) ?? 1
            let upd = (dict["updated_date"] as? String) ?? ""
            let disp = (dict["display_title"] as? String) ?? "\(baseName) V\(ver)\(upd.isEmpty ? "" : " (\(upd.prefix(10)))")"
            let desc = (dict["description"] as? String) ?? ""
            let approved = (dict["approved"] as? Bool) ?? true
            let steps = (dict["steps"] as? [[String: Any]]) ?? []
            let stepLines = steps.enumerated().map { summarizeStep($0.element, index: $0.offset + 1) }

            let rawHist = (dict["history"] as? [[String: Any]]) ?? []
            let histItems: [SavedSkillHistoryItem] = rawHist.map { h in
                let hv = (h["version"] as? Int) ?? 1
                let hSteps = (h["steps"] as? [[String: Any]]) ?? []
                return SavedSkillHistoryItem(
                    version: hv,
                    displayTitle: (h["display_title"] as? String) ?? "\(baseName) V\(hv)",
                    date: (h["date"] as? String) ?? "",
                    description: (h["description"] as? String) ?? "",
                    stepCount: (h["step_count"] as? Int) ?? hSteps.count,
                    stepsSummary: hSteps.enumerated().map { summarizeStep($0.element, index: $0.offset + 1) },
                    rawSteps: hSteps
                )
            }.sorted { $0.version > $1.version }

            items.append(
                SavedSkillRecord(
                    key: k,
                    name: baseName,
                    displayTitle: disp,
                    description: desc,
                    version: ver,
                    updatedDate: upd,
                    approved: approved,
                    stepCount: steps.count,
                    stepsSummary: stepLines,
                    history: histItems
                )
            )
        }
        return items.sorted {
            if $0.approved != $1.approved { return !$0.approved } // Surface pending-approval taught skills at the top!
            return $0.updatedDate > $1.updatedDate
        }
    }

    static func approveSkill(key: String) {
        guard let data = try? Data(contentsOf: vaultURL),
              var root = (try? JSONSerialization.jsonObject(with: data)) as? [String: [String: Any]],
              var entry = root[key] else { return }
        entry["approved"] = true
        root[key] = entry
        saveRoot(root)
    }

    static func restoreVersion(key: String, historyItem: SavedSkillHistoryItem) {
        guard let data = try? Data(contentsOf: vaultURL),
              var root = (try? JSONSerialization.jsonObject(with: data)) as? [String: [String: Any]],
              var entry = root[key] else { return }
        entry["version"] = historyItem.version
        entry["display_title"] = historyItem.displayTitle
        entry["description"] = historyItem.description
        entry["updated_date"] = historyItem.date
        entry["steps"] = historyItem.rawSteps
        root[key] = entry
        saveRoot(root)
    }

    static func deleteSkill(key: String) {
        guard let data = try? Data(contentsOf: vaultURL),
              var root = (try? JSONSerialization.jsonObject(with: data)) as? [String: [String: Any]] else { return }
        root.removeValue(forKey: key)
        saveRoot(root)
    }

    private static func saveRoot(_ root: [String: [String: Any]]) {
        if let out = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) {
            try? out.write(to: vaultURL, options: .atomic)
            chmod(vaultURL.path, 0o600)
        }
    }
}

// MARK: - 1. Interactive `⚡ SKILLS` Vault Sheet (Replay, Approve, Upgrade V1->V2->V3 & Dated History)

struct SkillsVaultSheetView: View {
    @ObservedObject var state: AppState
    @Binding var isPresented: Bool
    var onDispatchCommand: (String) -> Void

    @State private var skills: [SavedSkillRecord] = []
    @State private var expandedHistoryKeys: Set<String> = []
    @State private var upgradingKey: String? = nil
    @State private var upgradePromptText: String = ""

    var body: some View {
        ZStack {
            HackerTheme.voidBlack.ignoresSafeArea()

            VStack(alignment: .leading, spacing: 14) {
                // Header
                HStack(spacing: 12) {
                    Image(systemName: "bolt.badge.clock.fill")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(HackerTheme.neonEmerald)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("TANDEM SKILLS VAULT // VERSIONED WORKFLOWS")
                            .font(.system(size: 16, weight: .black, design: .monospaced))
                            .foregroundStyle(HackerTheme.neonEmerald)
                        Text("Stored locally in ~/.tandem/skills.json • Replay, Approve, or Upgrade (V1 → V2 → V3 + Date History)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(HackerTheme.textSecondary)
                    }

                    Spacer()

                    Button {
                        state.cursorSpeed = .teach
                        WorkflowRecorder.shared.startRecording(clearExisting: true)
                        state.log(.system, "TEACH & LEARN armed from Skills Vault — perform or speak steps, then tell Tandem 'Save this workflow as <Name>'.")
                        isPresented = false
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "record.circle.fill")
                            Text("TEACH NEW SKILL")
                                .font(.system(size: 11, weight: .heavy, design: .monospaced))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 7).fill(HackerTheme.cyberViolet.opacity(0.24)))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(HackerTheme.cyberViolet, lineWidth: 1.2))
                        .foregroundStyle(HackerTheme.textPrimary)
                    }
                    .buttonStyle(.plain)

                    Button {
                        refresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .bold))
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 7).fill(HackerTheme.elevatedBg))
                            .foregroundStyle(HackerTheme.electricCyan)
                    }
                    .buttonStyle(.plain)

                    Button("CLOSE") {
                        isPresented = false
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .heavy, design: .monospaced))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 7).fill(HackerTheme.obsidian))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(HackerTheme.textMuted.opacity(0.5), lineWidth: 1))
                    .foregroundStyle(HackerTheme.textPrimary)
                }

                Divider().background(HackerTheme.cyberViolet.opacity(0.35))

                if skills.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "sparkles.rectangle.stack.fill")
                            .font(.system(size: 34))
                            .foregroundStyle(HackerTheme.cyberViolet)
                        Text("NO SAVED WORKFLOW SKILLS YET")
                            .font(.system(size: 14, weight: .heavy, design: .monospaced))
                            .foregroundStyle(HackerTheme.textPrimary)
                        Text("Click 'TEACH NEW SKILL' above (or switch SPEED to TEACH in the Control Deck), perform or speak a multi-step workflow, and tell Tandem:\n\"Save what we just taught as Morning X Scout.\"")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(HackerTheme.textSecondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 560)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(RoundedRectangle(cornerRadius: 10).fill(HackerTheme.obsidian))
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(skills) { sk in
                                skillCard(sk)
                            }
                        }
                        .padding(4)
                    }
                }
            }
            .padding(20)
        }
        .frame(width: 780, height: 560)
        .onAppear {
            refresh()
        }
    }

    private func refresh() {
        skills = SkillsFileStore.loadSkills()
    }

    @ViewBuilder
    private func skillCard(_ sk: SavedSkillRecord) -> some View {
        let isExpanded = expandedHistoryKeys.contains(sk.key)
        let isUpgrading = (upgradingKey == sk.key)

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(sk.displayTitle)
                    .font(.system(size: 13.5, weight: .black, design: .monospaced))
                    .foregroundStyle(HackerTheme.neonEmerald)

                Text("V\(sk.version)")
                    .font(.system(size: 10, weight: .black, design: .monospaced))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(HackerTheme.cyberViolet.opacity(0.25)))
                    .foregroundStyle(HackerTheme.cyberViolet)

                Text(sk.approved ? "APPROVED ✓" : "PENDING APPROVAL")
                    .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill((sk.approved ? HackerTheme.neonEmerald : HackerTheme.warningAmber).opacity(0.2)))
                    .foregroundStyle(sk.approved ? HackerTheme.neonEmerald : HackerTheme.warningAmber)

                Text("\(sk.stepCount) STEPS")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(HackerTheme.electricCyan)

                if !sk.updatedDate.isEmpty {
                    Text("• \(sk.updatedDate)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(HackerTheme.textMuted)
                }

                Spacer()

                // Action Buttons: Approve, Replay, Upgrade (+V), History, Delete
                if !sk.approved {
                    Button {
                        SkillsFileStore.approveSkill(key: sk.key)
                        state.log(.system, "Approved custom workflow skill '\(sk.displayTitle)'.")
                        refresh()
                    } label: {
                        Text("✓ APPROVE")
                            .font(.system(size: 10, weight: .black, design: .monospaced))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 6).fill(HackerTheme.warningAmber.opacity(0.26)))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(HackerTheme.warningAmber, lineWidth: 1.1))
                            .foregroundStyle(HackerTheme.warningAmber)
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    isPresented = false
                    let cmd = state.activeKeyProvider == "GEMINI"
                        ? "Run my saved custom skill named '\(sk.name)'."
                        : "run skill: \(sk.name)"
                    onDispatchCommand(cmd)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "play.fill")
                        Text("REPLAY")
                    }
                    .font(.system(size: 10, weight: .black, design: .monospaced))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 6).fill(HackerTheme.neonEmerald.opacity(0.24)))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(HackerTheme.neonEmerald, lineWidth: 1.2))
                    .foregroundStyle(HackerTheme.neonEmerald)
                }
                .buttonStyle(.plain)

                Button {
                    upgradingKey = isUpgrading ? nil : sk.key
                    upgradePromptText = ""
                } label: {
                    Text("⬆ UPGRADE (V\(sk.version + 1))")
                        .font(.system(size: 10, weight: .heavy, design: .monospaced))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 6).fill(HackerTheme.cyberViolet.opacity(0.22)))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(HackerTheme.cyberViolet.opacity(0.75), lineWidth: 1))
                        .foregroundStyle(HackerTheme.textPrimary)
                }
                .buttonStyle(.plain)

                Button {
                    if isExpanded { expandedHistoryKeys.remove(sk.key) } else { expandedHistoryKeys.insert(sk.key) }
                } label: {
                    Text("HISTORY (\(max(1, sk.history.count)))")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 6).fill(HackerTheme.elevatedBg))
                        .foregroundStyle(HackerTheme.electricCyan)
                }
                .buttonStyle(.plain)

                Button {
                    SkillsFileStore.deleteSkill(key: sk.key)
                    refresh()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11, weight: .bold))
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(HackerTheme.obsidian))
                        .foregroundStyle(HackerTheme.dangerCrimson)
                }
                .buttonStyle(.plain)
            }

            if !sk.description.isEmpty {
                Text(sk.description)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(HackerTheme.textSecondary)
            }

            if !sk.stepsSummary.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(sk.stepsSummary.prefix(6), id: \.self) { line in
                        Text(line)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(HackerTheme.textPrimary.opacity(0.9))
                    }
                    if sk.stepsSummary.count > 6 {
                        Text("+ \(sk.stepsSummary.count - 6) more step(s)...")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(HackerTheme.textMuted)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 7).fill(HackerTheme.obsidian))
            }

            // Inline Upgrade Composer (`V1 -> V2 -> V3`)
            if isUpgrading {
                VStack(alignment: .leading, spacing: 8) {
                    Text("UPGRADE '\(sk.name)' TO V\(sk.version + 1) (KEEPS V\(sk.version) IN DATED HISTORY):")
                        .font(.system(size: 10.5, weight: .heavy, design: .monospaced))
                        .foregroundStyle(HackerTheme.cyberViolet)

                    HStack(spacing: 8) {
                        TextField("Describe new steps to append (e.g. 'Also open Notes and paste the link')...", text: $upgradePromptText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(HackerTheme.textPrimary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 6).fill(HackerTheme.voidBlack))

                        Button("BUILD V\(sk.version + 1)") {
                            let note = upgradePromptText.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !note.isEmpty else { return }
                            isPresented = false
                            onDispatchCommand("Upgrade and extend my saved custom skill '\(sk.name)' by adding these steps: \(note)")
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5, weight: .black, design: .monospaced))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(HackerTheme.neonEmerald.opacity(0.25)))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(HackerTheme.neonEmerald, lineWidth: 1.1))
                        .foregroundStyle(HackerTheme.neonEmerald)

                        Button("RECORD IN TEACH MODE") {
                            state.cursorSpeed = .teach
                            WorkflowRecorder.shared.startRecording(clearExisting: true)
                            state.log(.system, "Recording V\(sk.version + 1) upgrade for '\(sk.name)' — perform steps, then say \"Extend skill \(sk.name) with what we recorded\".")
                            isPresented = false
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10, weight: .heavy, design: .monospaced))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(HackerTheme.cyberViolet.opacity(0.25)))
                        .foregroundStyle(HackerTheme.textPrimary)
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(HackerTheme.elevatedBg))
            }

            // Expandable Dated Version History (`V1`, `V2`, `V3` + Rollback)
            if isExpanded && !sk.history.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("CHRONOLOGICAL VERSION HISTORY:")
                        .font(.system(size: 10, weight: .heavy, design: .monospaced))
                        .foregroundStyle(HackerTheme.electricCyan)

                    ForEach(sk.history) { h in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(h.displayTitle) • \(h.date) • \(h.stepCount) step(s)")
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .foregroundStyle(h.version == sk.version ? HackerTheme.neonEmerald : HackerTheme.textPrimary)
                                if !h.description.isEmpty {
                                    Text(h.description)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(HackerTheme.textMuted)
                                }
                            }
                            Spacer()
                            if h.version != sk.version {
                                Button("RESTORE V\(h.version)") {
                                    SkillsFileStore.restoreVersion(key: sk.key, historyItem: h)
                                    state.log(.system, "Rolled '\(sk.name)' back to \(h.displayTitle).")
                                    refresh()
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(RoundedRectangle(cornerRadius: 5).fill(HackerTheme.obsidian))
                                .foregroundStyle(HackerTheme.electricCyan)
                            } else {
                                Text("CURRENT")
                                    .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                                    .foregroundStyle(HackerTheme.neonEmerald)
                            }
                        }
                        .padding(7)
                        .background(RoundedRectangle(cornerRadius: 6).fill(HackerTheme.voidBlack.opacity(0.75)))
                    }
                }
                .padding(9)
                .background(RoundedRectangle(cornerRadius: 8).fill(HackerTheme.obsidian))
            }
        }
        .hackerCard(accent: sk.approved ? HackerTheme.neonEmerald : HackerTheme.warningAmber, glow: 0.08)
    }
}

// MARK: - 2. Built-In High-Level `📖 READ ME` Interactive Guide Modal

struct ReadMeGuideSheetView: View {
    @Binding var isPresented: Bool
    @State private var selectedTab: Int = 0

    private let tabs = [
        "1. OVERVIEW & HUD",
        "2. MODES & DRAFT GATE",
        "3. API KEYS & $0 HYBRID",
        "4. BRAIN, MCP & STUDIO",
        "5. FEEDBACK & IDEAS"
    ]

    var body: some View {
        ZStack {
            HackerTheme.voidBlack.ignoresSafeArea()

            VStack(alignment: .leading, spacing: 14) {
                // Header
                HStack {
                    Image(systemName: "book.pages.fill")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(HackerTheme.electricCyan)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("TANDEM OPERATOR GUIDE // HIGH-LEVEL READ ME")
                            .font(.system(size: 16, weight: .black, design: .monospaced))
                            .foregroundStyle(HackerTheme.neonEmerald)
                        Text("Everything you need to operate Tandem 100% hands-free on macOS Apple Silicon")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(HackerTheme.textSecondary)
                    }
                    Spacer()
                    Button("GOT IT • CLOSE") {
                        isPresented = false
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .black, design: .monospaced))
                    .padding(.horizontal, 13)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 7).fill(HackerTheme.neonEmerald.opacity(0.24)))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(HackerTheme.neonEmerald, lineWidth: 1.2))
                    .foregroundStyle(HackerTheme.neonEmerald)
                }

                // Tab Picker
                HStack(spacing: 8) {
                    ForEach(0..<tabs.count, id: \.self) { idx in
                        let active = (selectedTab == idx)
                        Button {
                            selectedTab = idx
                        } label: {
                            Text(tabs[idx])
                                .font(.system(size: 10.5, weight: .heavy, design: .monospaced))
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity)
                                .background(RoundedRectangle(cornerRadius: 7).fill(active ? HackerTheme.elevatedBg : HackerTheme.obsidian))
                                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(active ? HackerTheme.electricCyan : Color.clear, lineWidth: 1.2))
                                .foregroundStyle(active ? HackerTheme.electricCyan : HackerTheme.textSecondary)
                        }
                        .buttonStyle(.plain)
                    }
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if selectedTab == 0 {
                            guideSection(
                                title: "WHAT TANDEM IS & ZERO-IDLE-BURN ARCHITECTURE",
                                accent: HackerTheme.neonEmerald,
                                bullets: [
                                    "Tandem is your hands-free voice, live-screen vision, and computer-use co-pilot for macOS. It sees your display via Apple's ScreenCaptureKit + M4 Vision OCR + Accessibility and clicks, searches, scrolls, tiles windows, and drives apps like a human power-user.",
                                    "ZERO IDLE QUOTA BURN: When you aren't talking for 60 seconds, Tandem automatically parks to 0 tokens/min. Your Mac's Apple Silicon chip listens locally offline with a 2-second pre-speech buffer, waking the stream the moment you speak.",
                                    "1-CLICK $0 HYBRID LOCAL AI: Only have a Free-Tier Gemini key (which hits 429 limits on heavy tasks) or no paid key at all? Click 'FREE LOCAL AI ($0 HYBRID)' right next to SAVE KEY in the main window to 1-click install a local Apple Silicon vision brain (Qwen3-VL) with zero Terminal commands!",
                                    "DRAGGABLE COMMAND BAR + LEFT/RIGHT COLUMN VIEWS (◧ | ▬ | ◨): Drag the 2-row Top Command Bar anywhere on your monitor without stealing focus, or click ◧ Left, ▬ Top, or ◨ Right inside the bar to dock it vertically."
                                ]
                            )
                            guideSection(
                                title: "ONE-TIME MACOS PERMISSIONS & SAFETY SHIELD",
                                accent: HackerTheme.cyberViolet,
                                bullets: [
                                    "SCREEN CAPTURE: Lets Tandem see your live desktop frames (unchanged frames are skipped automatically via 32x32 perceptual pixel-diff to save tokens).",
                                    "ACCESSIBILITY: Lets Tandem click exact button hitboxes in <35ms, distinguish all 5 macOS window states (Visible, Minimized in Dock, Hidden ⌘H, Running with 0 Windows, or Closed), read menu bars, and verify pasted text.",
                                    "HIGH-RISK SAFETY SHIELD: Destructive shell commands, app uninstalls, file deletions, and checkout/purchase actions automatically pause behind a crimson confirmation banner ([↵ RETURN] Authorize / [⎋ ESC] Abort).",
                                    "START / STOP ENGINE: Everything runs right from the green START ENGINE button — zero Terminal commands required.",
                                    "TERMS OF USE & DISCLAIMER: Tandem is provided strictly 'AS IS'. By using Tandem, you agree that you assume sole responsibility for all commands, automations, and outcomes on your system and accounts; the creator and contributors are not responsible or liable for how you use this software or any resulting damages."
                                ]
                            )
                        } else if selectedTab == 1 {
                            guideSection(
                                title: "3 FEEDBACK MODES (⌘⇧M) — FOR ANY ENVIRONMENT",
                                accent: HackerTheme.neonEmerald,
                                bullets: [
                                    "1. CO-PILOT: Tandem talks back out loud (choose from 8 HD voices in the VOICE menu) and draws glowing HUD target highlights.",
                                    "2. QUIET HUD: Mutes spoken voice and replies via clean bottom-screen subtitles — ideal for late-night or quiet rooms.",
                                    "3. GHOST STEALTH: Shrinks the top HUD to a tiny 8px dot and emits zero spoken or text chatter while silently executing your voice commands."
                                ]
                            )
                            guideSection(
                                title: "SPLIT CONTROL VS. FULL TAKEOVER (⌘⇧K) & KILL-SWITCH (⎋⎋)",
                                accent: HackerTheme.cyberViolet,
                                bullets: [
                                    "SPLIT CONTROL: Sends Accessibility presses and background PID keystrokes without stealing your physical mouse cursor.",
                                    "FULL TAKEOVER: Drives your mouse and keyboard smoothly for 100% hands-free operation across web browsers, 3D viewports, and native apps.",
                                    "INSTANT HUMAN OVERRIDE: Double-tap ESC (⎋⎋) or move your physical mouse intentionally at any time to halt Tandem in <10ms."
                                ]
                            )
                            guideSection(
                                title: "DRAFT-BEFORE-SEND TEXT GATE + STICKY APP LOCK & SKYSHOT (⌘⇧S)",
                                accent: HackerTheme.electricCyan,
                                bullets: [
                                    "✍️ DRAFT-BEFORE-SEND (ASK FIRST): When replying to bots, chats, or social posts (e.g. Grokbot, Antigravity, X), Tandem types your draft visibly into the box and asks 'Looks good to send, or want to add anything?' so pausing to think never sends a half-finished message — while clicks, scrolling, and navigation stay 100% instant! Toggle anytime via 'DRAFT: ASK FIRST' or say 'Go ahead and send it'.",
                                    "STICKY WORKING-APP LOCK: Once you open or tile an app (e.g. Google Chrome 50/50 split-screen), Tandem locks onto that window so searches, clicks, and scrolls never wander into neighbor windows until you say 'Switch to <Other App>'.",
                                    "SKYSHOT (⌘⇧S): Hover over anything on screen and press ⌘⇧S to lock that exact UI element and highlighted text for your next voice question."
                                ]
                            )
                        } else if selectedTab == 2 {
                            guideSection(
                                title: "⚡ 1-CLICK $0 HYBRID SETUP (FREE GEMINI VOICE + LOCAL APPLE SILICON BRAIN)",
                                accent: HackerTheme.warningAmber,
                                bullets: [
                                    "WHY HYBRID? Free Google AI Studio keys ('AIza...') give awesome full-duplex voice ('gemini-4-live'), but quickly hit 429 rate-limit blocks on heavy multi-step planning.",
                                    "1-CLICK GUI WIRING (NO TERMINAL REQUIRED!): Click the 'FREE LOCAL AI ($0 HYBRID)' / 'LOCAL AI' button right next to SAVE KEY at the top of Tandem! Tandem detects your Mac's Unified Memory (recommending 'qwen3-vl:8b-instruct' for 16GB–24GB+ Macs or 'qwen3-vl:4b-instruct' for 8GB Macs), installs/starts Ollama if needed, downloads the vision model with live GUI progress, and auto-wires it!",
                                    "HOW IT RUNS: Keep your Free Gemini key in SAVE KEY for instant two-way voice, while your Mac's M1–M4 GPU automatically handles $0 rate-limit-free visual planning & 429 failover ('NAV: gemini-4-helium + M4(qwen3-vl:8b-instruct)').",
                                    "100% PURE OFFLINE OR CLOUD-ONLY TOGGLE: Click '100% OFFLINE' inside the Local AI window (writes 'ollama:qwen3-vl:8b-instruct' to Keychain) for zero cloud usage, or click 'CLOUD ONLY (UNLINK)' anytime if you switch to a paid cloud key."
                                ]
                            )
                            guideSection(
                                title: "AES-256 KEYCHAIN SECURITY & OTHER CLOUD KEYS (OPENAI, CLAUDE, GROK)",
                                accent: HackerTheme.electricCyan,
                                bullets: [
                                    "AES-256 KEYCHAIN VAULT: Clicking SAVE KEY encrypts your key inside your macOS Login Keychain ('dev.openskydive.tandem') and scrubs plaintext keys from config files.",
                                    "PAID GEMINI KEY ('AIza...'): Unlocks frontier 'gemini-4-carbon' & 'gemini-4-neon' cloud planners with high rate limits alongside live voice.",
                                    "OPENAI ('sk-...'), ANTHROPIC CLAUDE ('sk-ant-...'), XAI GROK ('xai-...'), OR OPENROUTER ('sk-or-...'): Tandem switches the top bar to 'LIVE: CONSOLE (<PROVIDER> KEY) • NAV: <provider>:<model> • VOICE: MACOS SYSTEM TTS'."
                                ]
                            )
                        } else if selectedTab == 3 {
                            guideSection(
                                title: "100% LOCAL MEMORY, OBSIDIAN SECOND-BRAIN & 🎬 STUDIO CO-DIRECTOR",
                                accent: HackerTheme.electricCyan,
                                bullets: [
                                    "100% LOCAL PERSISTENT MEMORY (~/.tandem/memory.json): Facts, brand lore, and preferences you teach Tandem persist locally on your Mac across ALL past and future discussions — never uploaded to third-party memory clouds. Click 🧠 BRAIN+VAULT anytime to inspect or edit memories.",
                                    "NATIVE OBSIDIAN VAULT LINK: Tandem auto-discovers your active local Obsidian vault on Apple Silicon so it understands your characters, scripts, and project notes when brainstorming, overcoming writer's block, or writing beat-sheets straight into your vault's '00 Inbox/'.",
                                    "🎬 CREATIVE STUDIO CO-DIRECTOR: Stuck on a video, skit, or 3D scene? Ask Tandem to brainstorm with you (or launch from 🧠 BRAIN+VAULT) — Tandem pulls your Obsidian lore, projects a glowing 3-Card Holographic 'ACT I → ACT II → ACT III' Storyboard HUD on screen, pitches a Blender 3D set blueprint, and saves the Markdown beat-sheet to Obsidian!"
                                ]
                            )
                            guideSection(
                                title: "DEEP APP MCPs (BLENDER BPY + SDEF), SKILLS VAULT & AI HANDOFFS",
                                accent: HackerTheme.cyberViolet,
                                bullets: [
                                    "DEFAULT-ON BROWSER MCP & DEEP CUSTOM APP MCPs (🔌 MCP BUTTON): Browser MCP is ALWAYS ON by default for Chrome, Safari, Edge, Comet, Brave, and Arc. Custom App MCPs go beyond UI clicks — Blender MCP injects a live 'bpy' 3D Python port (127.0.0.1:47788) for 1-call 3D procedural builds & EEVEE renders, DaVinci Resolve bridges its Python Scripting API, and scriptable Mac apps auto-introspect their native '.sdef' AppleEvent dictionary!",
                                    "TEACH & VERSIONED SKILLS (⚡ SKILLS BUTTON): Switch SPEED to TEACH to record workflows, then approve, replay, or upgrade them ('Name V1' → 'V2' → 'V3') with dated rollback history.",
                                    "VERIFIED CROSS-AI HANDOFF & SURGICAL VOICE EDITS: Hand off prompts to Antigravity or Grokbot sub-agents with AX readback verification, and tweak live text fields in <120ms by voice."
                                ]
                            )
                        } else {
                            guideSection(
                                title: "WE WANT YOUR FEEDBACK, BUG REPORTS & FEATURE IDEAS!",
                                accent: HackerTheme.neonEmerald,
                                bullets: [
                                    "Tandem is built openly for people who want fast, private, hands-free Apple Silicon computer control without $200+/mo subscription lock-in — and we actively want your feedback, bug reports, and wildest feature or custom-app MCP ideas!",
                                    "EASY BUG REPORTING FROM THE STREAM: You can drag-select specific lines (or click COPY ALL) right inside the 'LIVE NEURAL & REFLEX STREAM' terminal in the Control Deck and paste them into a GitHub Issue so we can reproduce and fix bugs fast (never paste your API key).",
                                    "MAINTAINER-REVIEWED OPEN SOURCE: To keep Tandem rock-solid and safe for everyone, nobody can modify the main codebase unreviewed — all bug reports, feature requests, and proposed Pull Requests are reviewed and approved by the maintainer (@Iliketolaugh444) on GitHub.",
                                    "ACCEPTABLE USE & LIABILITY NOTICE: By downloading or using Tandem, you agree that you are solely responsible for your use of this software, compliance with applicable laws and third-party Terms of Service, and all actions performed on your device. The creator and maintainers accept zero liability for misuse, data loss, or unintended actions."
                                ]
                            )

                            HStack(spacing: 12) {
                                Button {
                                    if let url = URL(string: "https://github.com/Iliketolaugh444/tandem/issues") {
                                        NSWorkspace.shared.open(url)
                                    }
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "ladybug.fill")
                                        Text("SUBMIT FEEDBACK, BUG OR FEATURE IDEA ON GITHUB")
                                            .font(.system(size: 11, weight: .black, design: .monospaced))
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 9)
                                    .background(RoundedRectangle(cornerRadius: 8).fill(HackerTheme.neonEmerald.opacity(0.24)))
                                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(HackerTheme.neonEmerald, lineWidth: 1.3))
                                    .foregroundStyle(HackerTheme.neonEmerald)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    if let url = URL(string: "https://github.com/Iliketolaugh444/tandem") {
                                        NSWorkspace.shared.open(url)
                                    }
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "star.fill")
                                        Text("VIEW GITHUB REPO")
                                            .font(.system(size: 11, weight: .heavy, design: .monospaced))
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 9)
                                    .background(RoundedRectangle(cornerRadius: 8).fill(HackerTheme.elevatedBg))
                                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(HackerTheme.cyberViolet, lineWidth: 1.1))
                                    .foregroundStyle(HackerTheme.textPrimary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.top, 2)
                        }
                    }
                    .padding(4)
                }
            }
            .padding(20)
        }
        .frame(width: 840, height: 560)
    }

    private func guideSection(title: String, accent: Color, bullets: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 12.5, weight: .black, design: .monospaced))
                .foregroundStyle(accent)

            ForEach(bullets, id: \.self) { b in
                HStack(alignment: .top, spacing: 8) {
                    Text("▸")
                        .font(.system(size: 12, weight: .black, design: .monospaced))
                        .foregroundStyle(accent)
                    Text(b)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(HackerTheme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .hackerCard(accent: accent, glow: 0.08)
    }
}

// MARK: - 3. Interactive `🔌 MCP` Connections & Custom App MCP Builder Sheet (Live Status + CPU-Saving ON/OFF Toggles)

struct MCPConnectionRecord: Identifiable {
    let id: String
    let isBuiltin: Bool
    let enabled: Bool
    let description: String
    let command: String
    let tools: [String]
}

enum MCPRegistryStore {
    static var registryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".tandem/mcp_servers.json")
    }
    static var browserStateURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".tandem/browser_mcp_state.json")
    }

    static let builtinBrowserTools = [
        "browser_set_target",
        "browser_get_state",
        "browser_open_url",
        "browser_switch_tab",
        "browser_query_dom",
        "browser_click",
        "browser_fill",
        "browser_navigate"
    ]

    static func loadPreferredBrowser() -> String {
        guard let data = try? Data(contentsOf: browserStateURL),
              let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let val = dict["preferred_browser"] as? String, !val.isEmpty else {
            return "auto"
        }
        return val
    }

    static func savePreferredBrowser(_ browser: String) {
        let dir = browserStateURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: ["preferred_browser": browser], options: [.prettyPrinted]) {
            try? data.write(to: browserStateURL, options: .atomic)
            chmod(browserStateURL.path, 0o600)
        }
    }

    static func loadServers() -> [MCPConnectionRecord] {
        guard let data = try? Data(contentsOf: registryURL),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let servers = root["mcpServers"] as? [String: [String: Any]] else {
            return [
                MCPConnectionRecord(
                    id: "tandem-browser",
                    isBuiltin: true,
                    enabled: true,
                    description: "Built-in Multi-Browser DOM & Tab MCP (Default ON for Chrome, Safari, Edge, Comet, Brave, Arc)",
                    command: "tandem_core.builtin_browser_mcp",
                    tools: builtinBrowserTools
                )
            ]
        }

        var list: [MCPConnectionRecord] = []
        for (id, spec) in servers {
            let builtin = (spec["builtin"] as? Bool) ?? (id == "tandem-browser")
            let enabled = (spec["enabled"] as? Bool) ?? true
            let desc = (spec["description"] as? String) ?? (builtin ? "Built-in Multi-Browser DOM & Tab MCP" : "Custom App MCP Server")
            let cmd = (spec["command"] as? String) ?? ""
            let tools = builtin ? builtinBrowserTools : ((spec["cached_tools"] as? [String]) ?? [])
            list.append(
                MCPConnectionRecord(
                    id: id,
                    isBuiltin: builtin,
                    enabled: enabled,
                    description: desc,
                    command: cmd,
                    tools: tools
                )
            )
        }
        return list.sorted {
            if $0.isBuiltin != $1.isBuiltin { return $0.isBuiltin }
            return $0.id < $1.id
        }
    }

    static func setEnabled(serverId: String, enabled: Bool) {
        guard let data = try? Data(contentsOf: registryURL),
              var root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              var servers = root["mcpServers"] as? [String: [String: Any]],
              var entry = servers[serverId] else { return }
        entry["enabled"] = enabled
        servers[serverId] = entry
        root["mcpServers"] = servers
        saveRoot(root)
    }

    static func deleteServer(serverId: String) {
        guard serverId != "tandem-browser",
              let data = try? Data(contentsOf: registryURL),
              var root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              var servers = root["mcpServers"] as? [String: [String: Any]] else { return }
        servers.removeValue(forKey: serverId)
        root["mcpServers"] = servers
        saveRoot(root)
    }

    private static func saveRoot(_ root: [String: Any]) {
        if let out = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) {
            try? out.write(to: registryURL, options: .atomic)
            chmod(registryURL.path, 0o600)
        }
    }
}

struct MCPHubSheetView: View {
    @ObservedObject var state: AppState
    @Binding var isPresented: Bool
    var onDispatchCommand: (String) -> Void

    @State private var servers: [MCPConnectionRecord] = []
    @State private var preferredBrowser: String = "auto"
    @State private var customAppNameInput: String = ""

    private let browserChoices = ["auto", "Google Chrome", "Safari", "Microsoft Edge", "Comet", "Brave Browser", "Arc"]

    var body: some View {
        ZStack {
            HackerTheme.voidBlack.ignoresSafeArea()

            VStack(alignment: .leading, spacing: 14) {
                // Header
                HStack(spacing: 12) {
                    Image(systemName: "cable.connector.horizontal")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(HackerTheme.electricCyan)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("TANDEM MCP HUB // LIVE CONNECTIONS & CUSTOM APP BUILDER")
                            .font(.system(size: 15.5, weight: .black, design: .monospaced))
                            .foregroundStyle(HackerTheme.neonEmerald)
                        Text("Browser MCP runs by default for all web tasks • Toggle any MCP OFF to save CPU/RAM")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(HackerTheme.textSecondary)
                    }

                    Spacer()

                    Button {
                        refresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .bold))
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 7).fill(HackerTheme.elevatedBg))
                            .foregroundStyle(HackerTheme.electricCyan)
                    }
                    .buttonStyle(.plain)

                    Button("CLOSE") {
                        isPresented = false
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .heavy, design: .monospaced))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 7).fill(HackerTheme.obsidian))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(HackerTheme.textMuted.opacity(0.5), lineWidth: 1))
                    .foregroundStyle(HackerTheme.textPrimary)
                }

                // Info & 1-Click Custom App MCP Builder Card
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "wand.and.stars")
                            .foregroundStyle(HackerTheme.cyberViolet)
                        Text("ON-DEMAND CUSTOM APP MCP SYNTHESIZER (ANY MAC APP)")
                            .font(.system(size: 11.5, weight: .black, design: .monospaced))
                            .foregroundStyle(HackerTheme.cyberViolet)
                    }

                    Text("Browser MCP is ALWAYS ON by default for Chrome, Safari, Edge, Comet, Brave, and Arc. Custom App MCPs automatically unlock deep native control: Blender gets a live 'bpy' 3D Python socket bridge (127.0.0.1:47788) for 1-call 3D scene creation & rendering, DaVinci Resolve gets its Python Scripting API, and scriptable Mac apps auto-introspect their macOS '.sdef' Scripting Dictionary alongside Accessibility UI control:")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(HackerTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 8) {
                        TextField("Enter any installed Mac app (e.g. DaVinci Resolve, Blender, VLC, Notes, Music)...", text: $customAppNameInput)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(HackerTheme.textPrimary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 7).fill(HackerTheme.obsidian))
                            .onSubmit {
                                buildCustomAppMCP()
                            }

                        Button {
                            buildCustomAppMCP()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "hammer.fill")
                                Text("BUILD & ADD MCP")
                            }
                            .font(.system(size: 11, weight: .black, design: .monospaced))
                            .padding(.horizontal, 13)
                            .padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 7).fill(HackerTheme.cyberViolet.opacity(0.26)))
                            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(HackerTheme.cyberViolet, lineWidth: 1.2))
                            .foregroundStyle(HackerTheme.textPrimary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .hackerCard(accent: HackerTheme.cyberViolet, glow: 0.10)

                // Live Connections List
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(servers) { srv in
                            mcpServerCard(srv)
                        }
                    }
                    .padding(2)
                }
            }
            .padding(20)
        }
        .frame(width: 800, height: 580)
        .onAppear {
            refresh()
        }
    }

    private func refresh() {
        servers = MCPRegistryStore.loadServers()
        preferredBrowser = MCPRegistryStore.loadPreferredBrowser()
        syncAppStateBadge()
    }

    private func syncAppStateBadge() {
        let live = servers.filter { $0.enabled }
        state.activeMCPCount = live.count
        if live.isEmpty {
            state.activeMCPSummary = "ALL PAUSED (CPU SAVER)"
        } else if live.contains(where: { $0.id == "tandem-browser" }) {
            let bTag = preferredBrowser == "auto" ? "AUTO" : preferredBrowser.uppercased().replacingOccurrences(of: "GOOGLE ", with: "").replacingOccurrences(of: "MICROSOFT ", with: "")
            let extras = live.filter { $0.id != "tandem-browser" }.map { $0.id.replacingOccurrences(of: "-mcp", with: "").uppercased() }
            state.activeMCPSummary = "BROWSER(\(bTag))" + (extras.isEmpty ? "" : " + \(extras.prefix(2).joined(separator: ","))")
        } else {
            state.activeMCPSummary = live.map { $0.id.replacingOccurrences(of: "-mcp", with: "").uppercased() }.prefix(3).joined(separator: ",")
        }
    }

    private func buildCustomAppMCP() {
        let app = customAppNameInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !app.isEmpty else { return }
        customAppNameInput = ""
        isPresented = false
        onDispatchCommand("Build and connect a custom MCP connection to \(app) right now.")
    }

    @ViewBuilder
    private func mcpServerCard(_ srv: MCPConnectionRecord) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Circle()
                    .fill(srv.enabled ? HackerTheme.neonEmerald : HackerTheme.textMuted)
                    .frame(width: 9, height: 9)
                    .shadow(color: srv.enabled ? HackerTheme.neonEmerald : .clear, radius: 5)

                Text(srv.id.uppercased())
                    .font(.system(size: 13.5, weight: .black, design: .monospaced))
                    .foregroundStyle(srv.enabled ? HackerTheme.neonEmerald : HackerTheme.textSecondary)

                Text(srv.enabled ? (srv.isBuiltin ? "LIVE • DEFAULT ON" : "LIVE • ACTIVE") : "OFF • 0% CPU")
                    .font(.system(size: 9.5, weight: .black, design: .monospaced))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill((srv.enabled ? HackerTheme.neonEmerald : HackerTheme.textMuted).opacity(0.20)))
                    .foregroundStyle(srv.enabled ? HackerTheme.neonEmerald : HackerTheme.textMuted)

                Text("\(srv.tools.count) TOOLS")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(HackerTheme.electricCyan)

                Spacer()

                if srv.isBuiltin {
                    Menu {
                        ForEach(browserChoices, id: \.self) { b in
                            Button {
                                preferredBrowser = b
                                MCPRegistryStore.savePreferredBrowser(b)
                                state.log(.system, "Browser MCP default target -> \(b.uppercased())")
                                syncAppStateBadge()
                            } label: {
                                Text(preferredBrowser == b ? "✓ Target: \(b)" : "Target: \(b)")
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "globe")
                            Text("TARGET: \(preferredBrowser.uppercased())")
                                .font(.system(size: 10, weight: .heavy, design: .monospaced))
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 6).fill(HackerTheme.elevatedBg))
                        .foregroundStyle(HackerTheme.electricCyan)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }

                // CPU-Saving Live ON / OFF Switch
                Button {
                    let nextState = !srv.enabled
                    MCPRegistryStore.setEnabled(serverId: srv.id, enabled: nextState)
                    state.log(.system, "MCP Connection '\(srv.id)' -> \(nextState ? "ENABLED (LIVE)" : "DISABLED (CPU SAVER)")")
                    refresh()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: srv.enabled ? "power.circle.fill" : "power.dotted")
                        Text(srv.enabled ? "TURN OFF (SAVE CPU)" : "TURN ON")
                    }
                    .font(.system(size: 10, weight: .black, design: .monospaced))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 6).fill((srv.enabled ? HackerTheme.warningAmber : HackerTheme.neonEmerald).opacity(0.22)))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(srv.enabled ? HackerTheme.warningAmber.opacity(0.75) : HackerTheme.neonEmerald, lineWidth: 1.1))
                    .foregroundStyle(srv.enabled ? HackerTheme.warningAmber : HackerTheme.neonEmerald)
                }
                .buttonStyle(.plain)

                if !srv.isBuiltin {
                    Button {
                        MCPRegistryStore.deleteServer(serverId: srv.id)
                        refresh()
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 11, weight: .bold))
                            .padding(6)
                            .background(RoundedRectangle(cornerRadius: 6).fill(HackerTheme.obsidian))
                            .foregroundStyle(HackerTheme.dangerCrimson)
                    }
                    .buttonStyle(.plain)
                }
            }

            Text(srv.description)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(HackerTheme.textSecondary)

            if !srv.tools.isEmpty {
                Text("TOOLS: " + srv.tools.joined(separator: " • "))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(srv.enabled ? HackerTheme.textPrimary.opacity(0.88) : HackerTheme.textMuted)
                    .padding(7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(HackerTheme.obsidian))
            }
        }
        .hackerCard(accent: srv.enabled ? HackerTheme.neonEmerald : HackerTheme.textMuted, glow: srv.enabled ? 0.08 : 0.02)
    }
}

// MARK: - 4. Interactive `🧠 BRAIN+VAULT` Local Persistent Memory, Obsidian Second-Brain & `🎬 STUDIO CO-DIRECTOR` Sheet

struct LocalMemoryFact: Identifiable {
    let key: String
    let value: String
    var id: String { key }
}

struct DiscoveredObsidianVaultInfo {
    let name: String
    let path: String
    let noteCount: Int
    let topFolders: [String]
}

enum LocalBrainStore {
    static var memoryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".tandem/memory.json")
    }

    static var obsidianConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/obsidian/obsidian.json")
    }

    static func loadMemories() -> [LocalMemoryFact] {
        guard let data = try? Data(contentsOf: memoryURL),
              let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return []
        }
        return dict.compactMap { k, v in
            let strVal = "\(v)".trimmingCharacters(in: .whitespacesAndNewlines)
            return strVal.isEmpty ? nil : LocalMemoryFact(key: k, value: strVal)
        }.sorted { $0.key < $1.key }
    }

    static func saveMemory(key: String, value: String) {
        let normKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "_")
        let cleanVal = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normKey.isEmpty, !cleanVal.isEmpty else { return }

        var dict: [String: String] = [:]
        for item in loadMemories() {
            dict[item.key] = item.value
        }
        dict[normKey] = cleanVal
        writeMemories(dict)
    }

    static func deleteMemory(key: String) {
        var dict: [String: String] = [:]
        for item in loadMemories() where item.key != key {
            dict[item.key] = item.value
        }
        writeMemories(dict)
    }

    private static func writeMemories(_ dict: [String: String]) {
        let dir = memoryURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let out = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys]) {
            try? out.write(to: memoryURL, options: .atomic)
            chmod(memoryURL.path, 0o600)
        }
    }

    static func discoverObsidianVault() -> DiscoveredObsidianVaultInfo? {
        guard let data = try? Data(contentsOf: obsidianConfigURL),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let vaults = root["vaults"] as? [String: [String: Any]] else {
            return nil
        }

        var chosenPath: String? = nil
        var bestTs: Double = -1
        for (_, meta) in vaults {
            guard let p = meta["path"] as? String,
                  FileManager.default.fileExists(atPath: p) else { continue }
            let isOpen = (meta["open"] as? Bool) ?? false
            let ts = (meta["ts"] as? Double) ?? 0
            let score = (isOpen ? 1e15 : 0) + ts
            if score > bestTs {
                bestTs = score
                chosenPath = p
            }
        }

        guard let vaultPath = chosenPath else { return nil }
        let vaultURL = URL(fileURLWithPath: vaultPath)
        let fm = FileManager.default

        var topFolders: [String] = []
        if let entries = try? fm.contentsOfDirectory(at: vaultURL, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for entry in entries {
                if (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    topFolders.append(entry.lastPathComponent)
                }
            }
        }
        topFolders.sort()

        var mdCount = 0
        if let enumerator = fm.enumerator(at: vaultURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for case let fileURL as URL in enumerator {
                if fileURL.pathExtension.lowercased() == "md" {
                    mdCount += 1
                }
            }
        }

        return DiscoveredObsidianVaultInfo(
            name: vaultURL.lastPathComponent,
            path: vaultPath,
            noteCount: mdCount,
            topFolders: topFolders
        )
    }
}

struct MemoryAndObsidianSheetView: View {
    @ObservedObject var state: AppState
    @Binding var isPresented: Bool
    var onDispatchCommand: (String) -> Void

    @State private var memories: [LocalMemoryFact] = []
    @State private var vaultInfo: DiscoveredObsidianVaultInfo? = nil
    @State private var newKeyInput: String = ""
    @State private var newValueInput: String = ""
    @State private var studioPromptInput: String = ""
    @State private var saveBeatSheetToObsidian: Bool = true

    var body: some View {
        ZStack {
            HackerTheme.voidBlack.ignoresSafeArea()

            VStack(alignment: .leading, spacing: 14) {
                // Header
                HStack(spacing: 12) {
                    Image(systemName: "brain.head.profile")
                        .font(.system(size: 21, weight: .bold))
                        .foregroundStyle(HackerTheme.cyberViolet)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("TANDEM LOCAL BRAIN // PERSISTENT MEMORY, OBSIDIAN VAULT & STUDIO")
                            .font(.system(size: 15.5, weight: .black, design: .monospaced))
                            .foregroundStyle(HackerTheme.neonEmerald)
                        Text("100% Stored Locally on Your Mac (~/.tandem/memory.json + Local Obsidian Vault) • Persists Across All Past & Future Sessions")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(HackerTheme.textSecondary)
                    }

                    Spacer()

                    Button {
                        refresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .bold))
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 7).fill(HackerTheme.elevatedBg))
                            .foregroundStyle(HackerTheme.electricCyan)
                    }
                    .buttonStyle(.plain)

                    Button("CLOSE") {
                        isPresented = false
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .heavy, design: .monospaced))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 7).fill(HackerTheme.obsidian))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(HackerTheme.textMuted.opacity(0.5), lineWidth: 1))
                    .foregroundStyle(HackerTheme.textPrimary)
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        // 1. Linked Local Obsidian Second-Brain + Creative Studio Co-Director Card
                        VStack(alignment: .leading, spacing: 9) {
                            HStack {
                                Image(systemName: "sparkles.tv.fill")
                                    .foregroundStyle(HackerTheme.electricCyan)
                                Text("OBSIDIAN VAULT SECOND-BRAIN & 🎬 CREATIVE STUDIO CO-DIRECTOR")
                                    .font(.system(size: 12, weight: .black, design: .monospaced))
                                    .foregroundStyle(HackerTheme.electricCyan)
                                Spacer()
                                if let v = vaultInfo {
                                    Button {
                                        if let encoded = v.name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                                           let url = URL(string: "obsidian://open?vault=\(encoded)") {
                                            NSWorkspace.shared.open(url)
                                        }
                                    } label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: "arrow.up.forward.app.fill")
                                            Text("OPEN OBSIDIAN")
                                        }
                                        .font(.system(size: 10, weight: .black, design: .monospaced))
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 5)
                                        .background(RoundedRectangle(cornerRadius: 6).fill(HackerTheme.cyberViolet.opacity(0.24)))
                                        .foregroundStyle(HackerTheme.textPrimary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }

                            if let v = vaultInfo {
                                HStack(spacing: 8) {
                                    Circle()
                                        .fill(HackerTheme.neonEmerald)
                                        .frame(width: 8, height: 8)
                                        .shadow(color: HackerTheme.neonEmerald, radius: 4)
                                    Text("LINKED VAULT: \(v.name.uppercased()) • \(v.noteCount) NOTES")
                                        .font(.system(size: 11.5, weight: .black, design: .monospaced))
                                        .foregroundStyle(HackerTheme.neonEmerald)
                                    Text("(\(v.path))")
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(HackerTheme.textMuted)
                                        .lineLimit(1)
                                }

                                if !v.topFolders.isEmpty {
                                    Text("INDEXED LORE FOLDERS: " + v.topFolders.joined(separator: " • "))
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(HackerTheme.textSecondary)
                                        .padding(7)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(RoundedRectangle(cornerRadius: 6).fill(HackerTheme.obsidian))
                                }
                            } else {
                                Text("No local Obsidian vault detected yet — open any vault in Obsidian.app on this Mac and Tandem will auto-link its characters, scripts, and folders locally!")
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(HackerTheme.textSecondary)
                            }

                            Divider().background(HackerTheme.textMuted.opacity(0.25))

                            Text("🎬 BEAT WRITER'S BLOCK — PROJECT A HOLOGRAPHIC 3-ACT STORYBOARD ON SCREEN:")
                                .font(.system(size: 10.5, weight: .heavy, design: .monospaced))
                                .foregroundStyle(HackerTheme.neonEmerald)

                            HStack(spacing: 8) {
                                TextField("Describe your video, skit, character, or 3D set block (e.g. '5-min sci-fi comedy episode + Blender 3D set')...", text: $studioPromptInput)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(HackerTheme.textPrimary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(RoundedRectangle(cornerRadius: 7).fill(HackerTheme.obsidian))
                                    .onSubmit {
                                        launchStudioStoryboard()
                                    }

                                Button {
                                    saveBeatSheetToObsidian.toggle()
                                } label: {
                                    Text(saveBeatSheetToObsidian ? "✓ SAVE TO 00 INBOX" : "HUD ONLY")
                                        .font(.system(size: 10, weight: .heavy, design: .monospaced))
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 7)
                                        .background(RoundedRectangle(cornerRadius: 7).fill(HackerTheme.obsidian))
                                        .foregroundStyle(saveBeatSheetToObsidian ? HackerTheme.electricCyan : HackerTheme.textMuted)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    launchStudioStoryboard()
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "wand.and.rays")
                                        Text("PROJECT 3-ACT HUD")
                                    }
                                    .font(.system(size: 10.5, weight: .black, design: .monospaced))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(RoundedRectangle(cornerRadius: 7).fill(HackerTheme.neonEmerald.opacity(0.26)))
                                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(HackerTheme.neonEmerald, lineWidth: 1.2))
                                    .foregroundStyle(HackerTheme.neonEmerald)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .hackerCard(accent: HackerTheme.electricCyan, glow: 0.10)

                        // 2. Persistent Cross-Session Memory Vault (`~/.tandem/memory.json`)
                        VStack(alignment: .leading, spacing: 9) {
                            HStack {
                                Image(systemName: "externaldrive.fill.badge.checkmark")
                                    .foregroundStyle(HackerTheme.neonEmerald)
                                Text("PERSISTENT CROSS-SESSION MEMORY VAULT (~/.tandem/memory.json • \(memories.count) SAVED)")
                                    .font(.system(size: 12, weight: .black, design: .monospaced))
                                    .foregroundStyle(HackerTheme.neonEmerald)
                            }

                            Text("Teach Tandem by voice (\"Remember that our Season 2 episodes are 5 minutes long\") or add facts below. Every memory stays strictly on your Mac Mini M4 and automatically loads into future sessions:")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(HackerTheme.textSecondary)

                            HStack(spacing: 8) {
                                TextField("Topic key (e.g. brand_tone, main_character)...", text: $newKeyInput)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(HackerTheme.textPrimary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .frame(width: 220)
                                    .background(RoundedRectangle(cornerRadius: 7).fill(HackerTheme.obsidian))

                                TextField("Fact / lore to remember across all sessions...", text: $newValueInput)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(HackerTheme.textPrimary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(RoundedRectangle(cornerRadius: 7).fill(HackerTheme.obsidian))
                                    .onSubmit {
                                        addMemoryItem()
                                    }

                                Button("SAVE MEMORY") {
                                    addMemoryItem()
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 10.5, weight: .black, design: .monospaced))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(RoundedRectangle(cornerRadius: 7).fill(HackerTheme.cyberViolet.opacity(0.26)))
                                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(HackerTheme.cyberViolet, lineWidth: 1.1))
                                .foregroundStyle(HackerTheme.textPrimary)
                            }

                            if memories.isEmpty {
                                Text("No saved facts in ~/.tandem/memory.json yet — say \"Hey Tandem, remember that...\" or add one above!")
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(HackerTheme.textMuted)
                                    .padding(10)
                            } else {
                                VStack(alignment: .leading, spacing: 6) {
                                    ForEach(memories) { item in
                                        HStack(alignment: .top, spacing: 10) {
                                            Text(item.key)
                                                .font(.system(size: 11, weight: .black, design: .monospaced))
                                                .foregroundStyle(HackerTheme.cyberViolet)
                                                .frame(width: 175, alignment: .leading)

                                            Text(item.value)
                                                .font(.system(size: 11.5, design: .monospaced))
                                                .foregroundStyle(HackerTheme.textPrimary)
                                                .frame(maxWidth: .infinity, alignment: .leading)

                                            Button {
                                                LocalBrainStore.deleteMemory(key: item.key)
                                                refresh()
                                            } label: {
                                                Image(systemName: "trash")
                                                    .font(.system(size: 10.5, weight: .bold))
                                                    .padding(5)
                                                    .background(RoundedRectangle(cornerRadius: 5).fill(HackerTheme.voidBlack))
                                                    .foregroundStyle(HackerTheme.dangerCrimson)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                        .padding(8)
                                        .background(RoundedRectangle(cornerRadius: 7).fill(HackerTheme.obsidian))
                                    }
                                }
                            }
                        }
                        .hackerCard(accent: HackerTheme.neonEmerald, glow: 0.08)
                    }
                    .padding(2)
                }
            }
            .padding(20)
        }
        .frame(width: 820, height: 600)
        .onAppear {
            refresh()
        }
    }

    private func refresh() {
        memories = LocalBrainStore.loadMemories()
        vaultInfo = LocalBrainStore.discoverObsidianVault()
        state.memoryFactCount = memories.count
        if let v = vaultInfo {
            state.linkedObsidianVaultName = v.name
            state.linkedObsidianNoteCount = v.noteCount
        }
    }

    private func addMemoryItem() {
        guard !newKeyInput.trimmingCharacters(in: .whitespaces).isEmpty,
              !newValueInput.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        LocalBrainStore.saveMemory(key: newKeyInput, value: newValueInput)
        state.log(.system, "Saved persistent local memory '\(newKeyInput)' to ~/.tandem/memory.json.")
        newKeyInput = ""
        newValueInput = ""
        refresh()
    }

    private func launchStudioStoryboard() {
        let topic = studioPromptInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !topic.isEmpty else { return }
        studioPromptInput = ""
        isPresented = false
        let saveClause = saveBeatSheetToObsidian
            ? " and save the full Markdown beat-sheet + Blender 3D set blueprint to my Obsidian vault 00 Inbox"
            : ""
        onDispatchCommand(
            "Use Creative Studio Director right now (grounded in my Obsidian vault lore) to break writer's block on: \(topic) — project the 3-act holographic storyboard HUD on screen\(saveClause)."
        )
    }
}
