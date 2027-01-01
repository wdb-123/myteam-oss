import AppKit
import AVFoundation
import Speech
import Observation
import MyteamCore
import MyteamChat

private final class AudioFeed: @unchecked Sendable {
    let request = SFSpeechAudioBufferRecognitionRequest()
    func append(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime) { request.append(buffer) }
}

/// Explicit tap to start. Only recognized text enters the draft.
@MainActor @Observable final class Dictation {
    private var session: UUID?
    private var engine: AVAudioEngine?
    private var feed: AudioFeed?
    private var task: SFSpeechRecognitionTask?
    private var recognizer: SFSpeechRecognizer?
    private var timer: Task<Void,Never>?
    /// Finished sentences plus the one being spoken; a pause no longer drops what came before.
    private var transcript = DictationTranscript()
    var partial: String { transcript.text }
    var active: Bool { session != nil }
    var listening: Bool { engine != nil }
    private weak var store: AppStore?

    func toggle(_ store: AppStore) {
        if active { finishListening(); return }
        let id = UUID()
        self.store = store
        session = id
        Task {
            do {
                guard let speech = SFSpeechRecognizer(locale: Locale(identifier:"zh-CN")),
                      speech.supportsOnDeviceRecognition else { throw ClientError("未安装本机普通话识别，可在输入框使用 macOS 听写。") }
                let allowed = await withCheckedContinuation { result in
                    SFSpeechRecognizer.requestAuthorization { @Sendable in result.resume(returning: $0 == .authorized) }
                }
                guard session == id else { return }
                guard allowed, await AVCaptureDevice.requestAccess(for:.audio) else {
                    throw ClientError("请在系统设置 → 隐私与安全性中允许 Myteam 使用语音识别和麦克风。")
                }
                guard session == id else { return }
                guard NSApp.isActive else { stop(); return }
                let audio = AVAudioEngine()
                let source = audio.inputNode
                let format = source.outputFormat(forBus:0)
                guard format.sampleRate > 0, format.channelCount > 0 else { throw ClientError("找不到可用的麦克风。") }
                let input = AudioFeed()
                input.request.requiresOnDeviceRecognition = true
                input.request.shouldReportPartialResults = true
                input.request.addsPunctuation = true
                recognizer = speech
                feed = input
                engine = audio
                source.installTap(onBus:0, bufferSize:1024, format:format, block:input.append)
                task = speech.recognitionTask(with:input.request) { @Sendable [weak self] result, error in
                    let text = result?.bestTranscription.formattedString
                    let finished = result?.isFinal == true
                    // Metadata marks the end of an utterance; the next result starts a new transcription.
                    let endsUtterance = finished || result?.speechRecognitionMetadata != nil
                    let failed = error != nil
                    Task { @MainActor in
                        guard let self, self.session == id else { return }
                        if let text { self.transcript.update(text, endsUtterance: endsUtterance) }
                        if failed || finished {
                            self.stop(failed && self.partial.isEmpty ? "没有识别到语音，请检查普通话听写语言包，或使用系统听写。" : nil)
                        }
                    }
                }
                try audio.start()
                timer = Task { [weak self] in
                    do { try await Task.sleep(for:.seconds(60)) } catch { return }
                    if self?.session == id { self?.finishListening() }
                }
            } catch {
                if session == id { stop(error.localizedDescription) }
            }
        }
    }

    private func closeMicrophone() {
        engine?.stop()
        engine?.inputNode.removeTap(onBus:0)
        feed?.request.endAudio()
        engine = nil
        feed = nil
    }

    // Let the recognizer finish the last few words after releasing the microphone.
    private func finishListening() {
        guard let id = session, listening else { stop(); return }
        closeMicrophone()
        timer?.cancel()
        timer = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(2)) } catch { return }
            if self?.session == id { self?.stop() }
        }
    }

    func stop(_ message: String? = nil) {
        guard active else { return }
        session = nil
        timer?.cancel()
        closeMicrophone()
        task?.cancel()
        task = nil
        recognizer = nil
        if let store, !partial.isEmpty {
            store.draft = DictationTranscript.join(store.draft, partial)
        }
        transcript = DictationTranscript()
        if let message { store?.warning = message }
    }
}
