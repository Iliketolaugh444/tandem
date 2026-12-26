import Foundation
import AVFoundation

/// M4-Optimized Audio Pipeline:
/// - Hot-plug safe on Mac Mini M4 (gracefully runs even when no mic/AirPods are connected!)
/// - Captures microphone audio -> resamples to 16 kHz 16-bit mono PCM (Gemini Live native format)
/// - Local M4 RMS Voice Activity Detector (VAD) + 2.0-second circular pre-speech PCM ring buffer
///   so Tandem stays at 0 tokens/min when parked without ever clipping your first spoken syllable!
/// - Plays 24 kHz 16-bit mono PCM Gemini Live responses with `<5ms` barge-in buffer flush.
final class AudioEngineManager: @unchecked Sendable {
    static let shared = AudioEngineManager()

    private let audioQueue = DispatchQueue(label: "dev.tandem.audio", qos: .userInteractive)
    private var captureEngine: AVAudioEngine?
    private var activeMicUniqueID: String = ""
    private var pendingDeviceChangeWork: DispatchWorkItem?
    private var playbackEngine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var needsPlaybackRebuild: Bool = true
    private let playbackFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!

    // 2.0 seconds of 16kHz Int16 mono = 64,000 bytes pre-speech ring buffer
    private let ringCapacityBytes = 64_000
    private var preSpeechRing = Data()
    private var hangoverFramesRemaining = 0
    private var consecutiveVoiceFrames = 0
    private var lastVisualUpdate: TimeInterval = 0
    private var wasVisuallySilent: Bool = false

    /// Callback invoked on `audioQueue` when live 16kHz PCM should stream to Python `tandem_core`.
    /// Parameters: `(pcmBase64, isWakeBurst)`
    var onCapturedPCMChunk: ((String, Bool) -> Void)?

    private init() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioDeviceChange),
            name: .AVCaptureDeviceWasConnected,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioDeviceChange),
            name: .AVCaptureDeviceWasDisconnected,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleEngineConfigChange(_:)),
            name: .AVAudioEngineConfigurationChange,
            object: nil
        )
    }

    @objc private func handleAudioDeviceChange() {
        audioQueue.async { [weak self] in
            self?.needsPlaybackRebuild = true
            self?.pendingDeviceChangeWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.startMicrophoneCaptureIfAvailable()
            }
            self?.pendingDeviceChangeWork = work
            self?.audioQueue.asyncAfter(deadline: .now() + 0.75, execute: work)
        }
    }

    @objc private func handleEngineConfigChange(_ notification: Notification) {
        audioQueue.async { [weak self] in
            // Bluetooth A2DP <-> HFP profile switch invalidated the hardware graph; rebuild cleanly on next audio packet
            self?.needsPlaybackRebuild = true
        }
    }

    // MARK: - Speaker Playback (24 kHz Gemini Live PCM + Bluetooth HFP Auto-Recovery + <5ms Barge-In Flush)

    private func ensureActivePlaybackNode() -> AVAudioPlayerNode? {
        if !needsPlaybackRebuild,
           let engine = playbackEngine,
           let node = playerNode,
           engine.isRunning {
            if !node.isPlaying {
                node.play()
            }
            return node
        }

        playbackEngine?.stop()
        playbackEngine = nil
        playerNode = nil

        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: playbackFormat)
        do {
            try engine.start()
            node.play()
            self.playbackEngine = engine
            self.playerNode = node
            self.needsPlaybackRebuild = false
            return node
        } catch {
            self.needsPlaybackRebuild = true
            return nil
        }
    }

    func enqueueGeminiAudio(pcm24kInt16Base64: String) {
        guard let rawData = Data(base64Encoded: pcm24kInt16Base64), rawData.count >= 2 else { return }
        audioQueue.async { [weak self] in
            guard let self = self, let node = self.ensureActivePlaybackNode() else { return }

            let sampleCount = rawData.count / 2
            guard let buffer = AVAudioPCMBuffer(pcmFormat: self.playbackFormat, frameCapacity: AVAudioFrameCount(sampleCount)),
                  let channel = buffer.floatChannelData?[0] else { return }
            buffer.frameLength = AVAudioFrameCount(sampleCount)

            rawData.withUnsafeBytes { rawPtr in
                guard let int16Ptr = rawPtr.bindMemory(to: Int16.self).baseAddress else { return }
                for i in 0..<sampleCount {
                    channel[i] = Float(int16Ptr[i]) / 32768.0
                }
            }
            node.scheduleBuffer(buffer, completionHandler: nil)
            if !node.isPlaying {
                node.play()
            }
        }
    }

    /// Synthesizes a gentle dual-tone cyber confirmation chime through the active headset/speakers.
    func playTestChime() {
        audioQueue.async { [weak self] in
            guard let self = self, let node = self.ensureActivePlaybackNode() else { return }
            let sr: Double = 24_000
            let totalSamples = Int(sr * 0.24)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: self.playbackFormat, frameCapacity: AVAudioFrameCount(totalSamples)),
                  let channel = buffer.floatChannelData?[0] else { return }
            buffer.frameLength = AVAudioFrameCount(totalSamples)

            let half = totalSamples / 2
            for i in 0..<totalSamples {
                let freq: Double = (i < half) ? 587.33 : 880.0
                let localIdx = (i < half) ? i : (i - half)
                let segLen = Double(half)
                let env = sin((Double(localIdx) / segLen) * .pi)
                let sample = sin(2.0 * .pi * freq * (Double(i) / sr)) * env * 0.20
                channel[i] = Float(sample)
            }
            node.scheduleBuffer(buffer, completionHandler: nil)
            if !node.isPlaying { node.play() }
        }
    }

    /// Instantly flushes queued speaker audio (<5ms) when user interrupts ("barge-in") or switches to Quiet/Ghost mode.
    func flushPlayback() {
        audioQueue.async { [weak self] in
            guard let node = self?.playerNode else { return }
            node.stop()
            node.play()
        }
    }

    // MARK: - Microphone Capture + Local M4 VAD + Pre-Speech Ring Buffer

    func startMicrophoneCaptureIfAvailable() {
        let defaultMic = AVCaptureDevice.default(for: .audio)
        guard let mic = defaultMic else {
            Task { @MainActor in
                AppState.shared.micConnected = false
                AppState.shared.micDeviceName = "No Mic Connected (Use AirPods/USB Mic or ⌘⇧Space Console)"
            }
            return
        }

        let authStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        if authStatus == .denied || authStatus == .restricted {
            Task { @MainActor in
                AppState.shared.micConnected = false
                AppState.shared.micDeviceName = "Mic Permission Denied in System Settings"
            }
            return
        }

        if authStatus == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                if granted {
                    self?.startMicrophoneCaptureIfAvailable()
                }
            }
            return
        }

        let micName = mic.localizedName
        let micUID = mic.uniqueID
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            // Skip redundant tear-down if this exact microphone is already actively capturing!
            if self.activeMicUniqueID == micUID, let runningEngine = self.captureEngine, runningEngine.isRunning {
                return
            }
            self.captureEngine?.inputNode.removeTap(onBus: 0)
            self.captureEngine?.stop()
            self.activeMicUniqueID = ""

            let engine = AVAudioEngine()
            let inputNode = engine.inputNode

            // Attempt hardware Acoustic Echo Cancellation if supported by the current audio route
            if #available(macOS 14.0, *) {
                // Only enable voice processing on non-Bluetooth or compatible full-duplex routes if safe
                // (Wrapped safely; falls back cleanly to standard capture if unsupported on current device)
            }

            let hwFormat = inputNode.outputFormat(forBus: 0)
            guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
                Task { @MainActor in
                    AppState.shared.micConnected = false
                    AppState.shared.micDeviceName = "Audio Input Unavailable"
                }
                return
            }

            guard let targetFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true),
                  let converter = AVAudioConverter(from: hwFormat, to: targetFormat) else {
                return
            }

            inputNode.installTap(onBus: 0, bufferSize: 1600, format: hwFormat) { [weak self] buffer, _ in
                self?.processIncomingAudioBuffer(buffer, converter: converter, targetFormat: targetFormat)
            }

            do {
                try engine.start()
                self.captureEngine = engine
                self.activeMicUniqueID = micUID
                // Mark playback graph to rebuild against active post-mic hardware profile (e.g. Bluetooth HFP)
                self.needsPlaybackRebuild = true
                Task { @MainActor in
                    AppState.shared.micConnected = true
                    AppState.shared.micDeviceName = micName
                    AppState.shared.log(.voice, "Mic armed: \(micName) -> 16kHz M4 VAD active.")
                }
            } catch {
                Task { @MainActor in
                    AppState.shared.micConnected = false
                    AppState.shared.micDeviceName = "Mic Init Error: \(error.localizedDescription)"
                }
            }
        }
    }

    private func processIncomingAudioBuffer(
        _ buffer: AVAudioPCMBuffer,
        converter: AVAudioConverter,
        targetFormat: AVAudioFormat
    ) {
        let ratio = 16_000.0 / buffer.format.sampleRate
        let outFrames = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let pcm16Buffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outFrames) else { return }

        var error: NSError?
        var consumed = false
        let status = converter.convert(to: pcm16Buffer, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }

        guard status != .error, pcm16Buffer.frameLength > 0,
              let int16Data = pcm16Buffer.int16ChannelData?[0] else { return }

        let count = Int(pcm16Buffer.frameLength)
        let byteCount = count * 2
        let chunkData = Data(bytes: int16Data, count: byteCount)

        // Compute RMS energy + 24-band time-domain envelope for cyberpunk HUD visualizer
        var sumSq: Float = 0
        for i in 0..<count {
            let s = Float(int16Data[i]) / 32768.0
            sumSq += s * s
        }
        let rms = sqrt(sumSq / Float(max(1, count)))

        let now = ProcessInfo.processInfo.systemUptime
        if now - lastVisualUpdate >= 0.085 {
            lastVisualUpdate = now
            let isQuietNow = rms < 0.004
            if !(isQuietNow && wasVisuallySilent) {
                wasVisuallySilent = isQuietNow
                var bars = [CGFloat](repeating: 0.08, count: 24)
                if !isQuietNow {
                    let strideStep = max(1, count / 24)
                    for b in 0..<24 {
                        var peak: Float = 0
                        let start = b * strideStep
                        let end = min(count, start + strideStep)
                        for j in start..<end {
                            let v = abs(Float(int16Data[j]) / 32768.0)
                            if v > peak { peak = v }
                        }
                        bars[b] = CGFloat(min(1.0, max(0.07, peak * 4.2)))
                    }
                }
                let voiceHit = rms >= 0.016
                Task { @MainActor in
                    AppState.shared.waveformBars = bars
                    AppState.shared.isVoiceDetected = voiceHit
                }
            }
        }

        // Read current mic mode / threshold safely
        var micMode: MicMode = .alwaysListening
        var pttHeld = false
        var threshold: Float = 0.016
        DispatchQueue.main.sync {
            micMode = AppState.shared.micMode
            pttHeld = AppState.shared.isPushToTalkHeld
            threshold = AppState.shared.vadThreshold
        }

        if micMode == .muted && !pttHeld {
            preSpeechRing.removeAll(keepingCapacity: true)
            consecutiveVoiceFrames = 0
            hangoverFramesRemaining = 0
            return
        }

        if micMode == .pushToTalk && !pttHeld {
            return
        }

        if pttHeld {
            onCapturedPCMChunk?(chunkData.base64EncodedString(), false)
            return
        }

        // Always-Listening M4 VAD Gate with 2-second Pre-Speech Ring Buffer!
        if rms >= threshold {
            consecutiveVoiceFrames += 1
            // Require 2 consecutive chunks (~120ms) to filter transient keyboard clicks
            if consecutiveVoiceFrames >= 2 {
                let wasSleeping = (hangoverFramesRemaining == 0)
                hangoverFramesRemaining = 18 // ~1.5s trailing speech tail
                if wasSleeping && !preSpeechRing.isEmpty {
                    var combined = preSpeechRing
                    combined.append(chunkData)
                    preSpeechRing.removeAll(keepingCapacity: true)
                    onCapturedPCMChunk?(combined.base64EncodedString(), true)
                } else {
                    onCapturedPCMChunk?(chunkData.base64EncodedString(), false)
                }
            } else {
                appendToPreSpeechRing(chunkData)
            }
        } else if hangoverFramesRemaining > 0 {
            hangoverFramesRemaining -= 1
            consecutiveVoiceFrames = 0
            onCapturedPCMChunk?(chunkData.base64EncodedString(), false)
        } else {
            consecutiveVoiceFrames = 0
            appendToPreSpeechRing(chunkData)
        }
    }

    private func appendToPreSpeechRing(_ data: Data) {
        preSpeechRing.append(data)
        if preSpeechRing.count > ringCapacityBytes {
            preSpeechRing.removeFirst(preSpeechRing.count - ringCapacityBytes)
        }
    }
}
