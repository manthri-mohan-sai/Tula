import AppIntents
import SwiftUI

/// Tula's Siri phrases and a way into its shortcuts. Phrases need no setup:
/// App Shortcuts are registered when the app is installed.
struct SiriShortcutsView: View {
    private struct Phrase: Identifiable {
        let title: String
        let icon: String
        let examples: [String]
        var id: String { title }
    }

    private let phrases = [
        Phrase(title: "Log an expense", icon: "indianrupeesign.circle.fill",
               examples: ["Log expense in Tula", "Spent in Tula"]),
        Phrase(title: "Today's spend", icon: "sun.max.fill",
               examples: ["How much have I spent today in Tula"]),
        Phrase(title: "This month's spend", icon: "chart.bar.fill",
               examples: ["How much have I spent this month in Tula"]),
    ]

    var body: some View {
        List {
            Section {
                SiriTipView(intent: LogExpenseIntent())
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }

            Section {
                ForEach(phrases) { phrase in
                    VStack(alignment: .leading, spacing: 6) {
                        Label(phrase.title, systemImage: phrase.icon)
                            .font(.tula(.body, weight: .medium))
                        ForEach(phrase.examples, id: \.self) { example in
                            Text("“\(example)”")
                                .font(.tula(.subheadline))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                Text("Say to Siri")
                    .font(.tula(.subheadline, weight: .medium))
            } footer: {
                Text("Siri asks for the details and logs it without opening Tula. Works from the Lock Screen and with AirPods.")
                    .font(.tula(.footnote))
            }

            Section {
                Label("Log Bank Transaction", systemImage: "building.columns.fill")
                    .font(.tula(.body, weight: .medium))
                Link("Learn how to set it up…", destination: TulaLegal.bankAlertsHelpURL)
                    .font(.tula(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.tulaBrandFallback)
                    .opensLegalPagesInApp()
            } header: {
                Text("Bank alerts")
                    .font(.tula(.subheadline, weight: .medium))
            } footer: {
                Text("A Shortcuts automation on your bank's messages logs each spend, read on this iPhone.")
                    .font(.tula(.footnote))
            }

            Section {
                ShortcutsLink()
                    .shortcutsLinkStyle(.automaticOutline)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            } footer: {
                Text("Opens Tula in the Shortcuts app, where you can add these to the Home Screen or an automation.")
                    .font(.tula(.footnote))
            }
        }
        .navigationTitle("Siri & Shortcuts")
        .navigationBarTitleDisplayMode(.inline)
    }
}
