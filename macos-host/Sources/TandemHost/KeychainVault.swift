import Foundation

/// Hardware-Backed macOS Login Keychain Vault (`service = "dev.openskydive.tandem"`).
/// Stores `GEMINI_API_KEY` encrypted with AES-256 inside the user's macOS Keychain (`~/Library/Keychains/login.keychain-db`)
/// via Apple's system-signed `/usr/bin/security` utility (avoiding ad-hoc rebuild ACL prompts) and automatically
/// migrates + scrubs any legacy plaintext `GEMINI_API_KEY=` lines out of `~/.tandem/.env`.
enum KeychainVault {
    static let service = "dev.openskydive.tandem"
    static let account = "GEMINI_API_KEY"

    /// Automatically migrates any legacy plaintext `GEMINI_API_KEY=` from `~/.tandem/.env` into macOS Keychain and scrubs `.env`.
    static func migrateLegacyPlaintextEnvIfNeeded() {
        let envURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".tandem/.env")
        guard let content = try? String(contentsOf: envURL, encoding: .utf8) else { return }

        var extractedKey: String? = nil
        var cleanLines: [String] = []

        for rawLine in content.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("GEMINI_API_KEY=") {
                let val = String(trimmed.dropFirst("GEMINI_API_KEY=".count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                if val.count >= 12 {
                    extractedKey = val
                }
            } else if !trimmed.isEmpty {
                cleanLines.append(rawLine)
            }
        }

        if let key = extractedKey {
            _ = saveAPIKey(key)
            let rewritten = cleanLines.isEmpty ? "" : (cleanLines.joined(separator: "\n") + "\n")
            try? rewritten.write(to: envURL, atomically: true, encoding: .utf8)
            chmod(envURL.path, 0o600)
        }
    }

    static func saveAPIKey(_ rawKey: String) -> Bool {
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return false }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        proc.arguments = [
            "add-generic-password",
            "-U",
            "-s", service,
            "-a", account,
            "-l", "Tandem Gemini API Key",
            "-w", key
        ]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus == 0 {
                scrubPlaintextFromEnvFile()
                return true
            }
        } catch {}
        return false
    }

    static func loadAPIKey() -> String? {
        migrateLegacyPlaintextEnvIfNeeded()

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        proc.arguments = [
            "find-generic-password",
            "-s", service,
            "-a", account,
            "-w"
        ]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            let key = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return key.count >= 12 ? key : nil
        } catch {
            return nil
        }
    }

    static func deleteAPIKey() -> Bool {
        scrubPlaintextFromEnvFile()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        proc.arguments = [
            "delete-generic-password",
            "-s", service,
            "-a", account
        ]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    /// Returns ONLY a safe masked suffix like `"••••9xQ2"` for the GUI badge (never exposes the key).
    static func maskedHint() -> String? {
        guard let key = loadAPIKey(), key.count >= 8 else { return nil }
        let suffix = String(key.suffix(4))
        return "••••\(suffix)"
    }

    /// Detects which AI provider a saved BYOK key belongs to so the GUI natively reflects its capabilities.
    static func detectedProviderLabel() -> String {
        guard let key = loadAPIKey(), !key.isEmpty else { return "NONE" }
        if key.hasPrefix("AIza") { return "GEMINI" }
        if key.hasPrefix("sk-ant-") { return "ANTHROPIC" }
        if key.hasPrefix("xai-") { return "XAI GROK" }
        if key.hasPrefix("sk-or-") { return "OPENROUTER" }
        if key.hasPrefix("sk-") { return "OPENAI" }
        if key.lowercased().hasPrefix("ollama:") { return "LOCAL OLLAMA" }
        return "GEMINI"
    }

    private static func scrubPlaintextFromEnvFile() {
        let envURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".tandem/.env")
        guard let content = try? String(contentsOf: envURL, encoding: .utf8) else { return }
        if !content.contains("GEMINI_API_KEY=") { return }
        let kept = content
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("GEMINI_API_KEY=") && !$0.isEmpty }
        let rewritten = kept.isEmpty ? "" : (kept.joined(separator: "\n") + "\n")
        try? rewritten.write(to: envURL, atomically: true, encoding: .utf8)
        chmod(envURL.path, 0o600)
    }
}
