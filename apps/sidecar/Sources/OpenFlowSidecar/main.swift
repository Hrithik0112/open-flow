import Foundation
import AppKit

@MainActor
final class App {
    private struct Recording {
        let startedAt: TimeInterval
        let target: Accessibility.Target?
        let model: String
    }

    let audio = AudioCapture()
    let transcriber = Transcriber()
    var hotkey: HotkeyMonitor?
    var stdinHandle: FileHandle = .standardInput
    var stdinBuffer = Data()
    private var paused = false
    private var selectedModel: String?
    private var loadedModel: String?
    private var pendingModel: (name: String, downloadBase: String)?
    private var loadingModel: String?
    private var recording: Recording?
    private var recordingLimit = 60
    private var recordingDeadline: DispatchWorkItem?
    private var transcribing = false
    private var recordingGeneration = 0

    func run() {
        // Read stdin asynchronously and route messages through the main queue,
        // so HotkeyMonitor binds its CGEvent tap to the main run loop and
        // audio/transcribe operations don't bounce across threads.
        stdinHandle.readabilityHandler = { [weak self] handle in
            guard let self else { return }
            let data = handle.availableData
            if data.isEmpty {
                DispatchQueue.main.async {
                    Logger.log("stdin EOF, shutting down")
                    self.shutdown()
                }
                return
            }
            DispatchQueue.main.async {
                self.stdinBuffer.append(data)
                self.drainStdin()
            }
        }

        audio.onLevels = { rms in
            IPC.send(.recordingLevels(rms: rms))
        }

        IPC.send(.ready)
        RunLoop.current.add(Port(), forMode: .default)
        RunLoop.current.run()
    }

    private func drainStdin() {
        while let nl = stdinBuffer.firstIndex(of: 0x0A) {
            let lineData = stdinBuffer.subdata(in: 0..<nl)
            stdinBuffer.removeSubrange(0...nl)
            guard let line = String(data: lineData, encoding: .utf8),
                  let msg = IPC.decode(line: line) else { continue }
            handle(msg)
        }
    }

    private func handle(_ msg: Outgoing) {
        switch msg {
        case .initial(let settings, let dict, let model, _, let initiallyPaused):
            selectedModel = model
            paused = initiallyPaused
            transcriber.setDictionary(dict)
            setRecordingLimit(settings.maxRecordingSeconds)
            hotkey?.stop()
            let monitor = HotkeyMonitor(binding: settings.hotkey) { [weak self] pressed in
                self?.onHotkey(pressed: pressed)
            }
            self.hotkey = monitor
            emitPermissions()

        case .setHotkey(let binding):
            cancelRecording()
            hotkey?.update(binding: binding)
            startNextModel()

        case .setRecordingLimit(let seconds):
            setRecordingLimit(seconds)

        case .setPaused(let value):
            paused = value
            if paused {
                recordingGeneration += 1
                cancelRecording()
                hotkey?.stop()
                startNextModel()
            }
            emitPermissions()

        case .setDictionary(let rules):
            transcriber.setDictionary(rules)

        case .loadModel(let name, let downloadBase):
            selectedModel = name
            if loadingModel == name {
                pendingModel = nil
            } else {
                pendingModel = (name, downloadBase)
                startNextModel()
            }

        case .injectText(let text):
            if !paused { Injector.paste(text, into: Accessibility.focusedTarget()) }

        case .permissionsCheck:
            emitPermissions()

        case .permissionsRequestMicrophone:
            Task {
                _ = await SidecarPermissions.requestMicrophone()
                self.emitPermissions()
            }

        case .permissionsRequestInputMonitoring:
            SidecarPermissions.requestInputMonitoring()
            // Re-check shortly after to capture user grant in System Settings.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                self.emitPermissions()
            }

        case .permissionsPromptAccessibility:
            SidecarPermissions.promptAccessibility()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                self.emitPermissions()
            }

        case .shutdown:
            shutdown()
        }
    }

    private func emitPermissions() {
        let inputMonitoring = SidecarPermissions.inputMonitoring()
        if !paused && inputMonitoring == .granted {
            hotkey?.start()
        } else {
            cancelRecording()
            hotkey?.stop()
        }
        IPC.send(.permissions(
            microphone: SidecarPermissions.microphone(),
            inputMonitoring: inputMonitoring,
            accessibility: SidecarPermissions.accessibility(),
            binaryPath: SidecarPermissions.binaryPath()
        ))
    }

    private func startNextModel() {
        guard let request = pendingModel, loadingModel == nil, recording == nil, !transcribing else { return }
        pendingModel = nil
        if loadedModel == request.name {
            IPC.send(.modelLoaded(name: request.name))
            return
        }
        loadingModel = request.name
        Task {
            do {
                try await transcriber.loadModel(name: request.name, downloadBase: request.downloadBase)
                loadedModel = request.name
                IPC.send(.modelLoaded(name: request.name))
            } catch {
                IPC.send(.modelFailed(name: request.name, message: describe(error)))
            }
            loadingModel = nil
            startNextModel()
        }
    }

    private func describe(_ error: Error) -> String {
        let nsError = error as NSError
        var message = nsError.localizedDescription
        if let suggestion = nsError.localizedRecoverySuggestion, !suggestion.isEmpty {
            message += " \(suggestion)"
        }
        return message
    }

    private func onHotkey(pressed: Bool) {
        guard !paused else { return }
        guard pressed else {
            finishRecording()
            return
        }
        guard recording == nil, !transcribing else {
            hotkey?.resetToggle()
            return
        }
        guard let model = loadedModel, model == selectedModel, loadingModel == nil else {
            hotkey?.resetToggle()
            IPC.send(.error(code: "model.notFound", message: "Set up a speech model and wait for it to be ready before dictating."))
            return
        }
        guard SidecarPermissions.microphone() == .granted else {
            hotkey?.resetToggle()
            IPC.send(.error(code: "permission.microphone", message: "Grant microphone access before dictating."))
            return
        }
        let target = Accessibility.focusedTarget()
        do {
            try audio.start()
            recording = Recording(startedAt: ProcessInfo.processInfo.systemUptime, target: target, model: model)
            IPC.send(.hotkeyPressed(at: Date().timeIntervalSince1970 * 1000))
            scheduleRecordingDeadline()
        } catch {
            hotkey?.resetToggle()
            IPC.send(.error(code: "audio.captureFailed", message: describe(error)))
        }
    }

    private func setRecordingLimit(_ seconds: Int) {
        recordingLimit = min(max(1, seconds), 3600)
        audio.setMaxSeconds(recordingLimit)
        scheduleRecordingDeadline()
    }

    private func scheduleRecordingDeadline() {
        recordingDeadline?.cancel()
        guard let recording else { return }
        let elapsed = ProcessInfo.processInfo.systemUptime - recording.startedAt
        let work = DispatchWorkItem { [weak self] in
            IPC.send(.recordingMaxDurationReached)
            self?.finishRecording()
        }
        recordingDeadline = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, Double(recordingLimit) - elapsed), execute: work)
    }

    private func cancelRecording() {
        guard recording != nil else { return }
        recording = nil
        recordingDeadline?.cancel()
        recordingDeadline = nil
        _ = audio.stopAndDrain()
        IPC.send(.hotkeyReleased(at: Date().timeIntervalSince1970 * 1000))
        IPC.send(.recordingCancelled)
    }

    private func finishRecording() {
        guard let recording else { return }
        self.recording = nil
        recordingDeadline?.cancel()
        recordingDeadline = nil
        hotkey?.resetToggle()
        let samples = audio.stopAndDrain()
        IPC.send(.hotkeyReleased(at: Date().timeIntervalSince1970 * 1000))
        guard !samples.isEmpty else {
            IPC.send(.recordingCancelled)
            startNextModel()
            return
        }
        let generation = recordingGeneration
        transcribing = true
        Task {
            defer {
                transcribing = false
                startNextModel()
            }
            do {
                let result = try await transcriber.transcribe(samples)
                guard generation == recordingGeneration else { return }
                IPC.send(.transcribeComplete(
                    text: result.cleaned,
                    rawText: result.raw,
                    language: result.language,
                    durationMs: result.durationMs,
                    bundleId: recording.target?.bundleId,
                    model: recording.model
                ))
                Injector.paste(result.cleaned, into: recording.target)
            } catch {
                guard generation == recordingGeneration else { return }
                IPC.send(.error(code: "transcribe.failed", message: describe(error)))
            }
        }
    }

    private func shutdown() {
        hotkey?.stop()
        cancelRecording()
        Injector.restoreClipboard()
        exit(0)
    }
}

MainActor.assumeIsolated {
    let app = App()
    withExtendedLifetime(app) {
        app.run()
    }
}
