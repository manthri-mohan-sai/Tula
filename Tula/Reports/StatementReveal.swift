//
//  StatementReveal.swift
//  Tula
//
//  Once a month, the first time Home opens after the 1st: last month's expenses
//  peel off the Recent list, slam into a slot and print the statement, which comes to
//  rest in a sheet. Not Now leaves it on Home as the tile.
//
//  With Reduce Motion, VoiceOver or the largest text sizes only the sheet appears.
//

import SwiftData
import SwiftUI

// MARK: - State

@MainActor
@Observable
final class StatementReveal {
    static let shared = StatementReveal()

    struct Card: Identifiable {
        let id: UUID
        /// The expense's own row, drawn once: ten live rows can't be laid out on every frame.
        let image: Image
        let size: CGSize
        let start: CGPoint?
        let isOwnRow: Bool
        let weight: Double
        let tint: Color
    }

    struct Scene {
        let report: MonthlyReport
        let cards: [Card]
        let categoryColors: [String: Color]
    }

    private static let seenKey = "reports.revealedMonth"

    /// The part of Home to bring on screen: the list the cards peel off, then the place the tile lands.
    enum HomeSpot: Hashable { case recent, tile }
    var homeSpot: HomeSpot?

    private(set) var scene: Scene?
    /// The pictures are over the rows; the rows themselves can go.
    fileprivate(set) var hidesRows = false
    /// It's dark, so the tile can go without anyone seeing it.
    fileprivate(set) var hidesTile = false
    /// Asked for by hand, from the debug row in Settings.
    private(set) var replays = 0
    /// Set when View Report is tapped; Home opens it and clears this.
    var reportToOpen: MonthlyReport?
    /// The launch animation is over, so Home can be seen.
    var launchFinished = false

    // Where things are on screen. Read when the reveal starts and ends; nothing redraws when they change.
    @ObservationIgnored var rowFrames: [UUID: CGRect] = [:]
    @ObservationIgnored var tileFrame: CGRect?
    /// Drawn just before it starts and dropped at the end.
    @ObservationIgnored private var pictures: [String: (Image, CGSize)] = [:]

    var isActive: Bool { scene != nil }

    /// Its own row stays hidden while its picture is in the air.
    func isLifted(_ id: UUID) -> Bool { hidesRows && scene?.cards.contains { $0.id == id && $0.isOwnRow } ?? false }

    func isDue(_ report: MonthlyReport) -> Bool {
        scene == nil && UserDefaults.standard.string(forKey: Self.seenKey) != report.month
    }

    func play(_ scene: Scene) {
        UserDefaults.standard.set(scene.report.month, forKey: Self.seenKey)
        self.scene = scene
    }

    func finish(opening report: MonthlyReport? = nil) {
        scene = nil
        homeSpot = nil
        hidesRows = false
        hidesTile = false
        pictures = [:]
        reportToOpen = report
    }

    #if DEBUG
    /// Brings the tile back and plays again once Home is in front.
    func replay() {
        UserDefaults.standard.removeObject(forKey: Self.seenKey)
        MonthlyReportCenter.shared.restoreHomeCard()
        replays += 1
    }
    #endif
}

// MARK: - Cards

extension StatementReveal {
    /// The month's own rows in the Recent list first. The month's other expenses lie under the
    /// rows of that list, so everything peels off a place where expenses really are.
    /// Hidden expenses never appear.
    static func cards(for report: MonthlyReport, recent: [Expense], in context: ModelContext, window: CGSize,
                      draw: (Expense, CGFloat) -> (Image, CGSize)?) -> [Card] {
        guard let first = DayKey.date(from: report.month + "-01"),
              let month = Calendar.current.dateInterval(of: .month, for: first) else { return [] }
        let from = month.start, to = month.end
        var latest = FetchDescriptor<Expense>(predicate: #Predicate { $0.date >= from && $0.date < to },
                                              sortBy: [SortDescriptor(\.date, order: .reverse)])
        latest.fetchLimit = 60
        let expenses = ((try? context.fetch(latest)) ?? []).filter { !PrivacySession.shared.isHiddenFromMainViews($0) }

        let screen = CGRect(origin: .zero, size: window).insetBy(dx: 0, dy: 60)
        let rows = recent.compactMap { row in shared.rowFrames[row.id].map { (row, $0) } }
            .filter { screen.contains(CGPoint(x: $0.1.midX, y: $0.1.midY)) }
        let onScreen = rows.map(\.0).filter { row in expenses.contains { $0.id == row.id } }
        let shown = Set(onScreen.map(\.id))
        let others = expenses.filter { !shown.contains($0.id) }
        let chosen = Array((onScreen + others).prefix(StatementRevealMotion.mostCards))
        let largest = chosen.map(\.amount).max() ?? 0
        let width = rows.first?.1.width ?? min(window.width - 2 * Spacing.lg, 420)

        return chosen.enumerated().compactMap { index, expense in
            guard let (image, size) = draw(expense, width) else { return nil }
            let isOwnRow = shown.contains(expense.id)
            let frame = isOwnRow ? shared.rowFrames[expense.id] : rows.isEmpty ? nil : rows[(index - onScreen.count) % rows.count].1
            return Card(id: expense.id, image: image, size: size,
                        start: frame.map { CGPoint(x: $0.midX, y: $0.midY) },
                        isOwnRow: isOwnRow,
                        weight: largest > 0 ? (expense.amount / largest).squareRoot() : 0,
                        tint: expense.category.map { Color(hex: $0.colorHex) } ?? .secondary)
        }
    }
}

// MARK: - Overlay

/// Puts the reveal above the tab bar, in `RootTabView`.
struct StatementRevealHost: ViewModifier {
    let launchFinished: Bool
    /// The sheets that waited for it can show now.
    let onFinish: () -> Void

    func body(content: Content) -> some View {
        content
            .overlay { StatementRevealOverlay() }
            .onChange(of: launchFinished, initial: true) { _, finished in StatementReveal.shared.launchFinished = finished }
            .onChange(of: StatementReveal.shared.isActive) { _, isActive in
                if !isActive { onFinish() }
            }
    }
}

/// A Recent row: says where it is, and hides while its picture is in the air.
struct StatementRevealRow: ViewModifier {
    let id: UUID

    func body(content: Content) -> some View {
        content
            .opacity(StatementReveal.shared.isLifted(id) ? 0 : 1)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { StatementReveal.shared.rowFrames[id] = $0 }
    }
}

private struct StatementRevealOverlay: View {
    var body: some View {
        if let scene = StatementReveal.shared.scene {
            GeometryReader { proxy in
                StatementRevealView(scene: scene, insets: proxy.safeAreaInsets)
            }
            .id(scene.report.month)
        }
    }
}

private struct StatementRevealView: View {
    let scene: StatementReveal.Scene
    let insets: EdgeInsets

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase

    private enum Phase { case measuring, playing, resting, leaving }
    @State private var phase = Phase.measuring
    @State private var startedAt = Date.distantFuture
    /// The sheet alone, faded in.
    @State private var isVisible = false
    @State private var slipHeight: CGFloat = 0
    @State private var sheetHeight: CGFloat = 0
    /// Where the slip rests, from the top of the sheet.
    @State private var slipTop: CGFloat = 0
    @State private var drag: CGFloat = 0

    private var isCalm: Bool {
        reduceMotion || voiceOver || typeSize.isAccessibilitySize || scene.cards.count < StatementRevealMotion.fewestCards
    }

    var body: some View {
        GeometryReader { proxy in
            let stage = Stage(size: proxy.size, insets: insets, slipHeight: slipHeight, cards: scene.cards)
            TimelineView(.animation(paused: phase != .playing)) { timeline in
                contents(stage, at: time(stage, now: timeline.date))
            }
            .contentShape(Rectangle())
            .onTapGesture { skip(stage) }
            .task(id: slipHeight > 0 && sheetHeight > 0) {
                guard slipHeight > 0, sheetHeight > 0, phase == .measuring else { return }
                await start(stage)
            }
        }
        .ignoresSafeArea()
        .opacity(isVisible ? 1 : 0)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { leave() }
        .onChange(of: scenePhase) { _, phase in
            // Never left half-way; the tile is there when they come back.
            if phase == .background { StatementReveal.shared.finish() }
        }
    }

    // MARK: Layout

    private struct Stage {
        let size: CGSize
        let insets: EdgeInsets
        let slipHeight: CGFloat
        let motion: StatementRevealMotion

        init(size: CGSize, insets: EdgeInsets, slipHeight: CGFloat, cards: [StatementReveal.Card]) {
            self.size = size
            self.insets = insets
            self.slipHeight = slipHeight
            // Low enough for the whole slip to stand above it, under the count.
            let slotY = min(size.height - 70, max(size.height * 0.74, insets.top + 150 + slipHeight))
            motion = StatementRevealMotion(cards: cards.map { .init(start: $0.start, isOwnRow: $0.isOwnRow, weight: $0.weight, height: $0.size.height) },
                                           size: size, slotY: slotY, paperHeight: slipHeight)
        }

        var slipWidth: CGFloat { min(size.width - 76, 360) }
        var sheetWidth: CGFloat { min(size.width, 560) }
    }

    private func time(_ stage: Stage, now: Date) -> Double {
        switch phase {
        case .measuring: 0
        case .playing: max(0, now.timeIntervalSince(startedAt))
        case .resting, .leaving: stage.motion.end
        }
    }

    private func contents(_ stage: Stage, at t: Double) -> some View {
        let motion = stage.motion
        let risen = StatementRevealMotion.spring(t - motion.sheet)
        let sheetTop: CGFloat = phase == .leaving ? stage.size.height : stage.size.height - sheetHeight * CGFloat(risen) + drag
        return ZStack(alignment: .topLeading) {
            RecapStyle.ink
                // Past every edge, so a knock never shows what's behind it.
                .padding(-60)
                .opacity(phase == .leaving ? 0 : darkness(motion, at: t))
            glowView(stage, at: t)
            countView(stage, at: t)
            sheetView(stage)
                .offset(x: (stage.size.width - stage.sheetWidth) / 2, y: sheetTop)
                // It waits just below the screen, where a knock would show its edge.
                .opacity(t >= motion.sheet ? 1 : 0)
            slipView(stage, at: t, risen: risen)
            RevealCanvas(cards: scene.cards, motion: motion, time: t, slotWidth: stage.slipWidth + 20)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .frame(width: stage.size.width, height: stage.size.height, alignment: .topLeading)
        .offset(y: motion.shake(at: t))
    }

    /// Home goes dark as the cards lift, and shows faintly again behind the sheet.
    private func darkness(_ motion: StatementRevealMotion, at t: Double) -> Double {
        let lifted = StatementRevealMotion.smooth((t - 0.3) / 0.5)
        let risen = StatementRevealMotion.smooth((t - motion.sheet) / 0.4)
        return lifted - 0.4 * risen
    }

    // MARK: Parts

    private func glowView(_ stage: Stage, at t: Double) -> some View {
        let lit = StatementRevealMotion.smooth((t - 0.9) / 0.9) * (1 - StatementRevealMotion.smooth((t - stage.motion.sheet) / 0.4))
        return RadialGradient(colors: [RecapStyle.amber.opacity(0.42), .clear], center: .center, startRadius: 0, endRadius: 240)
            .frame(width: 480, height: 480)
            .position(x: stage.size.width / 2, y: stage.motion.slotY)
            .opacity(lit * (0.5 + 0.5 * min(1, stage.motion.flash(at: t))))
            .allowsHitTesting(false)
    }

    private func countView(_ stage: Stage, at t: Double) -> some View {
        let shown = StatementRevealMotion.smooth((t - 0.8) / 0.35) * (1 - StatementRevealMotion.smooth((t - stage.motion.sheet) / 0.25))
        return VStack(spacing: 0) {
            Text(ReportFormat.shortMonthName(scene.report.month))
                .font(.tula(.callout, weight: .semibold))
                .foregroundStyle(RecapStyle.soft)
            Text(Int((Double(scene.report.transactions) * stage.motion.landed(at: t)).rounded()), format: .number)
                .font(.tulaSystem(.largeTitle, design: .rounded, weight: .heavy))
                .monospacedDigit()
                .foregroundStyle(RecapStyle.cream)
            Text(scene.report.transactions == 1 ? "expense" : "expenses")
                .font(.tula(.subheadline))
                .foregroundStyle(RecapStyle.soft)
        }
        .frame(width: stage.size.width)
        .offset(y: stage.insets.top + Spacing.xxl)
        .scaleEffect(1 + 0.04 * stage.motion.flash(at: t), anchor: .top)
        .opacity(phase == .leaving ? 0 : shown)
        .accessibilityHidden(true)
    }

    private func slipView(_ stage: Stage, at t: Double, risen: Double) -> some View {
        let motion = stage.motion
        let out = CGFloat(motion.printed(at: t))
        let isFree = t >= motion.tear
        let sinceTear = max(0, t - motion.tear)
        // Snapped off the slot: up, a swing, then down into the sheet.
        let hop: Double = isFree ? -16 * sin(.pi * StatementRevealMotion.clamp(sinceTear / 0.24)) : 0
        let swing: Double = isFree ? 3 * sin(sinceTear * 24) * exp(-5 * sinceTear) : 0
        let printing: CGFloat = motion.slotY - stage.slipHeight * out + CGFloat(hop)
        // With the sheet wherever its spring takes it, so the two never touch.
        let resting: CGFloat = stage.size.height - sheetHeight * CGFloat(risen) + slipTop + drag
        let isLeaving = phase == .leaving
        let tile = isLeaving ? StatementReveal.shared.tileFrame : nil
        let width: CGFloat = tile?.width ?? stage.slipWidth
        let left: CGFloat = tile?.minX ?? (stage.size.width - width) / 2
        let top: CGFloat = isLeaving ? tile?.minY ?? stage.size.height : printing + (resting - printing) * CGFloat(min(1, risen))
        let counted = StatementRevealMotion.smooth((t - motion.lastHit + 1.1) / 1.3)

        return StatementSlip(report: scene.report, showsCategories: !isLeaving, categoryColors: scene.categoryColors,
                             countedTotal: Int(Double(scene.report.total) * counted),
                             barFilled: StatementRevealMotion.spring(t - motion.sheet - 0.12, speed: 9, damping: 0.9),
                             torn: isFree ? 1 : 0, showsClose: isLeaving)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if phase == .measuring { slipHeight = $0 } }
            .frame(width: width)
            .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
            .rotationEffect(.degrees(swing), anchor: .top)
            .offset(x: left, y: top)
            .frame(width: stage.size.width, height: stage.size.height, alignment: .topLeading)
            // Only what has come out of the slot shows.
            .mask(alignment: .top) {
                Rectangle().frame(height: isFree ? stage.size.height : motion.slotY)
            }
            .allowsHitTesting(false)
    }

    private func sheetView(_ stage: Stage) -> some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(Color.secondary.opacity(0.35))
                .frame(width: 36, height: 5)
                .padding(.top, Spacing.sm)
                .padding(.bottom, Spacing.lg)
                .accessibilityHidden(true)
            Text("Your \(ReportFormat.shortMonthName(scene.report.month)) statement")
                .font(.tula(.title3, weight: .bold))
                .multilineTextAlignment(.center)
            Text(scene.report.transactions == 1 ? "1 expense" : "\(scene.report.transactions) expenses, all added up")
                .font(.tula(.subheadline))
                .foregroundStyle(.secondary)
                .padding(.top, 2)
            Color.clear
                .frame(height: slipHeight)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.sheetSpace)).minY } action: { slipTop = $0 }
                .padding(.vertical, Spacing.xl)
            Button(action: openReport) {
                Text("View Report")
                    .font(.tula(.body, weight: .semibold))
                    .foregroundStyle(Color.onBrand)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Color.tulaBrandFallback, in: Capsule())
            }
            .buttonStyle(PressableScaleStyle(scale: 0.98))
            Button(action: leave) {
                Text("Not Now")
                    .font(.tula(.body, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, Spacing.xs)
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.bottom, stage.insets.bottom + Spacing.sm)
        .frame(width: stage.sheetWidth)
        .background(alignment: .top) {
            // Runs on below the screen, so the spring never shows its bottom edge.
            UnevenRoundedRectangle(topLeadingRadius: CornerRadius.xLarge, topTrailingRadius: CornerRadius.xLarge, style: .continuous)
                .fill(Color.tulaBackground)
                .padding(.bottom, -200)
        }
        .coordinateSpace(.named(Self.sheetSpace))
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { sheetHeight = $0 }
        .gesture(pullDown)
    }

    private static let sheetSpace = "statementSheet"

    private var pullDown: some Gesture {
        DragGesture()
            .onChanged { value in
                guard phase == .resting else { return }
                let y = value.translation.height
                drag = y > 0 ? y : y / 6
            }
            .onEnded { value in
                guard phase == .resting else { return }
                if value.predictedEndTranslation.height > sheetHeight / 3 {
                    leave()
                } else {
                    withAnimation(AppAnimation.snappy) { drag = 0 }
                }
            }
    }

    // MARK: Steps

    private func start(_ stage: Stage) async {
        if isCalm {
            StatementReveal.shared.hidesTile = true
            phase = .resting
            withAnimation(.easeOut(duration: 0.25)) { isVisible = true }
            return
        }
        isVisible = true
        startedAt = .now
        phase = .playing
        try? await Task.sleep(for: .seconds(StatementRevealMotion.handover))
        StatementReveal.shared.hidesRows = true
        // Home turns to the tile's place while it's dark.
        try? await Task.sleep(for: .seconds(0.85))
        guard phase == .playing, !Task.isCancelled else { return }
        StatementReveal.shared.hidesRows = false
        StatementReveal.shared.hidesTile = true
        StatementReveal.shared.homeSpot = .tile
        for thud in stage.motion.thuds {
            try? await Task.sleep(for: .seconds(startedAt.addingTimeInterval(thud.time).timeIntervalSinceNow))
            guard phase == .playing, !Task.isCancelled else { return }
            // Skipped past this one.
            if Date.now.timeIntervalSince(startedAt) > thud.time + 0.1 { continue }
            Haptics.thud(strength: thud.strength)
        }
        // A skip moves the start back, so look again until the end has really passed.
        while phase == .playing, !Task.isCancelled {
            let left = startedAt.addingTimeInterval(stage.motion.end).timeIntervalSinceNow
            if left <= 0 { break }
            try? await Task.sleep(for: .seconds(min(left, 0.2)))
        }
        if phase == .playing { phase = .resting }
    }

    /// Straight to the sheet rising.
    private func skip(_ stage: Stage) {
        guard phase == .playing, Date.now.timeIntervalSince(startedAt) < stage.motion.sheet else { return }
        startedAt = Date.now.addingTimeInterval(-stage.motion.sheet)
    }

    /// The sheet goes, and the slip comes to rest as the tile on Home.
    private func leave() {
        guard phase == .playing || phase == .resting else { return }
        Haptics.tap()
        guard !isCalm else { return fade() }
        StatementReveal.shared.hidesTile = true
        withAnimation(AppAnimation.gentle) {
            phase = .leaving
        } completion: {
            StatementReveal.shared.finish()
        }
    }

    private func openReport() {
        guard phase == .playing || phase == .resting else { return }
        Haptics.tap()
        fade(opening: scene.report)
    }

    private func fade(opening report: MonthlyReport? = nil) {
        withAnimation(.easeOut(duration: 0.2)) {
            isVisible = false
        } completion: {
            StatementReveal.shared.finish(opening: report)
        }
    }
}

// MARK: - Canvas

/// The cards, the slot and the sparks, drawn together each frame.
private struct RevealCanvas: View {
    let cards: [StatementReveal.Card]
    let motion: StatementRevealMotion
    let time: Double
    let slotWidth: CGFloat

    /// Room round each row's picture for its shadow.
    static let margin: CGFloat = 16

    var body: some View {
        Canvas { context, size in
            guard time < motion.sheet + 0.6 else { return }
            let poses = cards.indices.map { ($0, motion.pose($0, at: time)) }.sorted { $0.1.depth < $1.1.depth }
            for (index, pose) in poses where pose.opacity > 0 {
                draw(cards[index], pose, in: context, size: size)
            }
            // Over the cards, so they go in behind its edge.
            drawSlot(in: context, size: size)
            drawSparks(in: context, size: size)
        }
    }

    private func draw(_ card: StatementReveal.Card, _ pose: StatementRevealMotion.Pose, in context: GraphicsContext, size: CGSize) {
        var context = context
        if pose.isFalling { context.clip(to: Path(CGRect(x: 0, y: -100, width: size.width, height: motion.slotY + 100))) }
        context.translateBy(x: pose.center.x, y: pose.center.y)
        context.rotate(by: .radians(pose.angle))
        context.scaleBy(x: pose.xScale, y: pose.yScale)
        context.opacity = pose.opacity
        let rect = CGRect(x: -card.size.width / 2, y: -card.size.height / 2, width: card.size.width, height: card.size.height)
        context.draw(card.image, in: rect.insetBy(dx: -Self.margin, dy: -Self.margin))
        if pose.shade > 0.01 {
            context.fill(Path(roundedRect: rect, cornerRadius: CornerRadius.medium), with: .color(RecapStyle.ink.opacity(0.5 * pose.shade)))
        }
    }

    private func drawSlot(in context: GraphicsContext, size: CGSize) {
        let open = StatementRevealMotion.spring(time - 1.45, speed: 13, damping: 0.6)
        let shown = 1 - StatementRevealMotion.smooth((time - motion.tear) / 0.2)
        guard open > 0, shown > 0 else { return }
        let flash = motion.flash(at: time)
        let width = slotWidth * open
        let bar = CGRect(x: (size.width - width) / 2, y: motion.slotY - 2 - flash * 2, width: width, height: 4 + flash * 4)
        var context = context
        context.opacity = shown
        context.addFilter(.shadow(color: RecapStyle.amber, radius: 8 + 12 * flash))
        context.fill(Path(roundedRect: bar, cornerRadius: bar.height / 2), with: .color(RecapStyle.amber))
    }

    /// Thrown up along the slot by each landing, in the card's own colour.
    private func drawSparks(in context: GraphicsContext, size: CGSize) {
        for index in cards.indices {
            let since = time - motion.hits[index]
            guard since > 0, since < 0.55 else { continue }
            for spark in 0..<6 {
                let side: Double = spark.isMultiple(of: 2) ? 1 : -1
                let speed = 150 + Double((index * 31 + spark * 53) % 130)
                let rise = 90 + Double((index * 17 + spark * 41) % 150)
                let x = size.width / 2 + side * (slotWidth * 0.28 + speed * since)
                let y = motion.slotY - rise * since + 520 * since * since
                let width = 5 * (1 - since / 0.55)
                context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: width, height: width)), with: .color(cards[index].tint))
            }
        }
    }
}

// MARK: - Row pictures

extension StatementReveal {
    /// An expense's real row on its own card, with the shadow it has in the air.
    func picture(of expense: Expense, width: CGFloat, scheme: ColorScheme, typeSize: DynamicTypeSize, scale: CGFloat,
                        context: ModelContext) -> (Image, CGSize)? {
        let key = "\(expense.id)|\(width)"
        if let drawn = pictures[key] { return drawn }
        let row = ExpenseRow(expense: expense)
            .padding(.horizontal, Spacing.lg)
            .frame(width: width)
            .font(.tula(.body))
            .background(Color.tulaCardSurface, in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
            .shadow(color: .black.opacity(0.28), radius: 10, y: 5)
            .padding(RevealCanvas.margin)
            .environment(\.colorScheme, scheme)
            .environment(\.dynamicTypeSize, typeSize)
            .modelContext(context)
        let renderer = ImageRenderer(content: row)
        renderer.scale = scale
        guard let image = renderer.uiImage else { return nil }
        let drawn = (Image(uiImage: image), CGSize(width: image.size.width - 2 * RevealCanvas.margin,
                                                   height: image.size.height - 2 * RevealCanvas.margin))
        pictures[key] = drawn
        return drawn
    }
}
