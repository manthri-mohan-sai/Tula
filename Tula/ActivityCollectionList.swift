import SwiftData
import SwiftUI
import UIKit

/// What the Activity list shows: built by `AllExpensesView` from its filtered, grouped snapshot.
/// `generation` changes only when the content does, so the list re-applies data only then.
struct ActivityListData {
    struct Section {
        let id: Date
        let label: String
        let total: Double
        let ids: [PersistentIdentifier]
    }

    var generation = 0
    var sections: [Section] = []
    var byID: [PersistentIdentifier: Expense] = [:]
    var hidden: PrivateAggregate?
    /// While searching: the items each bill was found by.
    var itemMatches: [PersistentIdentifier: ItemMatch] = [:]
}

/// What a row asks of the screen around it.
struct ActivityListActions {
    var open: (Expense) -> Void
    var delete: (Expense) -> Void
    var duplicate: (Expense) -> Void
    /// Delete the selection; the screen asks first.
    var deleteSelection: () -> Void
}

/// Selection shared between the UIKit list and the SwiftUI toolbar. Only the small toolbar views
/// read `count`; the screen reads `isEditing`, which flips on entering or leaving. So ticking rows
/// never redraws SwiftUI beyond a label, and the list itself is plain `UICollectionView` selection.
@MainActor
@Observable
final class ActivitySelection {
    fileprivate(set) var isEditing = false
    fileprivate(set) var count = 0
    fileprivate(set) var allSelected = false
    /// The picks in list order; not observed.
    @ObservationIgnored fileprivate(set) var ids: [PersistentIdentifier] = []
    @ObservationIgnored fileprivate weak var controller: ActivityListController?

    func begin(with id: PersistentIdentifier? = nil) { controller?.beginSelecting(with: id) }
    func end() { controller?.endSelecting() }
    func toggleAll() { controller?.toggleSelectAll() }
}

/// The Activity list as a `UICollectionView`, the same machinery as Messages and Mail: two-finger
/// swipe to select (with auto-scroll at the edges), native checkmarks, swipe actions and context
/// menus with previews. Rows are SwiftUI `ExpenseRow`s in hosting configurations, which follow
/// their expense's changes on their own; the list is re-applied only when the content changes.
struct ActivityCollectionList: UIViewControllerRepresentable {
    let data: ActivityListData
    let selection: ActivitySelection
    let actions: ActivityListActions
    let currencyCode: String
    /// Shown above the first day and scrolled with the list, so it moves with the large title
    /// and search bar when the list is pulled down.
    var header: AnyView? = nil
    @Environment(\.modelContext) private var context

    func makeUIViewController(context: Context) -> ActivityListController {
        let controller = ActivityListController(selection: selection, modelContext: self.context)
        controller.update(data: data, actions: actions, currencyCode: currencyCode, header: header)
        return controller
    }

    func updateUIViewController(_ controller: ActivityListController, context: Context) {
        controller.update(data: data, actions: actions, currencyCode: currencyCode, header: header)
    }
}

/// Diffable identifiers. Nonisolated: the data source requires Sendable, hashable identifiers,
/// and the app's default main-actor isolation would otherwise claim their conformances.
private nonisolated enum SectionID: Hashable, Sendable { case hidden, day(Date) }
private nonisolated enum ItemID: Hashable, Sendable { case hidden, expense(PersistentIdentifier) }

final class ActivityListController: UIViewController, UICollectionViewDelegate {

    private let selection: ActivitySelection
    private let modelContext: ModelContext
    private var data = ActivityListData() {
        didSet {
            if data.generation != oldValue.generation || data.sections.count != oldValue.sections.count {
                sectionsByDay = Dictionary(data.sections.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            }
        }
    }
    /// Headers are configured on every scroll-in; a dictionary keeps that O(1).
    private var sectionsByDay: [Date: ActivityListData.Section] = [:]
    private var actions = ActivityListActions(open: { _ in }, delete: { _ in }, duplicate: { _ in }, deleteSelection: {})
    private var currencyCode = ""
    private var header: AnyView?
    private static let topHeaderKind = "activity-top-header"
    private var appliedGeneration: Int?
    private var appliedMatches: [PersistentIdentifier: ItemMatch] = [:]

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<SectionID, ItemID>!

    init(selection: ActivitySelection, modelContext: ModelContext) {
        self.selection = selection
        self.modelContext = modelContext
        super.init(nibName: nil, bundle: nil)
        selection.controller = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: makeLayout())
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.backgroundColor = .clear
        collectionView.keyboardDismissMode = .onDrag
        collectionView.allowsSelection = true
        collectionView.allowsMultipleSelectionDuringEditing = true
        collectionView.delegate = self
        view.addSubview(collectionView)
        makeDataSource()
        applyIfNeeded()
    }

    // Before the push animates, not after it lands: until the bar knows this scroll view it lays out
    // the large title and search drawer without it, then redraws them a beat after the screen appears.
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        attachToNavigationBar()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        attachToNavigationBar()
    }

    /// The navigation bar collapses its large title and search drawer with this scroll view.
    private func attachToNavigationBar() {
        var host: UIViewController? = parent
        while let current = host, !(current.parent is UINavigationController) { host = current.parent }
        guard let host, host.contentScrollView(for: .top) !== collectionView else { return }
        host.setContentScrollView(collectionView, for: .top)
    }

    func update(data: ActivityListData, actions: ActivityListActions, currencyCode: String, header: AnyView?) {
        let headerToggled = (header == nil) != (self.header == nil)
        self.data = data
        self.actions = actions
        self.currencyCode = currencyCode
        self.header = header
        guard isViewLoaded else { return }
        if headerToggled { applyHeaderLayout(animated: true) } else { refreshTopHeader() }
        applyIfNeeded()
    }

    // MARK: Layout and data

    private func layoutConfiguration() -> UICollectionViewCompositionalLayoutConfiguration {
        let config = UICollectionViewCompositionalLayoutConfiguration()
        guard header != nil else { return config }
        let item = NSCollectionLayoutBoundarySupplementaryItem(
            layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(52)),
            elementKind: Self.topHeaderKind,
            alignment: .top
        )
        config.boundarySupplementaryItems = [item]
        return config
    }

    /// Adds or removes the header row; the list slides to make room rather than jumping.
    private func applyHeaderLayout(animated: Bool) {
        guard let layout = collectionView.collectionViewLayout as? UICollectionViewCompositionalLayout else { return }
        let change = { [self] in
            layout.configuration = layoutConfiguration()
            collectionView.layoutIfNeeded()
        }
        if animated, !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState], animations: change)
        } else {
            change()
        }
    }

    private func refreshTopHeader() {
        for path in collectionView.indexPathsForVisibleSupplementaryElements(ofKind: Self.topHeaderKind) {
            if let view = collectionView.supplementaryView(forElementKind: Self.topHeaderKind, at: path) as? UICollectionViewListCell {
                configure(topHeader: view)
            }
        }
    }

    private func configure(topHeader: UICollectionViewListCell) {
        let content = header ?? AnyView(EmptyView())
        topHeader.contentConfiguration = UIHostingConfiguration { content }.margins(.all, 0)
        topHeader.backgroundConfiguration = .clear()
    }

    private func makeLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout(sectionProvider: { [weak self] index, environment in
            var config = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
            config.backgroundColor = .clear
            let isHidden = self?.dataSource?.sectionIdentifier(for: index) == .hidden
            config.headerMode = isHidden ? .none : .supplementary
            config.headerTopPadding = 0
            config.trailingSwipeActionsConfigurationProvider = { [weak self] path in self?.swipeActions(at: path) }
            let section = NSCollectionLayoutSection.list(using: config, layoutEnvironment: environment)
            section.contentInsets.top = isHidden ? 8 : 0
            section.contentInsets.bottom = 8
            return section
        }, configuration: layoutConfiguration())
    }

    private func makeDataSource() {
        let expenseCell = UICollectionView.CellRegistration<UICollectionViewListCell, PersistentIdentifier> { [weak self] cell, _, id in
            guard let self, let expense = self.data.byID[id] else { return }
            cell.contentConfiguration = UIHostingConfiguration {
                ExpenseRow(expense: expense, showTimeOnly: true, itemMatch: self.data.itemMatches[id])
                    .modelContext(self.modelContext)
            }
            .margins(.vertical, 2)
            cell.accessories = [.multiselect(displayed: .whenEditing)]
            cell.configurationUpdateHandler = { cell, state in
                // Messages-style: a checkmark shows the pick, with no grey fill behind it; and the
                // row's own controls (the items badge) stay out of the way while selecting.
                var background = UIBackgroundConfiguration.listGroupedCell()
                if !state.isEditing { background = background.updated(for: state) }
                cell.backgroundConfiguration = background
                cell.contentView.isUserInteractionEnabled = !state.isEditing
            }
        }
        let hiddenCell = UICollectionView.CellRegistration<UICollectionViewListCell, Void> { [weak self] cell, _, _ in
            guard let self, let hidden = self.data.hidden else { return }
            cell.contentConfiguration = UIHostingConfiguration { PrivateAggregateRow(aggregate: hidden) }.margins(.all, 0)
            cell.backgroundConfiguration = .clear()
        }
        dataSource = UICollectionViewDiffableDataSource<SectionID, ItemID>(
            collectionView: collectionView
        ) { (view: UICollectionView, path: IndexPath, item: ItemID) -> UICollectionViewCell? in
            switch item {
            case .hidden:
                return view.dequeueConfiguredReusableCell(using: hiddenCell, for: path, item: ())
            case .expense(let id):
                return view.dequeueConfiguredReusableCell(using: expenseCell, for: path, item: id)
            }
        }
        let header = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] header, _, path in
            self?.configure(header: header, at: path)
        }
        let topHeader = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: Self.topHeaderKind
        ) { [weak self] view, _, _ in
            self?.configure(topHeader: view)
        }
        dataSource.supplementaryViewProvider = { (view: UICollectionView, kind: String, path: IndexPath) -> UICollectionReusableView? in
            kind == Self.topHeaderKind
                ? view.dequeueConfiguredReusableSupplementary(using: topHeader, for: path)
                : view.dequeueConfiguredReusableSupplementary(using: header, for: path)
        }
    }

    private func configure(header: UICollectionViewListCell, at path: IndexPath) {
        guard case .day(let day) = dataSource.sectionIdentifier(for: path.section),
              let section = sectionsByDay[day] else { return }
        header.contentConfiguration = UIHostingConfiguration {
            ActivitySectionHeader(label: section.label, total: section.total, currencyCode: currencyCode)
        }
        .margins(.horizontal, 4)
        .margins(.vertical, 6)
    }

    private func applyIfNeeded() {
        guard appliedGeneration != data.generation else { return }
        let first = appliedGeneration == nil
        appliedGeneration = data.generation

        var snapshot = NSDiffableDataSourceSnapshot<SectionID, ItemID>()
        if data.hidden != nil {
            snapshot.appendSections([.hidden])
            snapshot.appendItems([.hidden], toSection: .hidden)
        }
        for section in data.sections {
            snapshot.appendSections([.day(section.id)])
            snapshot.appendItems(section.ids.map(ItemID.expense), toSection: .day(section.id))
        }
        // A row that stays keeps its cell, so one whose matched items changed is told to redraw.
        let shown = Set(dataSource.snapshot().itemIdentifiers)
        snapshot.reconfigureItems(snapshot.itemIdentifiers.filter { item in
            guard case .expense(let id) = item, shown.contains(item) else { return false }
            return data.itemMatches[id] != appliedMatches[id]
        })
        appliedMatches = data.itemMatches
        dataSource.apply(snapshot, animatingDifferences: !first) { [weak self] in
            guard let self else { return }
            // Day totals change without their section changing identity.
            for path in self.collectionView.indexPathsForVisibleSupplementaryElements(ofKind: UICollectionView.elementKindSectionHeader) {
                if let header = self.collectionView.supplementaryView(forElementKind: UICollectionView.elementKindSectionHeader, at: path) as? UICollectionViewListCell {
                    self.configure(header: header, at: path)
                }
            }
            if self.data.sections.isEmpty { self.endSelecting() } else { self.publishSelection() }
        }
    }

    // MARK: Scrolling

    private var lastOffset: CGFloat = 0

    /// Scrolling towards the top brings the full tab bar back, as on the SwiftUI tabs.
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let inset = scrollView.adjustedContentInset
        let y = TabBarMinimizer.clampedOffset(y: scrollView.contentOffset.y, topInset: inset.top, bottomInset: inset.bottom,
                                              contentHeight: scrollView.contentSize.height,
                                              viewportHeight: scrollView.bounds.height)
        TabBarMinimizer.shared.scrolled(by: y - lastOffset)
        lastOffset = y
    }

    // MARK: Selection

    func beginSelecting(with id: PersistentIdentifier? = nil) {
        setEditing(true)
        if let id, let path = dataSource.indexPath(for: .expense(id)) {
            collectionView.selectItem(at: path, animated: false, scrollPosition: [])
        }
        publishSelection()
    }

    func endSelecting() {
        collectionView.indexPathsForSelectedItems?.forEach { collectionView.deselectItem(at: $0, animated: false) }
        setEditing(false)
        publishSelection()
    }

    func toggleSelectAll() {
        guard collectionView.isEditing else { return }
        let all = expensePaths()
        if selection.allSelected {
            all.forEach { collectionView.deselectItem(at: $0, animated: false) }
        } else {
            all.forEach { collectionView.selectItem(at: $0, animated: false, scrollPosition: []) }
        }
        publishSelection()
    }

    private func setEditing(_ editing: Bool) {
        // Each on its own: for a two-finger swipe UIKit has already put the list in editing, and
        // stopping there left the toolbar without Delete, Duplicate and Done.
        if collectionView.isEditing != editing { collectionView.isEditing = editing }
        if selection.isEditing != editing { selection.isEditing = editing }
    }

    private func expensePaths() -> [IndexPath] {
        dataSource.snapshot().itemIdentifiers.compactMap { item in
            guard case .expense = item else { return nil }
            return dataSource.indexPath(for: item)
        }
    }

    private func publishSelection() {
        let paths = (collectionView.indexPathsForSelectedItems ?? []).sorted()
        let ids: [PersistentIdentifier] = paths.compactMap {
            if case .expense(let id) = dataSource.itemIdentifier(for: $0) { return id }
            return nil
        }
        selection.ids = ids
        if selection.count != ids.count { selection.count = ids.count }
        let total = data.sections.reduce(0) { $0 + $1.ids.count }
        let all = total > 0 && ids.count == total
        if selection.allSelected != all { selection.allSelected = all }
    }

    // MARK: Delegate

    func collectionView(_ view: UICollectionView, shouldSelectItemAt path: IndexPath) -> Bool {
        if case .expense = dataSource.itemIdentifier(for: path) { return true }
        return false
    }

    func collectionView(_ view: UICollectionView, didSelectItemAt path: IndexPath) {
        guard view.isEditing else {
            view.deselectItem(at: path, animated: true)
            if let expense = expense(at: path) {
                Haptics.tap()
                actions.open(expense)
            }
            return
        }
        UISelectionFeedbackGenerator().selectionChanged()
        publishSelection()
    }

    func collectionView(_ view: UICollectionView, didDeselectItemAt path: IndexPath) {
        if view.isEditing { publishSelection() }
    }

    func collectionView(_ view: UICollectionView, shouldBeginMultipleSelectionInteractionAt path: IndexPath) -> Bool {
        if case .expense = dataSource.itemIdentifier(for: path) { return true }
        return false
    }

    func collectionView(_ view: UICollectionView, didBeginMultipleSelectionInteractionAt path: IndexPath) {
        setEditing(true)
    }

    func collectionView(
        _ view: UICollectionView,
        contextMenuConfigurationForItemsAt paths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        if view.isEditing {
            let count = selection.count
            guard count > 0 else { return nil }
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                UIMenu(children: [UIAction(title: "Delete \(count)", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                    self?.actions.deleteSelection()
                }])
            }
        }
        guard paths.count == 1, let path = paths.first, let expense = expense(at: path) else { return nil }
        return UIContextMenuConfiguration(identifier: nil) {
            // Without a preferred size UIKit gives the preview a large default box, leaving the card mostly empty.
            let preview = UIHostingController(rootView: ExpenseContextPreview(expense: expense).modelContext(self.modelContext))
            preview.sizingOptions = .preferredContentSize
            return preview
        } actionProvider: { [weak self] _ in
            self?.menu(for: expense)
        }
    }

    // MARK: Menus and swipes

    private func menu(for expense: Expense) -> UIMenu {
        let id = expense.persistentModelID
        var items: [UIMenuElement] = [
            UIAction(title: "Select", image: UIImage(systemName: "checkmark.circle")) { [weak self] _ in self?.beginSelecting(with: id) },
            UIAction(title: "Edit", image: UIImage(systemName: "pencil")) { [weak self] _ in self?.actions.open(expense) },
            UIAction(title: "Duplicate", image: UIImage(systemName: "plus.square.on.square")) { [weak self] _ in self?.actions.duplicate(expense) },
        ]
        items += privacyActions(for: expense)
        items.append(UIMenu(options: .displayInline, children: [
            UIAction(title: "Delete", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in self?.actions.delete(expense) },
        ]))
        return UIMenu(children: items)
    }

    /// The same choices as `PrivateExpenseMenuItems`.
    private func privacyActions(for expense: Expense) -> [UIMenuElement] {
        let session = PrivacySession.shared
        let context = modelContext
        var items: [UIMenuElement] = []
        if expense.isPrivate {
            items.append(UIAction(title: "Remove from private", image: UIImage(systemName: "lock.open")) { _ in
                Task { await PrivacyActions.setExpensePrivate(expense, false, context: context) }
            })
        } else if !session.isPrivate(expense) {
            items.append(UIAction(title: "Mark private", image: UIImage(systemName: "lock")) { _ in
                Task { await PrivacyActions.setExpensePrivate(expense, true, context: context) }
            })
        }
        if let merchant = expense.merchant?.trimmingCharacters(in: .whitespacesAndNewlines),
           merchant.count >= PrivacyScope.minimumPatternLength {
            let isPrivate = session.scope.merchantIsPrivate(merchant)
            let title = isPrivate ? "Make \u{201C}\(merchant)\u{201D} visible" : "Always private: \(merchant)"
            items.append(UIAction(title: title, image: UIImage(systemName: isPrivate ? "lock.open" : "lock.shield")) { _ in
                Task { await PrivacyActions.setMerchantPrivate(merchant, category: expense.category, !isPrivate, context: context) }
            })
        }
        return items
    }

    private func swipeActions(at path: IndexPath) -> UISwipeActionsConfiguration? {
        guard !collectionView.isEditing, let expense = expense(at: path) else { return nil }
        let delete = UIContextualAction(style: .normal, title: "Delete") { [weak self] _, _, done in
            self?.actions.delete(expense)
            done(true)
        }
        delete.backgroundColor = .systemRed
        delete.image = UIImage(systemName: "trash")
        let edit = UIContextualAction(style: .normal, title: "Edit") { [weak self] _, _, done in
            Haptics.tap()
            self?.actions.open(expense)
            done(true)
        }
        edit.backgroundColor = .systemBlue
        edit.image = UIImage(systemName: "pencil")
        let config = UISwipeActionsConfiguration(actions: [delete, edit])
        config.performsFirstActionWithFullSwipe = false
        return config
    }

    private func expense(at path: IndexPath) -> Expense? {
        guard case .expense(let id) = dataSource.itemIdentifier(for: path) else { return nil }
        return data.byID[id]
    }
}

/// Day label and total. Side by side when it fits, stacked at larger Dynamic Type sizes.
struct ActivitySectionHeader: View {
    let label: String
    let total: Double
    let currencyCode: String

    var body: some View {
        let title = Text(label)
            .font(.tula(.caption, weight: .semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .tracking(0.5)
        let amount = Text(Currency.format(total, code: currencyCode))
            .font(.tula(.caption, weight: .semibold))
            .foregroundStyle(.secondary)
            .monospacedDigit()
        ViewThatFits(in: .horizontal) {
            HStack {
                title
                Spacer()
                amount
            }
            VStack(alignment: .leading, spacing: Spacing.xs) {
                title
                amount
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Toolbar pieces

/// Each reads only what it shows, so a tick redraws one label, not the screen.
struct ActivitySelectAllButton: View {
    let selection: ActivitySelection

    var body: some View {
        Button(selection.allSelected ? "Deselect All" : "Select All") {
            Haptics.tap()
            selection.toggleAll()
        }
        .tint(Color.tulaBrandFallback)
    }
}

struct ActivitySelectionActions: View {
    let selection: ActivitySelection
    let onDuplicate: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: Spacing.md) {
            if selection.count == 1 {
                Button(action: onDuplicate) {
                    Image(systemName: "plus.square.on.square")
                }
                .tint(.primary)
                .accessibilityLabel("Duplicate")
            }
            Button(role: .destructive, action: onDelete) {
                HStack(spacing: 4) {
                    Image(systemName: "trash")
                    if selection.count > 0 {
                        Text("\(selection.count)")
                            .monospacedDigit()
                            .contentTransition(.numericText(value: Double(selection.count)))
                    }
                }
            }
            .tint(.red)
            .disabled(selection.count == 0)
            .accessibilityLabel(selection.count == 0 ? "Delete selected" : "Delete \(selection.count)")
        }
    }
}
