import SwiftUI
import SwiftData

/// Gallery view showing all expenses that have receipt images attached.
/// Organized by month with search. Tapping a thumbnail opens the expense
/// in AddExpenseView for viewing/editing.
struct ReceiptGalleryView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    /// Pushed onto another stack (Settings): no stack of its own, and the system back replaces Done.
    private let pushed: Bool

    init(pushed: Bool = false) { self.pushed = pushed }
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Only expenses that actually carry a receipt — the predicate keeps
    /// the store from faulting every expense (and its image blob) just
    /// to filter most of them out again.
    @Query(
        filter: #Predicate<Expense> { $0.receiptImageData != nil },
        sort: \Expense.date, order: .reverse
    ) private var allReceipts: [Expense]
    @PrimaryCurrency private var currencyCode

    @State private var searchText: String = ""
    @State private var editingExpense: Expense?
    /// Decoded, downscaled thumbnails keyed by expense id. Filled by each
    /// cell's `.task(id:)` so a JPEG is decoded once, off the main thread,
    /// rather than on every body pass / search keystroke.
    @State private var thumbnails: [UUID: UIImage] = [:]
    /// Photos synced from another device and not downloaded yet; opening the
    /// expense downloads them.
    @State private var cloudOnly: [Expense] = []
    private let receiptSync = ReceiptSyncCenter.shared

    private var receipts: [Expense] {
        let shown = PrivacySession.shared.visible(allReceipts + cloudOnly.filter { $0.receiptImageData == nil })
        let trimmed = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !trimmed.isEmpty else { return shown }
        return shown.filter { expense in
            if let m = expense.merchant?.lowercased(), FuzzyMatcher.searchContains(m, query: trimmed) { return true }
            if let n = expense.note?.lowercased(), FuzzyMatcher.searchContains(n, query: trimmed) { return true }
            if let c = expense.category?.name.lowercased(), FuzzyMatcher.searchContains(c, query: trimmed) { return true }
            return false
        }
    }

    private struct MonthSection: Identifiable {
        let id: Date          // first day of month (stable identity)
        let label: String     // "July 2026"
        let receipts: [Expense]
    }

    private var sections: [MonthSection] {
        let cal = Calendar.current
        let grouped = Dictionary(grouping: receipts) { expense in
            cal.dateInterval(of: .month, for: expense.date)?.start ?? expense.date
        }
        return grouped
            .sorted { $0.key > $1.key }
            .map { (monthStart, expenses) in
                let label = monthStart.formatted(.dateTime.month(.wide).year())
                return MonthSection(id: monthStart, label: label, receipts: expenses)
            }
    }

    /// Three columns normally; two once the user is at an accessibility
    /// text size so the caption has room to wrap instead of truncating.
    /// Inside each month's card; the photos' corners follow the card's (inner = outer − padding).
    private static let gridPadding: CGFloat = Spacing.sm

    private var columns: [GridItem] {
        let count = dynamicTypeSize.isAccessibilitySize ? 2 : 3
        return Array(repeating: GridItem(.flexible(), spacing: Spacing.sm), count: count)
    }

    var body: some View {
        Group {
            if receipts.isEmpty {
                if searchText.isEmpty {
                    emptyState
                } else {
                    ContentUnavailableView.search(text: searchText)
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: SettingsMetrics.cardGap) {
                        ForEach(sections) { section in
                            VStack(alignment: .leading, spacing: SettingsMetrics.headerToCard) {
                                HStack {
                                    SettingsHeader(section.label)
                                    Spacer()
                                    Text("^[\(section.receipts.count) receipt](inflect: true)")
                                        .font(.tula(.footnote))
                                        .monospacedDigit()
                                }
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, SettingsMetrics.rowHorizontal)
                                .accessibilityElement(children: .combine)
                                .accessibilityAddTraits(.isHeader)

                                SettingsCard(padding: Self.gridPadding) {
                                    LazyVGrid(columns: columns, spacing: Spacing.sm) {
                                        ForEach(section.receipts) { expense in
                                            receiptThumbnail(expense)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(.vertical, Spacing.sm)
                }
            }
        }
        .tulaSettingsPage("Receipt Gallery")
        .searchable(
            text: $searchText,
            placement: .navigationBarDrawer(displayMode: .automatic),
            prompt: "Search by merchant, note, or category"
        )
        .toolbar {
            if !pushed {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
        .sheet(item: $editingExpense) { expense in
            AddExpenseView(existingExpense: expense)
        }
        .task(id: receiptSync.revision) {
            let ids = receiptSync.cloudOnlyIDs()
            cloudOnly = ids.isEmpty ? [] : ((try? context.fetch(FetchDescriptor<Expense>(predicate: #Predicate { ids.contains($0.id) }))) ?? [])
        }
    }

    private func receiptThumbnail(_ expense: Expense) -> some View {
        let caption = expense.merchant ?? expense.date.formatted(.dateTime.day().month(.abbreviated))
        let amountText = Currency.format(expense.amount, code: currencyCode)
        return Button {
            editingExpense = expense
        } label: {
            ZStack(alignment: .bottom) {
                if let image = thumbnails[expense.id] {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        // maxWidth pins the fill image to the grid cell's
                        // width; height alone lets it report its overflow.
                        .frame(maxWidth: .infinity, minHeight: 150, maxHeight: 150)
                        .clipped()
                } else {
                    Rectangle()
                        .fill(Color.tulaCardSurface)
                        .frame(height: 150)
                        .overlay {
                            Image(systemName: expense.receiptImageData == nil ? "icloud.and.arrow.down" : "doc.text.image")
                                .font(.tula(.title2))
                                .foregroundStyle(.secondary)
                        }
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(amountText)
                        .font(.tula(.caption, weight: .bold))
                        .monospacedDigit()
                    Text(caption)
                        .font(.tula(.caption2))
                        .lineLimit(2)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
                // Dark scrim under the material so the white caption stays
                // legible regardless of how bright the photo behind it is.
                .background(.ultraThinMaterial.opacity(0.9))
                .background(Color.black.opacity(0.45))
                .environment(\.colorScheme, .dark)
            }
            .clipShape(RoundedRectangle(cornerRadius: SettingsMetrics.nestedRadius(padding: Self.gridPadding), style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Receipt, \(caption), \(amountText), \(expense.date.formatted(date: .abbreviated, time: .omitted))")
        .accessibilityHint("Opens the expense")
        .task(id: expense.id) {
            guard thumbnails[expense.id] == nil, let data = expense.receiptImageData else { return }
            // `byPreparingThumbnail` decodes + downsamples off the main
            // thread; the cell only ever holds a ~300pt image, not the
            // full receipt JPEG.
            let scale = await MainActor.run { UITraitCollection.current.displayScale }
            guard let full = UIImage(data: data), full.size.width > 0, full.size.height > 0 else { return }
            // `byPreparingThumbnail` stretches to exactly the size given, so
            // keep the receipt's aspect ratio (short side ≈ 300pt) or tall
            // receipts get squashed into a square.
            let shortSide = min(full.size.width, full.size.height)
            let factor = min(1, (300 * scale) / shortSide)
            let target = CGSize(width: (full.size.width * factor).rounded(),
                                height: (full.size.height * factor).rounded())
            if let thumb = await full.byPreparingThumbnail(ofSize: target) {
                thumbnails[expense.id] = thumb
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: Spacing.lg) {
            ZStack {
                Circle()
                    .fill(Color.tulaBrandFallback.opacity(0.10))
                    .frame(width: 72, height: 72)
                Image(systemName: "photo.on.rectangle")
                    .font(.tula(.largeTitle))
                    .foregroundStyle(Color.tulaBrandFallback)
            }
            .accessibilityHidden(true)
            Text("No receipts yet")
                .font(.tula(.headline))
            Text("Attach a photo when adding an expense to see it here.")
                .font(.tula(.subheadline))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, Spacing.xxl)
        }
    }
}
