import Foundation
import Speech
import AVFoundation
import Combine

/// Live speech-to-text engine for dictating expenses.
///
/// This is the **capture** stage of voice logging: audio → text. The text it
/// produces is then handed to the parser stage (rule parser + LLM) which turns
/// it into a structured expense. Because the parser only ever sees this text —
/// never the audio — the accuracy of this stage is the ceiling on everything
/// downstream. A dropped amount here can't be recovered later.
///
/// ## Design goals (rewrite, iOS 18 floor)
///
/// 1. **Adaptive recognition.** Prefer Apple's *server* recognizer (markedly
///    more accurate, same engine as Dictation) and fall back to the on-device
///    model automatically when offline / when the network path errors. The
///    previous implementation forced on-device unconditionally, which is both
///    less accurate and silently broken when the locale's on-device asset
///    isn't installed.
///
/// 2. **Race-free.** Every async recognition callback is tagged with the
///    `generation` it belongs to. `stop()` (and each `start()`) bumps the
///    generation, so any in-flight or queued callback from a prior session is
///    a single-line no-op. This replaces the previous design's scattered
///    `guard isRecording` patches, each of which only covered one specific
///    race window.
///
/// 3. **No partial-result flicker.** "Clear" intent phrases ("scratch that")
///    are stripped only against *finalized* text — never against the volatile
///    live partial, which the recognizer freely revises. Finalized text is
///    immutable, so the visible transcript only ever grows or is cleared by a
///    real correction phrase; it never wipes-then-restores under the user.
///
/// 4. **Survives interruptions.** A phone call, Siri, or an unplugged headset
///    used to silently kill the audio session mid-sentence. We now observe
///    interruption / route-change notifications and end the session cleanly
///    with a user-visible message instead of appearing to "just stop working".
///
/// 5. **Two engines on iOS 26.** `GeneralListener` hears the same audio and leads, as it is better at amounts.
///    This recogniser, which knows the person's names, becomes the second opinion in `alternatives`.
///
/// The processed transcript is the public `transcript` property. Consumers
/// (QuickLogBar) bind to it and treat it as the user's input.
@MainActor
final class SpeechRecognizer: ObservableObject {

    @Published private(set) var transcript: String = ""
    /// The end of `transcript` that can still change: heard, but not checked yet. Empty once every word is settled.
    @Published private(set) var unsettled: String = ""
    @Published private(set) var isRecording: Bool = false
    @Published private(set) var permissionDenied: Bool = false
    @Published var errorMessage: String?

    /// Normalized audio level (0.0–1.0) derived from mic RMS amplitude.
    /// Updated ~43 times/sec (1024 samples at 44.1 kHz). Smoothed with
    /// exponential moving average for organic visual feel. Drives the
    /// voice overlay's dynamic waveform.
    @Published private(set) var audioLevel: CGFloat = 0

    /// Contextual phrases that bias recognition toward the user's vocabulary —
    /// merchant names, account names, category names, learned corrections.
    /// Set by the caller before `start()`. Injected into every request via
    /// `contextualStrings` so the recognizer prefers "Sagar Ratna" over
    /// "sugar rata" when audio is ambiguous. The caller priority-orders and caps
    /// the list (accounts/categories first, merchants fill the rest).
    var contextualPhrases: [String] = []

    private let speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private let audioEngine = AVAudioEngine()
    private let locale: Locale
    private let feed = VoiceAudioFeed()
    private var general: (any VoiceListener)?

    /// Between "Done" and the last words: the microphone is off, but text still arrives.
    private var isFinishing = false
    private var hasOwnFinalText = false

    /// Monotonic session token. Bumped on every `start()` and `stop()`. Each
    /// recognition callback captures the generation it was created under and
    /// bails immediately if it no longer matches — the single, central guard
    /// against stale callbacks corrupting state after a stop/restart.
    private var generation = 0

    /// Finalized transcript so far, with "clear" intents already applied.
    /// Append-only across a session except when an intent phrase clears it.
    /// Immutable per-segment: once recognition finalizes a chunk it lands here
    /// and is never revised, which is what keeps the UI from flickering.
    private var committedText = ""

    /// The live, still-being-revised partial from the active task. Shown raw
    /// (no intent stripping) and replaced wholesale on every partial result.
    private var volatilePartial = ""

    /// Adaptive-recognition state. We start each session preferring the server
    /// recognizer (`false`). If a task errors before producing any text and an
    /// on-device model exists, we flip this and restart once — covering the
    /// offline / no-network case without the user noticing.
    private var requireOnDevice = false
    private var didFallBackToOnDevice = false

    /// Interruption / route-change observers, removed on deinit.
    private var sessionObservers: [NSObjectProtocol] = []

    /// What else the recogniser heard for the last segment, and the text before it.
    private var segmentAlternates: [String] = []
    private var textBeforeSegment = ""

    /// Whole transcripts as the recogniser's other guesses would have them, best first. Read after `stop()`.
    /// "fifteen" against "fifty" only shows up here.
    /// With two engines it is what this one heard, unless it lost part of the entry, as it can offline after a pause.
    var alternatives: [String] {
        guard generalText.isEmpty else {
            let words = { (text: String) in text.split(separator: " ").count }
            return committedText.isEmpty || words(committedText) * 2 < words(generalText) ? [] : [committedText]
        }
        return segmentAlternates.map { Self.processForIntents(textBeforeSegment.isEmpty ? $0 : textBeforeSegment + " " + $0) }
    }

    /// Trigger phrases that clear everything up to and including themselves.
    /// Whole-phrase, case-insensitive. Applied only to finalized text.
    /// "Scratch that" and "no wait" are not here: the parser takes back only
    /// the last expense or figure, not everything said so far.
    private static let clearTriggers: [String] = [
        "clear it", "clear that", "never mind", "nevermind",
        "start over", "ignore that", "forget that", "erase that"
    ]

    init(locale: Locale = Locale(identifier: "en-IN")) {
        self.locale = locale
        self.speechRecognizer = SFSpeechRecognizer(locale: locale)
            ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        registerSessionObservers()
    }

    deinit {
        for token in sessionObservers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    // MARK: - Authorization

    func requestAuthorization() async -> Bool {
        let speechStatus = await withCheckedContinuation { (cont: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { status in cont.resume(returning: status) }
        }
        guard speechStatus == .authorized else {
            permissionDenied = true
            return false
        }

        let micGranted = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            AVAudioApplication.requestRecordPermission { granted in cont.resume(returning: granted) }
        }
        permissionDenied = !micGranted
        return micGranted
    }

    // MARK: - Recording lifecycle

    func start() {
        // Tear down any prior session first; this also bumps the generation so
        // stale callbacks from a previous run are neutralized.
        stop()

        // New session.
        generation &+= 1
        transcript = ""
        unsettled = ""
        committedText = ""
        volatilePartial = ""
        segmentAlternates = []
        textBeforeSegment = ""
        errorMessage = nil
        requireOnDevice = false
        didFallBackToOnDevice = false
        general = nil
        isFinishing = false
        feed.reset()

        guard let recognizer = speechRecognizer, recognizer.isAvailable else {
            errorMessage = "Speech recognizer unavailable."
            return
        }

        // The microphone opens before the tone, so words said right away are heard.
        Haptics.tap()
        beginRecordingSession()
        if isRecording { SoundEffects.voiceStart() }
    }

    /// Configures the audio session, installs the mic tap, and starts the
    /// first recognition task. The audio engine then runs continuously for the
    /// whole session — recognition tasks are restarted under it without ever
    /// stopping the engine, so no audio is dropped at task boundaries.
    private func beginRecordingSession() {
        let audioSession = AVAudioSession.sharedInstance()
        do {
            // `.record`: we only capture here (start/end tones play outside the
            // active window). `.measurement` is Apple's recommended mode for
            // speech recognition. `.duckOthers` lowers background audio so the
            // mic hears the user. We deliberately do NOT opt into Bluetooth
            // HFP — its narrowband (8–16 kHz) audio recognizes worse than the
            // built-in mic, so letting the system pick the wired/built-in route
            // yields more accurate transcription.
            try audioSession.setCategory(.record,
                                         mode: .measurement,
                                         options: .duckOthers)
            // The start tone plays while the microphone is already open.
            try? audioSession.setAllowHapticsAndSystemSoundsDuringRecording(true)
            try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            errorMessage = "Couldn't use the microphone. Another app, like a call, may be using it."
            return
        }

        let inputNode = audioEngine.inputNode
        let recordingFormat = inputNode.outputFormat(forBus: 0)

        // Guard against a degenerate input format (0 sample rate / 0 channels),
        // which happens when no usable input route exists. Installing a tap
        // with such a format throws an exception that would crash the app.
        guard recordingFormat.sampleRate > 0, recordingFormat.channelCount > 0 else {
            errorMessage = "No microphone input available."
            teardownAudio(deactivateSession: true)
            return
        }

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { [weak self, feed] buffer, _ in
            // The tap runs on a realtime audio thread. The feed is thread-safe
            // and keeps the audio while one task ends and the next begins.
            feed.append(buffer)

            // Compute RMS amplitude for dynamic waveform visualization.
            guard let channelData = buffer.floatChannelData?[0] else { return }
            let frameLength = Int(buffer.frameLength)
            var sum: Float = 0
            for i in 0..<frameLength {
                let sample = channelData[i]
                sum += sample * sample
            }
            let rms = sqrt(sum / Float(max(frameLength, 1)))
            // Map to 0–1 range. Voice RMS is typically 0.01–0.15; we
            // compress with a power curve so quiet speech still registers.
            let normalized = CGFloat(min(1.0, pow(Double(rms) * 8.0, 0.6)))
            DispatchQueue.main.async {
                guard let self else { return }
                // Exponential moving average for smooth animation
                self.audioLevel = self.audioLevel * 0.3 + normalized * 0.7
            }
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            errorMessage = "Couldn't start recording. Try again, or type the expense instead."
            teardownAudio(deactivateSession: true)
            return
        }

        isRecording = true
        startRecognitionTask()
        startGeneral()
    }

    /// Spins up a fresh recognition task against the running audio engine.
    /// Called once from `beginRecordingSession()` and re-invoked whenever the
    /// system finalizes the current task (a pause, or the server's segment
    /// limit) so capture continues seamlessly.
    private func startRecognitionTask() {
        guard let recognizer = speechRecognizer, isRecording else { return }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        if #available(iOS 16.0, *) {
            // Let the recognizer insert punctuation. Cleaner text → better
            // downstream parsing, and a more natural live preview.
            request.addsPunctuation = true
        }

        // Adaptive: use the server recognizer when possible (higher accuracy),
        // only forcing on-device after a network-class failure or when the
        // device has no server path. `requireOnDevice` is flipped by the
        // fallback logic below.
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = requireOnDevice
        } else {
            request.requiresOnDeviceRecognition = false
        }

        // Bias recognition toward the user's vocabulary. The caller has already
        // priority-ordered and capped the list; pass it through as-is.
        if !contextualPhrases.isEmpty {
            request.contextualStrings = contextualPhrases
        }

        recognitionRequest = request
        feed.send(to: request)

        // Capture the generation this task belongs to. Every branch of the
        // callback checks it before mutating state.
        let gen = generation

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }

            if let result {
                if result.isFinal { self.feed.hold(after: request) }
                let text = result.bestTranscription.formattedString
                let isFinal = result.isFinal
                let alternates = result.transcriptions.dropFirst().prefix(4).map(\.formattedString)
                Task { @MainActor in
                    guard self.generation == gen, self.isRecording || self.isFinishing else { return }
                    if !text.isEmpty { self.segmentAlternates = alternates }
                    if isFinal {
                        self.commit(segment: text)
                        self.volatilePartial = ""
                        self.refreshTranscript()
                        // Continue capturing — start the next task seamlessly.
                        if self.isFinishing { self.hasOwnFinalText = true } else { self.startRecognitionTask() }
                    } else {
                        self.volatilePartial = text
                        self.refreshTranscript()
                    }
                }
            }

            if let error {
                Task { @MainActor in
                    guard self.generation == gen else { return }
                    guard self.isRecording else { self.hasOwnFinalText = true; return }
                    self.handleRecognitionError(error)
                }
            }
        }
    }

    /// Handles a recognition task error. The key recovery path: if we were
    /// using the server recognizer, nothing has been transcribed yet, and an
    /// on-device model exists, transparently retry on-device (offline case).
    /// Otherwise end the session, preserving whatever was already committed.
    private func handleRecognitionError(_ error: Error) {
        let canFallBack = !requireOnDevice
            && !didFallBackToOnDevice
            && committedText.isEmpty
            && (speechRecognizer?.supportsOnDeviceRecognition ?? false)

        if canFallBack {
            // Flip to on-device and restart the task under the still-running
            // audio engine. The user never sees the hiccup.
            didFallBackToOnDevice = true
            requireOnDevice = true
            recognitionTask?.cancel()
            recognitionTask = nil
            recognitionRequest = nil
            startRecognitionTask()
            return
        }

        // The other engine is still listening, so the entry goes on without this one.
        if let general, !general.hasFailed {
            recognitionTask = nil
            return
        }

        // Unrecoverable. If we already captured text, keep it and end quietly;
        // only surface an error when the session produced nothing usable.
        if committedText.isEmpty && volatilePartial.isEmpty {
            errorMessage = "Couldn't hear that. Try again."
        }
        finish(playEndCue: false)
    }

    /// Starts the second engine, where there is one. The feed keeps the audio until it is ready.
    private func startGeneral() {
        general = nil
        guard #available(iOS 26, *) else { return }
        feed.expectGeneral()
        let gen = generation, microphone = audioEngine.inputNode.outputFormat(forBus: 0)
        Task {
            let made = await GeneralListener.make(locale: locale, microphone: microphone)
            guard generation == gen, isRecording else { made?.listener.cancel(); return }
            made?.listener.onChange = { [weak self] in
                guard let self else { return }
                refreshTranscript()
                // Both engines are gone: end here with what there is.
                if isRecording, recognitionTask == nil, self.general?.hasFailed == true { finish(playEndCue: false) }
            }
            general = made?.listener
            feed.sendGeneral(to: made?.hear)
        }
    }

    /// Longest wait for the last words after "Done".
    private static let finalWordsLimit: TimeInterval = 1.2

    /// Turns the microphone off and waits briefly for the engines to settle the last words, which is often the amount
    /// or the shop. After the limit, the live text is used as it stands.
    /// - Returns: false when it was stopped or restarted meanwhile, so there is nothing to process.
    func finishListening() async -> Bool {
        guard isRecording else { return true }
        let gen = generation
        isFinishing = true
        isRecording = false
        audioLevel = 0
        hasOwnFinalText = recognitionTask == nil
        stopMicrophone()
        SoundEffects.voiceEnd()
        recognitionRequest?.endAudio()
        general?.finish()

        let deadline = Date.now.addingTimeInterval(Self.finalWordsLimit)
        while Date.now < deadline, generation == gen, !(hasOwnFinalText && general?.isFinished ?? true) {
            try? await Task.sleep(for: .milliseconds(40))
        }
        guard generation == gen else { return false }
        finish(playEndCue: false)
        return true
    }

    /// Public stop — user tapped the stop control. Plays the end cue.
    func stop() {
        finish(playEndCue: isRecording)
    }

    /// Clears the transcript without stopping recording. Used by the voice
    /// overlay's explicit Clear button — distinct from the natural-language
    /// clear intents ("scratch that") that operate on finalized segments.
    func clearTranscript() {
        committedText = ""
        volatilePartial = ""
        segmentAlternates = []
        textBeforeSegment = ""
        general?.cancel()
        general = nil
        refreshTranscript()
        // Restart the recognition task so the recognizer's internal audio
        // buffer is flushed — otherwise the next partial result will carry
        // the full transcription from before the clear, re-surfacing it.
        guard isRecording else { return }

        // CRITICAL: bump the generation BEFORE cancelling. Cancelling a task
        // fires its callback with a cancellation error; without a generation
        // bump that callback still matches (`generation == gen`, isRecording
        // true) and — because we just emptied `committedText` — trips the
        // on-device fallback in `handleRecognitionError`, which cancels and
        // restarts a SECOND task. Two tasks then race on one request and
        // recognition silently dies until the overlay is reopened. Bumping
        // the generation neutralises every stale callback, exactly like
        // start()/stop()/finish() do.
        generation &+= 1
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        startGeneral()
        startRecognitionTask()
    }

    /// Centralized teardown. Bumps the generation (neutralizing every pending
    /// callback), stops audio, and optionally plays the end cue + runs the
    /// one-shot AI cleanup on the finalized transcript.
    private func finish(playEndCue: Bool) {
        let wasRecording = isRecording

        // Invalidate all in-flight callbacks atomically.
        generation &+= 1
        isRecording = false
        isFinishing = false
        audioLevel = 0
        // Its text stays: the entry is read from it.
        general?.cancel()

        teardownAudio(deactivateSession: wasRecording)

        if wasRecording {
            SoundEffects.voiceEnd()
            Haptics.tap()
        }

        // Fold any trailing live partial into the committed text so nothing
        // the user said right before stopping is lost.
        if !volatilePartial.isEmpty {
            commit(segment: volatilePartial)
            volatilePartial = ""
            refreshTranscript()
        }
    }

    /// Stops the audio engine and recognition task. Safe to call repeatedly.
    private func teardownAudio(deactivateSession: Bool) {
        if deactivateSession { stopMicrophone() }
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionRequest = nil
        recognitionTask = nil
        feed.reset()
    }

    private func stopMicrophone() {
        // The tap is there even when the engine failed to start.
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        // Deactivate BEFORE any end cue so the tone routes through normal
        // media output rather than being suppressed by the recording mode.
        try? AVAudioSession.sharedInstance().setActive(
            false, options: .notifyOthersOnDeactivation
        )
    }

    // MARK: - Transcript assembly

    /// Append a finalized segment to `committedText`, applying clear-intent
    /// phrases across the *combined* finalized text. Operating only on
    /// finalized (immutable) text means intent stripping can never flicker.
    private func commit(segment: String) {
        let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        textBeforeSegment = committedText
        let merged = committedText.isEmpty ? trimmed : committedText + " " + trimmed
        committedText = Self.processForIntents(merged)
    }

    /// Recompute the published transcript from committed text + the live
    /// partial. Single source of truth — `transcript` is never written
    /// directly anywhere else.
    private func refreshTranscript() {
        guard generalText.isEmpty else {
            transcript = generalText
            unsettled = general?.partial ?? ""
            return
        }
        let live = volatilePartial.trimmingCharacters(in: .whitespacesAndNewlines)
        unsettled = live
        if live.isEmpty {
            transcript = committedText
        } else if committedText.isEmpty {
            transcript = live
        } else {
            transcript = committedText + " " + live
        }
    }

    /// What the general engine heard. Empty when there is none, so this recogniser leads.
    private var generalText: String {
        guard let general, !general.hasFailed else { return "" }
        return [Self.processForIntents(general.settled), general.partial].filter { !$0.isEmpty }.joined(separator: " ")
    }

    // MARK: - Interruptions & route changes

    /// Observe audio-session interruptions (calls, Siri) and route changes
    /// (headset unplugged). Any of these can render the mic dead mid-session;
    /// we end cleanly and tell the user rather than appearing to hang.
    private func registerSessionObservers() {
        let center = NotificationCenter.default

        let interruption = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil, queue: .main
        ) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw),
                  type == .began else { return }
            // Registered with `queue: .main`, so the block runs on the main
            // actor — assert it rather than deferring through a Task.
            MainActor.assumeIsolated {
                guard let self, self.isRecording else { return }
                self.errorMessage = "Recording interrupted."
                self.finish(playEndCue: false)
            }
        }

        let routeChange = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil, queue: .main
        ) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: raw),
                  reason == .oldDeviceUnavailable else { return }
            MainActor.assumeIsolated {
                guard let self, self.isRecording else { return }
                self.finish(playEndCue: false)
            }
        }

        sessionObservers = [interruption, routeChange]
    }

    // MARK: - Intent processing

    /// Strip "clear" intent phrases. Finds the LAST occurrence of any trigger
    /// and discards everything up to and including it. Chains naturally:
    /// "X scratch that Y never mind Z" reduces to "Z". Applied only to
    /// finalized text by `commit(segment:)`.
    static func processForIntents(_ raw: String) -> String {
        var result = raw
        var didTrim = true
        while didTrim {
            didTrim = false
            for trigger in clearTriggers {
                if let range = result.range(of: trigger, options: [.caseInsensitive, .backwards]) {
                    result = String(result[range.upperBound...])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    didTrim = true
                    break
                }
            }
        }
        return result
    }
}
