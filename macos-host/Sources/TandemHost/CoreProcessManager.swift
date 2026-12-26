import Foundation
import AppKit

/// Built-in GUI Engine Lifecycle Manager:
/// Allows starting, stopping, and restarting the Python `tandem_core` brain directly from `Tandem.app`
/// with zero Terminal commands required (while also supporting external Terminal runs & 1-click Open in Terminal).
final class CoreProcessManager: @unchecked Sendable {
    static let shared = CoreProcessManager()

    private let lock = NSLock()
    private var managedProcess: Process? = nil

    private init() {}

    var repoRootPath: String {
        if let envRoot = ProcessInfo.processInfo.environment["TANDEM_REPO_ROOT"],
           FileManager.default.fileExists(atPath: envRoot) {
            return envRoot
        }
        if let plistPath = Bundle.main.infoDictionary?["TandemRepoRoot"] as? String,
           FileManager.default.fileExists(atPath: plistPath) {
            return plistPath
        }
        // Walk up from `.../dist/Tandem.app` -> repo root
        let bundleParent = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().path
        if FileManager.default.fileExists(atPath: "\(bundleParent)/tandem_core") {
            return bundleParent
        }
        let cwd = FileManager.default.currentDirectoryPath
        if FileManager.default.fileExists(atPath: "\(cwd)/tandem_core") {
            return cwd
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("tandem").path
    }

    var isManagedProcessRunning: Bool {
        lock.withLock {
            managedProcess?.isRunning ?? false
        }
    }

    func hasConfiguredAPIKey() -> Bool {
        if KeychainVault.loadAPIKey() != nil {
            return true
        }
        let repoEnv = URL(fileURLWithPath: repoRootPath).appendingPathComponent(".env")
        if let content = try? String(contentsOf: repoEnv, encoding: .utf8) {
            for line in content.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("GEMINI_API_KEY=") && trimmed.count > "GEMINI_API_KEY=".count + 8 {
                    return true
                }
            }
        }
        return false
    }

    /// Starts the Python `tandem_core` Live + Antigravity SDK engine directly inside `Tandem.app` (no Terminal needed).
    func startEngineInBackground() {
        let root = repoRootPath
        let pythonPath = "\(root)/.venv/bin/python"
        guard FileManager.default.isExecutableFile(atPath: pythonPath) else {
            Task { @MainActor in
                AppState.shared.log(.shield, "Python venv not found at \(pythonPath)")
            }
            return
        }

        // Stop any stale managed or external PID first so there are never duplicate engines
        stopEngine(silent: true)

        let proc = Process()
        proc.currentDirectoryURL = URL(fileURLWithPath: root)
        proc.executableURL = URL(fileURLWithPath: pythonPath)
        proc.arguments = ["-m", "tandem_core.cli", "start"]

        var env = ProcessInfo.processInfo.environment
        env["PYTHONUNBUFFERED"] = "1"
        proc.environment = env

        let errPipe = Pipe()
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = errPipe

        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty,
                  let line = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !line.isEmpty else { return }
            if line.lowercased().contains("error") || line.lowercased().contains("traceback") {
                Task { @MainActor in
                    AppState.shared.log(.shield, String(line.prefix(240)))
                }
            }
        }

        proc.terminationHandler = { [weak self] finished in
            errPipe.fileHandleForReading.readabilityHandler = nil
            self?.lock.withLock {
                if self?.managedProcess === finished {
                    self?.managedProcess = nil
                }
            }
            Task { @MainActor in
                AppState.shared.managedEngineRunning = false
            }
        }

        do {
            try proc.run()
            lock.withLock {
                managedProcess = proc
            }
            Task { @MainActor in
                AppState.shared.managedEngineRunning = true
                AppState.shared.log(.system, "Started Tandem Neural Engine in background (PID \(proc.processIdentifier)).")
            }
        } catch {
            Task { @MainActor in
                AppState.shared.log(.shield, "Failed to launch Tandem Engine: \(error.localizedDescription)")
            }
        }
    }

    /// Stops both any GUI-managed Python engine AND any external Terminal-launched `tandem start` instance.
    func stopEngine(silent: Bool = false) {
        var stoppedAny = false

        lock.withLock {
            if let proc = managedProcess {
                if proc.isRunning {
                    proc.terminate()
                    stoppedAny = true
                }
                managedProcess = nil
            }
        }

        // Also check `~/.tandem/core.pid` in case an instance was started from Terminal
        let pidFile = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".tandem/core.pid")
        if let pidStr = try? String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           let extPid = pid_t(pidStr), extPid > 1 {
            if kill(extPid, SIGTERM) == 0 {
                stoppedAny = true
            }
            try? FileManager.default.removeItem(at: pidFile)
        }

        Task { @MainActor in
            AppState.shared.managedEngineRunning = false
            AppState.shared.pythonCoreConnected = false
            AppState.shared.brainStatus = .parked
            if !silent && stoppedAny {
                AppState.shared.log(.system, "Tandem Neural Engine stopped.")
            }
        }
    }

    func restartEngine() {
        stopEngine(silent: true)
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.startEngineInBackground()
        }
    }

    /// Optional developer shortcut: launches `./bin/tandem start` inside a visible macOS `Terminal.app` window.
    func launchInTerminalWindow() {
        stopEngine(silent: true)
        let root = repoRootPath
        let cmdFile = FileManager.default.temporaryDirectory.appendingPathComponent("Tandem-Terminal.command")
        let script = """
        #!/usr/bin/env zsh
        cd "\(root)"
        exec ./bin/tandem start
        """
        try? script.write(to: cmdFile, atomically: true, encoding: .utf8)
        chmod(cmdFile.path, 0o755)
        NSWorkspace.shared.open(cmdFile)
        Task { @MainActor in
            AppState.shared.log(.system, "Opened Tandem Engine inside Terminal.app.")
        }
    }
}
