#if DEBUG
import AVFoundation
import Speech

/// The same recording, heard by each engine Tula could use. Test builds only; the app's own recorder is untouched.
nonisolated enum VoiceTestEngine: String, CaseIterable, Identifiable {
    case today = "Today (Apple server)"
    case onDevice = "On-device"
    case onDeviceTaught = "On-device + expense sentences"
    case dictationTaught = "iOS 26 dictation + expense sentences"
    case general = "iOS 26 general"

    var id: String { rawValue }
}

nonisolated struct VoiceTestError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// The recogniser can call back again after its answer. Only the first one counts.
@MainActor
private final class VoiceTestAnswer {
    private var continuation: CheckedContinuation<String, any Error>?
    /// Kept alive until it has answered.
    private var recognizer: SFSpeechRecognizer?

    init(_ continuation: CheckedContinuation<String, any Error>, from recognizer: SFSpeechRecognizer) {
        self.continuation = continuation
        self.recognizer = recognizer
    }

    @discardableResult
    func give(_ result: Result<String, any Error>) -> Bool {
        guard let continuation else { return false }
        self.continuation = nil
        recognizer = nil
        continuation.resume(with: result)
        return true
    }
}

@MainActor
final class VoiceTestListener {
    private let locale = Locale(identifier: "en-IN")
    private let names: [String]
    private let trainer: VoiceTestTrainer
    private var taught: SFSpeechLanguageModel.Configuration?

    /// - Parameter names: what Tula already hints to Apple today: accounts, categories and shops.
    init(names: [String], shops: [String], accounts: [String]) {
        self.names = Array(names.prefix(100))
        trainer = VoiceTestTrainer(locale: locale, shops: shops, accounts: accounts)
    }

    /// Builds the model from the expense sentences. Can take minutes, so it runs beside the test, off the main thread.
    func teach() async throws {
        let trainer = trainer
        taught = try await Task.detached { try await trainer.build() }.value
    }

    func hear(_ file: URL, with engine: VoiceTestEngine) async throws -> String {
        switch engine {
        case .today: return try await recognize(file, onDevice: false, model: nil)
        case .onDevice: return try await recognize(file, onDevice: true, model: nil)
        case .onDeviceTaught: return try await recognize(file, onDevice: true, model: try taughtModel())
        case .dictationTaught:
            guard #available(iOS 26, *) else { throw VoiceTestError("Needs iOS 26") }
            return try await dictate(file, model: try taughtModel())
        case .general:
            guard #available(iOS 26, *) else { throw VoiceTestError("Needs iOS 26") }
            return try await transcribe(file)
        }
    }

    private func taughtModel() throws -> SFSpeechLanguageModel.Configuration {
        guard let taught else { throw VoiceTestError("Not ready: still learning the expense sentences") }
        return taught
    }

    // MARK: The engine Tula uses today

    private func recognize(_ file: URL, onDevice: Bool, model: SFSpeechLanguageModel.Configuration?) async throws -> String {
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else { throw VoiceTestError("Not available") }
        if onDevice, !recognizer.supportsOnDeviceRecognition { throw VoiceTestError("No on-device model for \(locale.identifier)") }
        let request = SFSpeechURLRecognitionRequest(url: file)
        request.shouldReportPartialResults = false
        request.taskHint = .dictation
        request.addsPunctuation = true
        request.requiresOnDeviceRecognition = onDevice
        request.contextualStrings = names
        request.customizedLanguageModel = model

        return try await withCheckedThrowingContinuation { continuation in
            let answer = VoiceTestAnswer(continuation, from: recognizer)
            let task = recognizer.recognitionTask(with: request) { @Sendable result, error in
                let text = result?.isFinal == true ? result?.bestTranscription.formattedString : nil
                Task { @MainActor in
                    if let text { answer.give(.success(text)) } else if let error { answer.give(.failure(error)) }
                }
            }
            Task {
                try? await Task.sleep(for: .seconds(20))
                if answer.give(.failure(VoiceTestError("No answer in 20 seconds"))) { task.cancel() }
            }
        }
    }

    // MARK: iOS 26

    @available(iOS 26, *)
    private func dictate(_ file: URL, model: SFSpeechLanguageModel.Configuration) async throws -> String {
        guard let spoken = await DictationTranscriber.supportedLocale(equivalentTo: locale) else { throw VoiceTestError("No \(locale.identifier)") }
        let transcriber = DictationTranscriber(locale: spoken, contentHints: [.shortForm, .customizedLanguage(modelConfiguration: model)],
                                               transcriptionOptions: [.punctuation], reportingOptions: [], attributeOptions: [])
        let heard = Task {
            var text = ""
            for try await result in transcriber.results { text += String(result.text.characters) }
            return text
        }
        return try await analyze(file, with: transcriber, hinting: names, heard, locale: spoken)
    }

    @available(iOS 26, *)
    private func transcribe(_ file: URL) async throws -> String {
        guard SpeechTranscriber.isAvailable, let spoken = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw VoiceTestError("Not available on this iPhone")
        }
        let transcriber = SpeechTranscriber(locale: spoken, transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
        let heard = Task {
            var text = ""
            for try await result in transcriber.results { text += String(result.text.characters) }
            return text
        }
        return try await analyze(file, with: transcriber, hinting: [], heard, locale: spoken)
    }

    @available(iOS 26, *)
    private func analyze(_ file: URL, with module: any SpeechModule, hinting words: [String], _ heard: Task<String, any Error>, locale spoken: Locale) async throws -> String {
        let analyzer = SpeechAnalyzer(modules: [module])
        do {
            if let download = try await AssetInventory.assetInstallationRequest(supporting: [module]) { try await download.downloadAndInstall() }
            if !words.isEmpty {
                let context = AnalysisContext()
                context.contextualStrings[.general] = words
                try await analyzer.setContext(context)
            }
            if let end = try await analyzer.analyzeSequence(from: AVAudioFile(forReading: file)) {
                try await analyzer.finalizeAndFinish(through: end)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            heard.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
        let text = try await heard.value.trimmingCharacters(in: .whitespacesAndNewlines)
        // Another English would explain a poor result, so it is shown.
        return spoken.identifier(.bcp47) == locale.identifier(.bcp47) ? text : "[\(spoken.identifier(.bcp47))] \(text)"
    }
}

/// Teaches Apple's recogniser how an expense sounds, so "lunch 220" is likelier than "launch T20".
nonisolated struct VoiceTestTrainer: Sendable {
    let locale: Locale
    let shops: [String]
    let accounts: [String]

    private static let items = [
        "lunch", "dinner", "breakfast", "tea", "coffee", "chai", "snacks", "biryani", "idli", "dosa", "milk", "bread", "eggs", "curd", "rice", "vegetables",
        "fruits", "groceries", "petrol", "diesel", "auto", "cab", "metro", "parking", "toll", "medicines", "haircut", "recharge", "rent", "maid", "laundry",
        "movie", "shoes", "shirt", "gift", "electricity bill", "water bill", "courier", "paneer", "chicken", "ice cream", "juice",
    ]
    private static let usualShops = ["DMart", "Swiggy", "Zomato", "Reliance", "BigBasket", "Apollo Pharmacy", "Ratnadeep", "Udupi", "the club", "the office canteen"]
    private static let usualAccounts = ["SBI", "HDFC", "ICICI", "Axis", "cash", "UPI", "Google Pay", "PhonePe", "credit card"]

    func build() async throws -> SFSpeechLanguageModel.Configuration {
        let folder = FileManager.default.temporaryDirectory.appending(path: "VoiceTest", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let samples = folder.appending(path: "samples.bin")
        try await sentences().export(to: samples)
        let configuration = SFSpeechLanguageModel.Configuration(languageModel: folder.appending(path: "model"), vocabulary: folder.appending(path: "words"))
        try await SFSpeechLanguageModel.prepareCustomLanguageModel(for: samples, clientIdentifier: "com.app.Tula.voicetest", configuration: configuration)
        return configuration
    }

    private func sentences() -> SFCustomLanguageModelData {
        let amounts = Array(stride(from: 10, through: 990, by: 10)) + Array(stride(from: 15, through: 95, by: 10)) + Array(stride(from: 1000, through: 9500, by: 500))
        let classes: [String: [String]] = [
            "item": Self.items,
            // Both ways, as it isn't documented whether the model hears "220" or "two twenty".
            "amount": amounts.map { String($0) } + amounts.flatMap(Self.spoken),
            "shop": Array(Set(shops + Self.usualShops)).sorted(),
            "account": Array(Set(accounts + Self.usualAccounts)).sorted(),
        ]
        return SFCustomLanguageModelData(locale: locale, identifier: "com.app.Tula.voicetest", version: "1") {
            SFCustomLanguageModelData.PhraseCountsFromTemplates(classes: classes) {
                SFCustomLanguageModelData.TemplatePhraseCountGenerator.Template("<item> <amount>", count: 2000)
                SFCustomLanguageModelData.TemplatePhraseCountGenerator.Template("<amount> for <item>", count: 1500)
                SFCustomLanguageModelData.TemplatePhraseCountGenerator.Template("<item> <amount> at <shop>", count: 2000)
                SFCustomLanguageModelData.TemplatePhraseCountGenerator.Template("<item> <amount> using <account>", count: 1000)
                SFCustomLanguageModelData.TemplatePhraseCountGenerator.Template("spent <amount> on <item>", count: 1000)
                SFCustomLanguageModelData.TemplatePhraseCountGenerator.Template("paid <amount> for <item> at <shop> using <account>", count: 1000)
                SFCustomLanguageModelData.TemplatePhraseCountGenerator.Template("<item> <amount> and <item> <amount>", count: 1000)
            }
        }
    }

    /// 220 → "two hundred twenty", and "two twenty" as it is usually said.
    private static func spoken(_ n: Int) -> [String] {
        let units = ["", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen",
                     "sixteen", "seventeen", "eighteen", "nineteen"]
        let tens = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]
        func small(_ n: Int) -> String { n < 20 ? units[n] : [tens[n / 10], units[n % 10]].filter { !$0.isEmpty }.joined(separator: " ") }
        func hundreds(_ n: Int) -> [String] {
            guard n >= 100 else { return [small(n)] }
            let rest = small(n % 100)
            return rest.isEmpty ? ["\(units[n / 100]) hundred"] : ["\(units[n / 100]) hundred \(rest)", "\(units[n / 100]) \(rest)"]
        }
        guard n >= 1000 else { return hundreds(n) }
        let rest = n % 1000 == 0 ? "" : " " + hundreds(n % 1000)[0]
        return ["\(units[n / 1000]) thousand\(rest)"]
    }
}
#endif
