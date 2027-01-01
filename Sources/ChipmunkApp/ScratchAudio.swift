import AppKit
import AVFoundation
import Combine
import Speech

/// Created without asking for permissions or opening an audio device.
/// Only a deliberate Hold to talk action may install the tap. Audio and
/// partial transcripts never go to the filesystem or a remote recognizer.
@MainActor final class ScratchAudio: ObservableObject {
    enum Failure: String, LocalizedError {
        case permission = "Allow the microphone and speech recognition in System Settings, then enable voice again."
        case unavailable = "On-device speech recognition isn’t available for this language. Type the command instead."
        case input = "No audio input is available. Check the microphone and try again."
        case silent = "No command was recognized. Try again or type it."
        case bundle = "Use the packaged Chipmunk app to enable voice."
        var errorDescription: String? { rawValue }
    }

    @Published private(set) var enabled = false
    @Published private(set) var authorizing = false
    @Published private(set) var recording = false
    @Published private(set) var issue: String?
    private var engine: AVAudioEngine?
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var timer: Task<Void, Never>?
    private var callback: ((Result<String, Failure>) -> Void)?
    private var generation = UUID()
    private var last = ""

    private var permissions: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized &&
            SFSpeechRecognizer.authorizationStatus() == .authorized
    }

    func authorize() async {
        guard !authorizing, !recording else { return }
        guard Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil,
              Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil else {
            issue = Failure.bundle.rawValue
            return
        }
        authorizing = true
        let token = generation
        defer { authorizing = false }
        let mic = await AVCaptureDevice.requestAccess(for: .audio)
        guard token == generation else { return }
        guard mic else { issue = Failure.permission.rawValue; return }
        let auth = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard token == generation else { return }
        guard auth == .authorized, permissions else { issue = Failure.permission.rawValue; return }
        guard SFSpeechRecognizer()?.supportsOnDeviceRecognition == true else { issue = Failure.unavailable.rawValue; return }
        enabled = true
        issue = nil
    }

    func start(completion: @escaping (Result<String, Failure>) -> Void) throws {
        guard enabled, permissions else { enabled = false; throw Failure.permission }
        guard let recognizer = SFSpeechRecognizer(), recognizer.supportsOnDeviceRecognition,
              recognizer.isAvailable else { throw Failure.unavailable }
        cancel()
        let token = generation
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Failure.input }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.taskHint = .confirmation
        request.contextualStrings = ["checklist", "uppercase", "lowercase", "number the lines"]
        self.engine = engine
        self.recognizer = recognizer
        self.request = request
        self.callback = completion
        // Build the audio render callback outside of MainActor isolation.
        Self.install(input: input, format: format, request: request)
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let final = result?.isFinal == true
            let failed = error != nil
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                if let text { self.last = text }
                if self.last.lowercased().trimmingCharacters(in: .punctuationCharacters) == "stop" {
                    self.finish(.success("stop"))
                } else if failed || final {
                    self.finish(self.last.isEmpty ? .failure(.silent) : .success(self.last))
                }
            }
        }
        do { engine.prepare(); try engine.start() } catch { cancel(); throw Failure.input }
        recording = true
        timer = Task { [weak self] in
            // Independently stop capture if the mouse-up event never arrives.
            for _ in 0..<40 {
                do { try await Task.sleep(nanoseconds: 500_000_000) } catch { return }
                guard let self, self.generation == token, self.recording else { return }
                if !self.permissions || !NSApp.isActive {
                    self.enabled = false
                    self.finish(.failure(.permission))
                    return
                }
                if self.engine?.isRunning != true { self.finish(.failure(.input)); return }
            }
            self?.release()
        }
    }

    nonisolated private static func install(input: AVAudioInputNode, format: AVAudioFormat,
                                            request: SFSpeechAudioBufferRecognitionRequest) {
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
    }

    private func stopInput() {
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            self.engine = nil
        }
        recording = false
    }

    func release() {
        guard recording else { return }
        stopInput()
        request?.endAudio()
        timer?.cancel()
        let token = generation
        timer = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
            guard let self, self.generation == token else { return }
            self.finish(self.last.isEmpty ? .failure(.silent) : .success(self.last))
        }
    }

    private func finish(_ result: Result<String, Failure>) {
        let completion = callback
        cancel()
        completion?(result)
    }

    func cancel() {
        generation = UUID()
        stopInput()
        timer?.cancel()
        timer = nil
        callback = nil
        task?.cancel()
        task = nil
        request = nil
        recognizer = nil
        last = ""
    }

    func reset() { cancel(); enabled = false; issue = nil }
}
