#if DEBUG
import AVFoundation
import Speech
import SwiftData
import SwiftUI

/// Read 20 expenses aloud. Every engine hears the same recording, and its text is scored by the amount Tula reads from it.
struct VoiceTestView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query private var accounts: [Account]
    @Query private var categories: [Category]
    @Query private var merchantRules: [MerchantRule]
    @Query private var itemRules: [ItemRule]

    private struct Prompt { let text: String; let total: Double }
    private struct Answer { var text: String; var total: Double?; var failed = false }

    private static let prompts: [Prompt] = [
        Prompt(text: "Lunch 220 at Mayur club", total: 220),
        Prompt(text: "Petrol 500 using SBI", total: 500),
        Prompt(text: "Milk 60 and bread 40", total: 100),
        Prompt(text: "Spent 1250 on groceries at DMart", total: 1250),
        Prompt(text: "Auto 80", total: 80),
        Prompt(text: "Tea 15 and samosa 30", total: 45),
        Prompt(text: "Dinner 850 at Paradise using credit card", total: 850),
        Prompt(text: "Paid 350 for haircut", total: 350),
        Prompt(text: "Medicines 415 from Apollo", total: 415),
        Prompt(text: "Coffee 50", total: 50),
        Prompt(text: "Maid 2500", total: 2500),
        Prompt(text: "Recharge 299", total: 299),
        Prompt(text: "Eggs 90 and curd 35", total: 125),
        Prompt(text: "550 for shoes repair", total: 550),
        Prompt(text: "Cab 218 to the airport", total: 218),
        Prompt(text: "Biryani 280 from Swiggy", total: 280),
        Prompt(text: "Parking 40", total: 40),
        Prompt(text: "Water cans 60", total: 60),
        Prompt(text: "Movie tickets 640 using HDFC", total: 640),
        Prompt(text: "Vegetables 170 yesterday", total: 170),
    ]

    @State private var number = 0
    @State private var answers: [Int: [VoiceTestEngine: Answer]] = [:]
    @State private var listener: VoiceTestListener?
    @State private var recorder: AVAudioRecorder?
    @State private var status: String?
    /// How the expense sentences are coming along. Recording doesn't wait for them.
    @State private var teaching: String?
    @State private var problem: String?

    private var file: URL { FileManager.default.temporaryDirectory.appending(path: "voice-test.caf") }

    var body: some View {
        NavigationStack {
            List {
                Section("\(number + 1) of \(Self.prompts.count). Say it the way you normally would") {
                    Text(Self.prompts[number].text).font(.title2.weight(.semibold))
                    Button(recorder == nil ? "Record" : "Done") { recorder == nil ? record() : finish() }
                        .disabled(status != nil || listener == nil)
                    if let status { HStack { ProgressView(); Text(status) } }
                    if let teaching { Text(teaching).font(.footnote).foregroundStyle(.secondary) }
                    if let problem { Text(problem).foregroundStyle(.red) }
                    HStack {
                        Button("Back") { move(-1) }.disabled(number == 0)
                        Spacer()
                        Button("Next") { move(1) }.disabled(number == Self.prompts.count - 1)
                    }
                    .buttonStyle(.borderless)
                    .disabled(status != nil || recorder != nil)
                }
                if let heard = answers[number] {
                    Section("What each one heard") {
                        ForEach(VoiceTestEngine.allCases) { engine in
                            if let answer = heard[engine] { row(engine, answer) }
                        }
                    }
                }
                if !answers.isEmpty {
                    Section("Right amounts so far") {
                        ForEach(VoiceTestEngine.allCases) { LabeledContent($0.rawValue, value: score($0)) }
                        ShareLink("Share results", item: report)
                    }
                }
            }
            .navigationTitle("Voice Test")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { close() } } }
            .task { await prepare() }
        }
        .interactiveDismissDisabled(recorder != nil || status != nil)
    }

    private func row(_ engine: VoiceTestEngine, _ answer: Answer) -> some View {
        let right = isRight(answer, number)
        return VStack(alignment: .leading, spacing: 4) {
            Label(engine.rawValue, systemImage: right ? "checkmark.circle.fill" : answer.failed ? "minus.circle" : "xmark.circle.fill")
                .font(.footnote)
                .foregroundStyle(right ? Color.green : answer.failed ? Color.secondary : Color.red)
            Text(answer.text)
            if !answer.failed { Text("Tula reads \(amount(answer.total))").font(.footnote).foregroundStyle(.secondary) }
        }
    }

    // MARK: Steps

    private func prepare() async {
        guard listener == nil else { return }
        status = "Asking for the microphone"
        let speech = await withCheckedContinuation { done in SFSpeechRecognizer.requestAuthorization { @Sendable status in done.resume(returning: status) } }
        guard speech == .authorized, await AVAudioApplication.requestRecordPermission() else {
            status = nil
            problem = "Allow the microphone and speech recognition for Tula in Settings."
            return
        }
        var recent = FetchDescriptor<Expense>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        recent.fetchLimit = 500
        let shops = Array(Set(((try? context.fetch(recent)) ?? []).compactMap(\.merchant).filter { !$0.isEmpty })).sorted()
        let accountNames = accounts.filter { !$0.isArchived }.map(\.name)
        let made = VoiceTestListener(names: accountNames + categories.filter { !$0.isArchived }.map(\.name) + shops, shops: shops, accounts: accountNames)
        listener = made
        status = nil

        let started = Date()
        teaching = "Learning the expense sentences. You can start now; those two results join when it's done."
        do {
            try await made.teach()
            teaching = "Expense sentences ready (\(Int(Date().timeIntervalSince(started))) s)"
        } catch { teaching = "Expense sentences failed: \(error.localizedDescription)" }
    }

    private func record() {
        problem = nil
        do {
            // The same microphone settings as the app's own recorder.
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            let new = try AVAudioRecorder(url: file, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            ])
            guard new.record() else { throw VoiceTestError("The microphone did not start") }
            recorder = new
        } catch { problem = error.localizedDescription }
    }

    private func finish() {
        stopRecording()
        guard let listener else { return }
        let index = number, file = self.file
        Task {
            var heard: [VoiceTestEngine: Answer] = [:]
            for engine in VoiceTestEngine.allCases {
                status = engine.rawValue
                do {
                    let text = try await listener.hear(file, with: engine)
                    heard[engine] = Answer(text: text.isEmpty ? "(nothing)" : text, total: total(in: text))
                } catch { heard[engine] = Answer(text: error.localizedDescription, failed: true) }
                answers[index] = heard
            }
            status = nil
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func stopRecording() {
        recorder?.stop()
        recorder = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func move(_ step: Int) { problem = nil; number += step }

    private func close() {
        if recorder != nil { stopRecording(); try? FileManager.default.removeItem(at: file) }
        dismiss()
    }

    // MARK: Score

    private func total(in text: String) -> Double? {
        let drafts = ExpenseInterpreter(accounts: accounts, categories: categories, merchantRules: merchantRules,
                                        defaultAccount: accounts.first { !$0.isArchived }, itemRules: itemRules).interpret(text)
        return drafts.isEmpty ? nil : drafts.reduce(0) { $0 + $1.amount }
    }

    private func isRight(_ answer: Answer, _ index: Int) -> Bool { !answer.failed && answer.total == Self.prompts[index].total }

    private func score(_ engine: VoiceTestEngine) -> String {
        let given = answers.compactMap { index, heard in heard[engine].map { (index, $0) } }.filter { !$0.1.failed }
        return given.isEmpty ? "No answers" : "\(given.filter { isRight($0.1, $0.0) }.count) of \(given.count)"
    }

    private func amount(_ total: Double?) -> String { total.map { "₹" + $0.formatted(.number.grouping(.never)) } ?? "no amount" }

    private var report: String {
        let scores = VoiceTestEngine.allCases.map { "\($0.rawValue): \(score($0))" }
        let details = answers.keys.sorted().map { index in
            let lines = VoiceTestEngine.allCases.compactMap { engine in
                answers[index]?[engine].map { "  \(isRight($0, index) ? "OK" : "--") \(engine.rawValue): \($0.text) [\(amount($0.total))]" }
            }
            return (["\(index + 1). \(Self.prompts[index].text)"] + lines).joined(separator: "\n")
        }
        return (["Tula voice test", UIDevice.current.systemVersion, teaching ?? ""] + scores + details).joined(separator: "\n")
    }
}
#endif
