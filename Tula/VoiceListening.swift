import AVFoundation
import Speech

/// Hands the microphone's audio to whoever is listening. Nothing is lost while a listener is being replaced or is still
/// getting ready: the audio waits and is handed over first. Called from the audio thread and the main thread.
nonisolated final class VoiceAudioFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var waiting: [AVAudioPCMBuffer] = []
    private var general: (@Sendable (AVAudioPCMBuffer) -> Void)?
    private var waitingForGeneral: [AVAudioPCMBuffer]?
    /// About ten seconds. Past that the listener isn't coming.
    private let mostWaiting = 450

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.withLock {
            if let request { request.append(buffer) } else if waiting.count < mostWaiting { waiting.append(buffer) }
            if let general { general(buffer) }
            else if let held = waitingForGeneral { waitingForGeneral = held.count < mostWaiting ? held + [buffer] : nil }
        }
    }

    func send(to new: SFSpeechAudioBufferRecognitionRequest) {
        lock.withLock {
            waiting.forEach(new.append)
            waiting = []
            request = new
        }
    }

    /// The request is finished: keep what comes until there is another.
    func hold(after finished: SFSpeechAudioBufferRecognitionRequest) {
        lock.withLock { if request === finished { request = nil } }
    }

    func expectGeneral() { lock.withLock { general = nil; waitingForGeneral = [] } }

    /// - Parameter listener: nil when there is none after all.
    func sendGeneral(to listener: (@Sendable (AVAudioPCMBuffer) -> Void)?) {
        lock.withLock {
            if let listener { waitingForGeneral?.forEach(listener) }
            waitingForGeneral = nil
            general = listener
        }
    }

    func reset() { lock.withLock { request = nil; waiting = []; general = nil; waitingForGeneral = nil } }
}

/// A second engine hearing the same words.
@MainActor
protocol VoiceListener: AnyObject {
    /// Settled text, and the part that can still change.
    var settled: String { get }
    var partial: String { get }
    var hasFailed: Bool { get }
    /// No more text will come.
    var isFinished: Bool { get }
    var onChange: () -> Void { get set }
    func finish()
    func cancel()
}

/// Apple's general transcriber, on the phone. In the first voice test it heard amounts better than dictation, but names
/// worse, as it can't be told the person's shops and accounts. So the two listen together.
@available(iOS 26, *)
@MainActor
final class GeneralListener: VoiceListener {
    private(set) var settled = ""
    private(set) var partial = ""
    private(set) var hasFailed = false
    private(set) var isFinished = false
    var onChange: () -> Void = {}

    private let transcriber: SpeechTranscriber
    private let analyzer: SpeechAnalyzer
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private var reading: Task<Void, Never>?
    private var isCancelled = false
    private static var download: Task<Void, Never>?

    /// Nil when this phone or language has no such transcriber, or its files are still downloading. Dictation then works alone.
    static func make(locale: Locale, microphone: AVAudioFormat) async -> (listener: GeneralListener, hear: @Sendable (AVAudioPCMBuffer) -> Void)? {
        guard SpeechTranscriber.isAvailable, let spoken = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { return nil }
        let transcriber = SpeechTranscriber(locale: spoken, transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: [])
        do {
            if let missing = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                if download == nil { download = Task { try? await missing.downloadAndInstall(); download = nil } }
                return nil
            }
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]),
                  let converter = VoiceAudioConverter(from: microphone, to: format) else { return nil }
            let (stream, input) = AsyncStream.makeStream(of: AnalyzerInput.self)
            let listener = GeneralListener(transcriber, input)
            try await listener.analyzer.start(inputSequence: stream)
            return (listener, { @Sendable buffer in if let converted = converter.convert(buffer) { input.yield(AnalyzerInput(buffer: converted)) } })
        } catch { return nil }
    }

    private init(_ transcriber: SpeechTranscriber, _ input: AsyncStream<AnalyzerInput>.Continuation) {
        self.transcriber = transcriber
        self.input = input
        analyzer = SpeechAnalyzer(modules: [transcriber])
        reading = Task { [weak self] in
            do { for try await result in transcriber.results { self?.take(String(result.text.characters), isFinal: result.isFinal) } }
            catch { self?.fail() }
            self?.isFinished = true
        }
    }

    private func take(_ text: String, isFinal: Bool) {
        guard !isCancelled else { return }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if isFinal {
            settled = [settled, text].filter { !$0.isEmpty }.joined(separator: " ")
            partial = ""
        } else { partial = text }
        onChange()
    }

    private func fail() {
        guard !isCancelled else { return }
        hasFailed = true
        onChange()
    }

    func finish() {
        input.finish()
        let analyzer = analyzer
        Task { try? await analyzer.finalizeAndFinishThroughEndOfInput() }
    }

    func cancel() {
        guard !isCancelled else { return }
        isCancelled = true
        input.finish()
        reading?.cancel()
        let analyzer = analyzer
        Task { await analyzer.cancelAndFinishNow() }
    }
}

/// The analyzer does not convert audio itself. Used only from the feed, one buffer at a time.
nonisolated private final class VoiceAudioConverter: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let format: AVAudioFormat

    init?(from microphone: AVAudioFormat, to format: AVAudioFormat) {
        guard let converter = AVAudioConverter(from: microphone, to: format) else { return nil }
        converter.primeMethod = .none
        self.converter = converter
        self.format = format
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let room = AVAudioFrameCount((Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate).rounded(.up)) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: room) else { return nil }
        // The converter asks for input before this call returns, never later.
        nonisolated(unsafe) var given = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, state in
            guard !given else { state.pointee = .noDataNow; return nil }
            given = true
            state.pointee = .haveData
            return buffer
        }
        return status == .error || output.frameLength == 0 ? nil : output
    }
}
