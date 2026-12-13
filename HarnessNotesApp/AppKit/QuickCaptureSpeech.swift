import AVFoundation
import Foundation
import HarnessCore
import Observation
import Speech

@MainActor
@Observable
final class QuickCaptureSpeech {
    enum Phase {
        case idle, authorizing, recording, finishing
    }

    private(set) var phase = Phase.idle
    private(set) var transcript = ""
    private(set) var message: String?

    var isBusy: Bool { phase != .idle }
    var isTranscribing: Bool { phase == .recording || phase == .finishing }

    private final class Recording {
        let recognizer: SFSpeechRecognizer
        let engine: AVAudioEngine
        let request: SFSpeechAudioBufferRecognitionRequest
        let task: SFSpeechRecognitionTask
        private let configurationObserver: NSObjectProtocol
        private var inputActive = true

        init(
            recognizer: SFSpeechRecognizer,
            engine: AVAudioEngine,
            request: SFSpeechAudioBufferRecognitionRequest,
            task: SFSpeechRecognitionTask,
            configurationObserver: NSObjectProtocol
        ) {
            self.recognizer = recognizer
            self.engine = engine
            self.request = request
            self.task = task
            self.configurationObserver = configurationObserver
        }

        func stopInput() {
            guard inputActive else { return }
            inputActive = false
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            request.endAudio()
        }

        deinit {
            NotificationCenter.default.removeObserver(configurationObserver)
            stopInput()
            task.cancel()
        }
    }

    @ObservationIgnored private var gate = StreamingRequestGate()
    @ObservationIgnored private var recording: Recording?
    @ObservationIgnored private var timeout: Task<Void, Never>?
    @ObservationIgnored private var receiveTranscript: ((String) -> Void)?

    func start(locale: Locale, onTranscript: @escaping (String) -> Void) {
        guard let token = gate.begin() else { return }
        message = nil
        if SFSpeechRecognizer.authorizationStatus() == .authorized,
           AVCaptureDevice.authorizationStatus(for: .audio) == .authorized {
            startRecording(locale: locale, token: token, onTranscript: onTranscript)
        } else {
            phase = .authorizing
            Task { [weak self] in
                await self?.requestPermissions(locale: locale, token: token)
            }
        }
    }

    func stop() {
        guard phase == .recording, let recording, let token = gate.activeToken else { return }
        phase = .finishing
        recording.stopInput()
        recording.task.finish()
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self else { return }
            self.complete(token, message: self.transcript.isEmpty ? "未识别到语音，可以重试或直接输入。" : "已保留目前识别到的文字。")
        }
    }

    /// Close or defocus the panel without leaving the microphone running.
    func interrupt() {
        guard let token = gate.activeToken else { return }
        let message: String?
        if phase == .authorizing {
            message = "已停止等待权限，可以继续输入文字。"
        } else {
            message = transcript.isEmpty ? nil : "录音已停止，识别到的文字已留在草稿中。"
        }
        complete(token, message: message)
    }

    private func requestPermissions(locale: Locale, token: StreamingRequestGate.Token) async {
        guard gate.isCurrent(token) else { return }
        let speechStatus = SFSpeechRecognizer.authorizationStatus()
        var speechAllowed = speechStatus == .authorized
        if speechStatus == .notDetermined {
            speechAllowed = await withCheckedContinuation { continuation in
                // Speech can deliver the authorization result on a background queue.
                SFSpeechRecognizer.requestAuthorization { @Sendable status in
                    continuation.resume(returning: status == .authorized)
                }
            }
        }
        guard gate.isCurrent(token) else { return }
        guard speechAllowed else {
            complete(token, message: "语音识别权限未开启。可在系统设置的「隐私与安全性」中开启，或直接输入。")
            return
        }
        guard localRecognizer(locale) != nil else {
            complete(token, message: Self.recognizerUnavailable)
            return
        }

        let microphoneStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        var microphoneAllowed = microphoneStatus == .authorized
        if microphoneStatus == .notDetermined {
            microphoneAllowed = await AVCaptureDevice.requestAccess(for: .audio)
        }
        guard gate.isCurrent(token) else { return }
        let message = microphoneAllowed
            ? "权限已开启。点「开始录音」即可录音。"
            : "麦克风权限未开启。可在系统设置的「隐私与安全性」中开启，或直接输入。"
        complete(token, message: message)
    }

    private static let recognizerUnavailable = "此语言的本机转写暂不可用，请换一种语言或直接输入。"

    private func localRecognizer(_ locale: Locale) -> SFSpeechRecognizer? {
        guard let recognizer = SFSpeechRecognizer(locale: locale),
              recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else { return nil }
        return recognizer
    }

    private func startRecording(
        locale: Locale,
        token: StreamingRequestGate.Token,
        onTranscript: @escaping (String) -> Void
    ) {
        guard let recognizer = localRecognizer(locale) else {
            complete(token, message: Self.recognizerUnavailable)
            return
        }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let hardwareFormat = input.inputFormat(forBus: 0)
        let format = input.outputFormat(forBus: 0)
        guard hardwareFormat.sampleRate > 0, hardwareFormat.channelCount > 0,
              format.sampleRate > 0, format.channelCount > 0 else {
            complete(token, message: "找不到可用的麦克风。可检查系统声音输入后重试。")
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        let observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.complete(token, message: "音频输入设备已变更。可以重新开始录音。")
            }
        }
        Self.installTap(input, format: format, request: request)
        do {
            engine.prepare()
            try engine.start()
        } catch {
            NotificationCenter.default.removeObserver(observer)
            engine.stop()
            input.removeTap(onBus: 0)
            request.endAudio()
            complete(token, message: "麦克风启动失败。可检查声音输入后重试，或直接输入。")
            return
        }

        receiveTranscript = onTranscript
        phase = .recording
        let task = Self.recognize(recognizer, request: request) { [weak self] text, isFinal, failed in
            Task { @MainActor in
                self?.receive(text: text, isFinal: isFinal, failed: failed, token: token)
            }
        }
        recording = Recording(
            recognizer: recognizer, engine: engine, request: request, task: task,
            configurationObserver: observer
        )
        // Leave time to finalize before the speech service's one-minute task limit.
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(55))
            guard !Task.isCancelled else { return }
            self?.stop()
        }
    }

    // Audio and Speech callbacks run on framework-owned threads. Only send text and flags to the UI actor.
    nonisolated private static func installTap(
        _ input: AVAudioInputNode,
        format: AVAudioFormat,
        request: SFSpeechAudioBufferRecognitionRequest
    ) {
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
    }

    nonisolated private static func recognize(
        _ recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        receive: @escaping @Sendable (String?, Bool, Bool) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            receive(result?.bestTranscription.formattedString, result?.isFinal == true, error != nil)
        }
    }

    private func receive(text: String?, isFinal: Bool, failed: Bool, token: StreamingRequestGate.Token) {
        guard gate.isCurrent(token) else { return }
        if let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            transcript = text
        }
        if failed {
            complete(token, message: transcript.isEmpty
                ? "本机转写未完成，可以重试或直接输入。"
                : "转写中断，识别到的文字已留在草稿中。")
        } else if isFinal {
            complete(token, message: transcript.isEmpty ? "未识别到语音，可以重试或直接输入。" : nil)
        }
    }

    private func complete(_ token: StreamingRequestGate.Token, message: String?) {
        guard gate.finish(token) else { return }
        recording = nil
        timeout?.cancel()
        timeout = nil
        if !transcript.isEmpty { receiveTranscript?(transcript) }
        receiveTranscript = nil
        transcript = ""
        self.message = message
        phase = .idle
    }
}
