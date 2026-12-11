# Tula UI/UX Audit — 13 Oct 2026

Scope: every SwiftUI surface in the iPhone app, the Share extension, the iOS Widget extension, the watchOS app and the watch complication. Audited against Apple's SwiftUI best-practice guidance, the three Accessibility Nutrition Label criteria (Dynamic Type, VoiceOver, Sufficient Contrast) and the Human Interface Guidelines. Read-only audit; nothing was changed.

Contrast math: WCAG 2.1, light appearance unless stated. Saffron brand `#D97706` vs white = 3.2:1, Saffron dark `#F59E0B` vs white = 2.2:1. `.green #34C759` 2.2:1, `.orange #FF9500` 2.2:1, `.red #FF3B30` 3.6:1, `.blue` 4.0:1. `.tertiary` label on white ≈ 1.7–2.1:1, `.secondary` ≈ 3.4–4.6:1 depending on background.

---

## 1. Executive summary

| Area | Dynamic Type | VoiceOver | Contrast | SwiftUI / HIG |
|---|---|---|---|---|
| Design system (Theme, SharedAppearance) | FAIL | FAIL | FAIL | FAIL |
| Home, cards, launch, catch-up | FAIL | FAIL | FAIL | FAIL |
| Add expense, voice, receipts, share ext | FAIL | FAIL | FAIL | FAIL |
| Lists, accounts, budgets, stats | FAIL | FAIL | FAIL | FAIL |
| Settings, onboarding, data, app lock | FAIL | FAIL | FAIL | FAIL |
| watchOS app + complication | FAIL | FAIL | PASS | PASS |
| iOS widgets | FAIL | FAIL | FAIL | FAIL |

Files that pass cleanly: `ActivityRingView`, `EMISetupSheet` (a11y), `ExportView`, `RemindersView` (DT/VO), `TulaWatchApp`, `WatchColor`, `TulaWatchComplicationBundle`.

### Functional bugs found along the way (fix first)

1. **Delete is dead for any expense with a receipt.** `AddExpenseView.swift:1324` attaches the delete `confirmationDialog` to `receiptEmptyCard`, which is only in the hierarchy when `receiptImage == nil` (`:1251-1255`). Tapping Delete (`:1943`) sets the flag but no dialog exists. Move the dialog to the outer `NavigationStack`.
2. **Quick Add widget never deep-links.** `Tula_Widget.swift:846-849` declares `.systemSmall`, but `HomeQuickActionsView` (`:867-905`) uses three `Link`s. WidgetKit only honours `Link` in medium/large; in small all three tiles just open the app. Use `Button(intent:)` with an `OpenURLIntent`, or add `.systemMedium` and give small a single `.widgetURL`.
3. **Finance data unredacted on Lock Screen / StandBy.** Zero `.privacySensitive()` in `Tula_Widget.swift` (the watch complication does it correctly). Add it to every amount.
4. **App Lock can hard-lock the user.** `SettingsView.swift:870-889` enables the lock without checking `canEvaluatePolicy`; `AppLockManager.swift:45-57,110-120` collapses every `LAError` to `false`. A device with no passcode locks forever with no message.
5. **Watch shows failures as success.** `WatchRootView.swift:94-96` renders `statusMessage` with `checkmark.circle.fill`, but `WatchSessionStore.swift:224-225` puts failure messages in the same string.
6. **Template control widget ships.** `Tula_WidgetControl.swift` is an unedited Xcode template (wrong kind string, `currentValue` hard-coded `true`). Not in the bundle, but `StartTimerIntent` is compiled in and shows up in Shortcuts as a no-op "Start a timer" under Tula. Delete or implement.
7. **Add tab uses `role: .search`.** `TulaApp.swift:396` declares the Add tab as a search-role tab purely for pill placement; iOS 26 attaches search semantics and VoiceOver may announce it as search. Use a toolbar/bottom-accessory button or a regular tab.
8. **Data loss on swipe-down.** `AddExpenseView` has no `interactiveDismissDisabled` or discard confirmation; typed amount, merchant and attached receipt photo vanish.
9. **Share extension cannot edit the amount** (`ShareRootView.swift:200-227, 601-616`) and hard-codes `₹` and Saffron regardless of the user's currency/theme (`:21, 390-395, 710-716`).
10. **Save can get stuck disabled.** `AddExpenseView.swift:267-270` sets `savingInProgress = true` and fires the success haptic before `save()`; `save()` early-returns on validation guards without resetting.

### Systemic issues (fix once in the design system)

| # | Issue | Where | Fix |
|---|---|---|---|
| S1 | **White text on brand colour fails AA.** Saffron 3.2:1 light / 2.2:1 dark; Emerald, Teal, Coral also fail. Every `.borderedProminent`, Save pill, mic button, badge, chip, Unlock/Allow/Done button inherits this via the global `.tint`. | `SharedAppearance.swift:38-45`, `TulaApp.swift:137` | Darken light hexes to ≥4.5:1 vs white (Saffron → `#B45309` range) and add a `Color.onBrand` that resolves to black on light brands. |
| S2 | **Hero amounts never scale.** `HeroAmountText` and ~70 other `.font(.system(size:))` calls have no `relativeTo:`; `lineLimit(1)+minimumScaleFactor` is used as the Dynamic Type strategy. | `Theme.swift:312`, `AddExpenseView:647`, `EditableExpenseCard:192`, `ExpenseTextEffects:102`, `ShareRootView:204`, `AccountDetailView:230`, `Tula_Widget` (38 sites) | `Font.system(size:relativeTo:)` or `@ScaledMetric`; map ≤10pt → `.caption2`, 11 → `.caption`, 12–13 → `.footnote`, 26–30 → `.title`/`.largeTitle`. |
| S3 | **Reduce Motion is a launch-time snapshot.** `AppAnimation.reduceMotion` is a `static let`; never updates. Many springs / `repeatForever` loops don't consult it at all (voice orbs, onboarding parallax, home glow, launch). Only `ActivityRingView` does it right. | `Theme.swift:135` + ~10 call sites | `@Environment(\.accessibilityReduceMotion)` in views and `PressableScaleStyle`; or observe `reduceMotionStatusDidChangeNotification`. |
| S4 | **Custom tap targets invisible to VoiceOver.** `.onTapGesture` rows/swatches/chips with no `.isButton` / `.isSelected` / label. | `HomeView:3285,1926`, `AccountsView:78,400,484`, `CategoriesView:74,334,459`, `TransferFormView:286`, `AddExpenseView:1086`, `LaunchAnimationView:162`, `ShareRootView:557` | Convert to `Button` + `.buttonStyle(.plain)`; add traits where a Button is impossible. |
| S5 | **Status colour used as small text.** `.green`/`.orange` captions (2.2:1), `.red` (3.6:1), `.tertiary` on functional text (~1.7:1), whole-row `.opacity(0.5–0.6)`. | Settings "Configured", Budgets status lines, AccountDetail amounts, Stats trend badge, Import counts, Recurring urgency badge (9pt white on green) | Keep colour on the glyph; text in `.primary`/`.secondary`. |
| S6 | **Fixed heights around text.** | `HomeView:1677-1890` (UIKit-measured context cards + `.clipped()`), `HomeView:2976`/`CardsView:430`/`BudgetsView:1139` (List rows at 70–72pt), `CatchUpSheet:253`, `StatsView:1801`, `AccountsView:478`, `OnboardingFeatureDemo:21`, onboarding pages with no `ScrollView` | Remove fixed heights; `@ScaledMetric` where a size is truly needed; wrap pages in `ScrollView`. |
| S7 | **SectionHeader** uppercases a `String` (`.uppercased()`, locale-unsafe), lacks `.isHeader`, takes `AnyView?`; `SeeAllLink` is a ~16pt-tall `.secondary` control with a context-free label. | `Theme.swift:246-285` | `.textCase(.uppercase)`, `.accessibilityAddTraits(.isHeader)`, generic `Trailing: View`, 44pt min height, `"See all \(section)"`. |
| S8 | **Liquid Glass on content cards.** `tulaHeroSurface`/`tulaGlass` put `.glassEffect` on scrolling content (Home hero, Stats hero, Budgets hero, Insight tiles). HIG: glass is the control/navigation layer floating above content. | `Theme.swift:163-217`, `HomeView:1127`, `StatsView:512`, `BudgetsView:386`, `Insights:826` | Use `Card`/`tulaCardSurface` for content; reserve glass for FAB, toolbars, toasts. |
| S9 | **Per-render heavy work.** `@Query` of all expenses, then filter/sort/relationship walks inside `body` (Home insights ×2, Budgets 5 scans per card, Stats refilter per bar/cell, AccountDetail timeline ×5, AddExpense suggestions ×4 per keystroke, ReceiptGallery decodes full JPEGs per cell). | see per-file | Snapshot derived values into `@State` on data/period change; `#Predicate` + `fetchLimit`; thumbnail cache. |
| S10 | **Per-row presentation modifiers.** `.confirmationDialog`/`.sheet` attached inside `ForEach` rows (N dialogs per list). | `HomeView:2090,3014`, `AllExpensesView:317`, `ExpenseRow:251`, `SettingsView:185,480,589` | One `item:`-driven presentation at container level. |
| S11 | **Hand-pluralised / concatenated UI strings** block localisation. | `"\(n) expense\(n == 1 ? "" : "s")"` patterns in Home, CatchUp, AllExpenses, Recurring, EMI, Cards | `^[\(n) expense](inflect: true)`; `.formatted()` for numbers/dates/percent. |
| S12 | **Touch targets < 44pt.** | dismiss `xmark` 28pt, chip removes 15pt, sort menu 28pt, weekday buttons 36pt, SeeAllLink, "Cancel" text buttons | `.frame(minWidth: 44, minHeight: 44)` + `.contentShape(Rectangle())`. |

---

## 2. Design system — `Theme.swift`, `SharedAppearance.swift`

- High `Theme.swift:312-314` — `HeroAmountText` fixed-size font (S2).
- High `SharedAppearance.swift:38` — Saffron default fails white-text contrast (S1).
- Medium `Theme.swift:135` — static Reduce Motion (S3). `PressableScaleStyle:295-297` and `motionSafeAnimation:153` depend on it.
- Medium `Theme.swift:252` — `title.uppercased()`; `:246-261` no `.isHeader`; `:248` `AnyView?` (S7).
- Medium `Theme.swift:267-285` — `SeeAllLink` hit area and label (S7, S12).
- Medium `Theme.swift:163-217` — glass on content (S8).
- Medium `SharedAppearance.swift:64` — `tulaBrandFallback` is a computed static that opens `UserDefaults(suiteName:)` on every access; called dozens of times per `body` and 5–10× per widget render. Cache in an `@Observable` theme store; this also removes the `let _ = themePresetID` hack at `TulaApp.swift:135`.
- Low `Theme.swift:69-76` — `UIDevice.userInterfaceIdiom` forces 6 grid columns even in compact iPad widths. Low `:87-95` `if/else` on size class gives content a new identity on iPad resize.

## 3. Home, cards, launch, catch-up

### `HomeView.swift` — DT FAIL · VO FAIL · Contrast FAIL · SwiftUI FAIL
- High `:1677-1756, 1779-1789, 1856, 1885-1890` — context-card heights pre-measured with UIKit `boundingRect` against `UIScreen.main.bounds.width`, then `.frame(height:)` + `.clipped()`; collapsed cards fixed 64pt. Clips at AX sizes and on iPad (content capped at 800pt).
- High `:3285-3342` `SwipeableContextRow` — gesture-only Log/Skip, no `.isButton`, no `.accessibilityAction`. Unreachable for VoiceOver/Switch Control.
- High `:1926-1937` — collapsed stack expands via transparent `Color.clear.onTapGesture` while cards have `.allowsHitTesting(false)`; nothing in the a11y tree exposes "expand".
- High `:1140-1145` — hero `accessibilityLabel` override drops month, delta badge, today line, streak, top category and the sparkline's own value.
- High `:1127-1133` — glass on the hero content card (S8).
- High `:2963-2976, 3037` — recent rows `.frame(height: rowHeight)` while `ExpenseRow` trailing stack can be 4 lines; clipped at default size.
- High `:3920-3926, 913-922, 2249-2272` — 12pt info glyph with no frame; 28×28 dismiss buttons (S12).
- Medium `:448-467, 1976, 2028, 355-384, 2659, 499-517` — `insights`, `isRuleFulfilled` (O(rules×expenses)), `SmartAmountPredictor.predict`, `last7DaysData` (7 filters) all run per body pass (S9).
- Medium `:1995-2041, 2300-2307, 2837-2928, 2503-2508, 1514-1520` — dead code: `activeContexts`, `activeContext`, `contextTrailingActions`, `upcomingSection`, `reviewBanner`, `quickLog`, `parseYMD`.
- Medium `:2090-2111, 2133-2154, 3014-3031` — per-card/per-row `confirmationDialog` (S10).
- Medium `:851-883, 1099-1100, 1134-1138, 3862-3873` — entrance offsets, pulses, and a `repeatForever` glow that runs even when `aiActive == false`, none gated on Reduce Motion.
- Medium `:1702, 3099` — `UIScreen.main` (deprecated for multi-scene).
- Medium `:1893-1896` — count badge: 11pt white on brand (3.2:1); VoiceOver reads "3" with no context.
- Medium `:2247-2283, 3922, 3684` — `.tertiary` on functional glyphs (~1.75:1; UI components need 3:1).
- Medium `:1267, 2613-2623, 2689` — `"\(count) tx"`, hand-pluralised strings (S11).
- Medium `:594-597, 2970-2972` — `.sensoryFeedback(trigger: editingExpense)` fires on set and on nil, plus `Haptics.tap()` → double haptics.
- Medium `:3140-3147` — Delete has confirmation but no Undo, while save/duplicate offer Undo via toast.
- Medium `:1801, 2291, 2877, 2923, 3337, 3414, 4405` — hard-coded radius 14 vs `CornerRadius.medium` 16; raw spacings 3/6/14.
- Medium `:766-769` — `UIAccessibility.post(.announcement)`; prefer `AccessibilityNotification.Announcement`.
- Medium `:1846-1849` — `ForEach` id embeds counts (`review-3`); card is torn down when the count changes, defeating the stack animation.
- Low `:909, 919, 2278, 4109` fixed icon sizes; `:1072-1076` watermark not `.accessibilityHidden`; `:157` empty `init`; `:3154` decorative arrow not hidden; `:3907` TextField relies on placeholder as label.

### `TulaBalanceView.swift` — DT FAIL · VO FAIL · Contrast FAIL · SwiftUI FAIL
- High `:40, 85, 98` — 10/11pt fixed fonts for "Spent"/"Left".
- Medium `:63` — whole view `.accessibilityHidden(true)` even when tilt + labels convey budget data; expose label/value when informational.
- Medium `:86, 99` — `tintColor.opacity(0.8)` 10pt text ≈ 2.4:1.
- Medium `:46, 52, 57` — static Reduce Motion (S3). Low `:44-50` `repeatForever` keeps running off-screen.

### `ExpenseRow.swift` — DT FAIL · VO FAIL · Contrast FAIL · SwiftUI FAIL
- High `:172-192` — a `Button` (items chip) nested inside a row that Home/Cards wrap in another `Button`; nested buttons don't reliably receive taps (`CatchUpCard.swift:21-24` documents this). Chip ~16pt tall.
- High `:227, 232` — 9pt tax/discount text in `.orange`/`.green` on white ≈ 2.1:1.
- High `:221-224, 141-143, 218` — amount `lineLimit(1)` with no `layoutPriority`; long INR strings truncate before the merchant does.
- Medium `:243-250` — label override drops EMI, Recurring, Receipt, AI, Review status.
- Medium `:140-215` — up to 5 chips in an HStack that never goes vertical at AX sizes.
- Medium `:251-263` — `.sheet` per row (S10). Medium `:194-202` Review chip orange-on-orange-tint ≈ 2:1. Medium `:274-275` `"Yest, \(time)"` concatenation. Medium `:401-405` `.tertiary` italic text. Medium `:206` `ForEach(id: \.offset)`.
- Low `:412` fixed 320pt preview; `:131-133, 313-315` fixed 38/56pt icon discs.

### `SwipeActionRow.swift` — dead code (no call sites). Delete, or replace with native `swipeActions` (iOS 27 supports it outside `List`). If kept: `:91-97` no `.isButton`; hidden actions remain in the a11y tree; `:143,149` ignore Reduce Motion; `:21,79` fixed 76pt action width.

### `CardsCarousel.swift` — DT FAIL · VO PASS · Contrast FAIL
- High `:40, 53, 316` — fixed 200/260pt card with 30pt fixed amount; overflows at AX3+.
- High `:275-278, 324-327` — `.white.opacity(0.65)` caption2 on `cardified()` colour: 2.6:1 on Slate, 3.3:1 on ochre.
- Medium `:60` static Reduce Motion. Low `:275, 324` `.uppercased()`; `:336-350` credit-limit bar lacks `accessibilityValue`.

### `CardsView.swift` — DT FAIL
- High `:426-430` — inline list `.frame(height: count * 72)` unscaled (Home uses a `@ScaledMetric` 70; inconsistent).
- Medium `:510-532` — empty state has no call to action. Low `:405-411` `allowsFullSwipe: true` vs Home's `false`; `:352-354` `.id` + `.transition` + `.animation` on the same view; `:359-378` header not `.isHeader`; `:287-291` manual plural.

### `ActivityRingView.swift` — PASS. Reference implementation for Reduce Motion (`:53`). Low: `:101-103` state mutation from inside `Canvas` draw closure; `:68-70` generic label "Activity ring"; `:18` fixed 16pt line width.

### `LaunchAnimationView.swift` — DT FAIL · VO FAIL · Contrast FAIL · SwiftUI FAIL
- High `:162-163, 273` — Skip is a hidden `onTapGesture`; VoiceOver users wait 3.5s with unlabeled dots. Add trait + label, and complete immediately when VoiceOver is running.
- Medium `:148-154` — white 0.92 on Saffron = 2.9:1; white 0.62 11pt = 2.1:1. Medium `:148, 151` fixed fonts. Medium `:183` static Reduce Motion path still shows ~1.2s. Medium `:231, 262` two haptics during a passive splash (HIG discourages). Medium `:27-39` vs `:273` doc says 2.95s, code 3.5s; a 3.5s branded splash on every cold launch is contrary to HIG. Medium `:187-295` chained `asyncAfter`; `onComplete` can fire twice (skip + original).

### `CatchUpCard.swift` — PASS (minor). Medium `:25, 85` 34pt dismiss; `:59-61, 82-84` `.tertiary` glyphs. Low `:45-48` headline `lineLimit(1)`; `:105-115` concatenated streak copy.

### `CatchUpSheet.swift` — DT FAIL · Contrast FAIL
- High `:253` — day chip `.frame(width: 52, height: 62)` with two text lines.
- Medium `:320-322` `ForEach(indices, id: \.self)` on a recomputed array; `:404-406, 277-279` brand text on `#F2F2F7` ≈ 2.85:1; `:282, 193-196` 9pt green check (2.1:1) and `.tertiary` xmark on 28pt button; `:324-332` "Nothing spent this day" styled like disabled text, no min height. Low `:382` manual plural; `:296` TextField placeholder-only label; no "all caught up" empty state.

### `TulaApp.swift`
- Medium `:396-399` — Add tab as `role: .search` (bug #7 above).
- Low `:135` `let _ = themePresetID` hack; `:189-194` onboarding is an interactively dismissible sheet (swipe-down marks it complete); `:376-394` Home/Stats own a `NavigationStack`, Budgets/Accounts get one here; `:137` global `.tint` propagates S1.

## 4. Add expense, voice, receipts, share extension

### `AddExpenseView.swift` — DT FAIL · VO FAIL · Contrast FAIL · SwiftUI FAIL
- High `:1324-1331` — dead Delete (bug #1). High `:175-355` — no discard confirmation (bug #8). High `:267-270, 2095, 2132` — Save stuck / double haptic (bug #10).
- High `:647` — 64pt fixed hero font. High `:1062-1066, 2477-2494` — category grid fixed 4/6 columns, `.caption2` + `lineLimit(1)` + `minimumScaleFactor(0.8)`; collapse to 2–3 columns when `dynamicTypeSize.isAccessibilitySize`, scale the 50pt circle.
- High `:1086-1108` — "More/Less" tile is `onTapGesture` with no trait or label. High `:1399-1432, 1467-1495` — icon-only 32×32 re-scan/replace/trash and save/close buttons with no labels. High `:1338-1350` — receipt thumbnail button unlabeled. High `:816-826` — split-row category `Menu` icon-only.
- High `:406-464, 2009-2025, 1967-1984, 185, 484, 501, 508` — `predictiveSuggestions` evaluated 4× per render; `prioritizedCategories`/`prioritizedAccounts` walk relationships per comparison, on every keystroke; `@Query` at `:24` loads all expenses.
- Medium `:1378-1386` white caption on brand + soft-deprecated `.foregroundColor`. Medium `:635-637` currency symbol `.tertiary`. Medium `:1218-1231` `detailRow` HStack never stacks; TextField collapses. Medium `:1162` `DatePicker("")` empty label. Medium `:1639-1665, 1359` OCR autofill silent; announce it and label the sparkle. Medium `:1266-1275` camera opened without `AVCaptureDevice.authorizationStatus` check; `.denied` gives a black viewfinder. Medium `:1469` `UIImageWriteToSavedPhotosAlbum` with no completion; checkmark shows even on failure. Medium `:571, 656` static Reduce Motion. Medium `:1022, 1071` `onTapGesture` on views carrying `.isButton` (no keyboard/pointer activation). Medium `:736-745` `enumerated()` + `splitRows[index]` in `onAppear` can go stale during animated removal. Medium `:2423-2425, 2480-2484` white on user-defined hex colours (NEEDS VERIFICATION; pick foreground by luminance).
- Low `:1124` merchant field lacks `.textContentType`; decimal fields have no keyboard Done. Low `:260-264` title as `.principal` Text loses heading trait. Low `:286-294` `asyncAfter` focus. Low `:653-654` `.contentTransition(.numericText())` on a live TextField can jump the caret. Low `:880` split field `.opacity(0.35)` when empty.

### `EditableExpenseCard.swift` — DT FAIL · VO FAIL · Contrast FAIL · SwiftUI FAIL
- High `:428-447` — confidence conveyed only by an orange pulsing ring (colour + motion), no a11y value, `repeatForever` ignores Reduce Motion.
- High `:192, 212, 154, 164, 293, 319` — fixed 48/26/8/10pt fonts.
- High `:186-221` — `if editingAmount { TextField } else { Button }` resets identity; `.decimalPad` has no return key and there is no keyboard Done on the black overlay, so focus cannot be resigned.
- Medium `:108-117` 8pt chip remove glyph (~20pt target). Medium `:92` `ForEach(id: \.offset)` with removal → wrong row removed after first delete. Medium `:259-261, 289-291, 114, 89` placeholders at white 0.45 (4.4:1), "ITEMS" at 0.35 (3.0:1). Medium `:126-141` confidence row not combined. Medium `:146-168` category Menu unlabeled. Medium `:64-77, 240, 276` hard-coded `.white` assumes black host. Medium `:343-344` forbids future dates while AddExpenseView allows them.
- Low `:335-337` `DateFormatter()` per render; `:461-512` `.frame(height: 54)` buttons with text.

### `FormattedAmountField.swift` — PASS with notes
- Medium `:58-64` — only the grouping separator is stripped before `Double(cleaned)`; in comma-decimal locales `12,5` returns nil (NEEDS VERIFICATION against `Currency.locale`).
- Low `:23-24` no keyboard Done. Low `:27-28` label hard-coded "Amount" (every split row is "Amount"); `accessibilityValue("empty")`.

### `VoiceInputOverlay.swift` — DT FAIL · VO FAIL · Contrast FAIL · SwiftUI FAIL
- High `:274-285` — close button icon-only, no label, 36×36.
- High `:139-143, 1080-1096` — Listening/Processing/Ready never announced; no focus move to the result card.
- High `:340-345, 606, 600, 858` — fixed 26/32/22pt fonts.
- High `:327-333, 382-384, 462-465, 368-376, 502-503, 866-868, 749-752, 89` — white at 0.1–0.35 opacity on black: 1.2–3.0:1. Floor text alpha at 0.6 or use `.secondary` on a dark-scheme host.
- High `:429-437` — white headline on brand buttons (S1).
- High `:148-232, 1266-1330, 1337-1426, 1485-1504, 557-568` — five drifting blurred orbs, a 60 Hz `Timer.publish` Canvas, 60 Hz audio ring, pulsing dot and word "flight", none consult Reduce Motion; timers keep running off-screen.
- Medium `:523-576` classified words are separate VO elements with role by colour only. Medium `:340` transcript lacks `.updatesFrequently`. Medium `:412, 431, 379` fixed-height rows with text. Medium `:1004, 1067, 1076, 1086-1096` ~2.2s artificial delay and four haptics in ~1.3s. Medium `:991, 1008, 1086, 1092` `asyncAfter` mutations not cancelled on dismiss. Medium `:135` mic-denied Cancel skips `onDismiss()`. Medium `:730` `ForEach(indices)`. Medium `:589-636` preview pill not combined.
- Low `:1431-1481, 1593-1602` dead `OrbitRing`, `resolveFromRules`; `:981-982` pointless `Task.detached`; `:234-252` palette rebuilt 5× per body.

### `ExpenseTextEffects.swift` — DT FAIL · VO FAIL
- High `:102` `RollingAmount` fixed 48pt. Medium `:111-123` VO may read intermediate count-up values. Medium `:81, 41, 119` shimmer/blur/count-up ignore Reduce Motion. Low `:71` mask renders content twice per frame.

### `ReceiptPicker.swift`
- Medium `:32-39` no camera authorization check. Medium `:85-137` coordinator dismisses the UIKit picker that is the SwiftUI cover root while the caller also flips state; likely the root of the "close tap bleeding into Save" comment at `AddExpenseView:347-349`. Low `:39` silent library fallback.

### `ReceiptGalleryView.swift` — DT FAIL · VO FAIL
- High `:16-17, 112-113` — faults every expense's image blob, then decodes full JPEGs per visible cell per body pass (and per search keystroke). `#Predicate` on `receiptImageData != nil` + `preparingThumbnail` cache.
- High `:129` 9pt fixed text (below Apple's 11pt floor). Medium `:107-139` thumbnail not labeled as a receipt. Medium `:47-51, 128-130` three fixed columns + `lineLimit(1)`. NEEDS VERIFICATION `:125-134` text on `.ultraThinMaterial` over arbitrary photos; add a scrim. Low `:71-73` `.tertiary` count.

### `ReviewQueueView.swift` — mostly PASS
- Medium `:139-158` single tap categorises and removes the card with no undo. Medium `:266-281` chip text in category hex on 18% tint (NEEDS VERIFICATION; light hexes fail). Medium `:32-39` `topCategories` faults every category relationship per body. Low `:214-229` header never stacks; `:125` 56pt icon; `:12` `@AppStorage` instead of `@PrimaryCurrency`; `:287-289` `DateFormatter()` per row.

### `ShareRootView.swift` — DT FAIL · VO FAIL · Contrast FAIL · parity FAIL
- High `:200-227, 601-616` amount not editable (bug #9). High `:21, 390-395, 710-716` hard-coded `₹` and Saffron (bug #9); `Currency.swift` is already in the TulaShare target. High `:39-47, 584-592` close buttons unlabeled; `:557-564` receipt image `onTapGesture` with no trait. High `:204, 662, 686` fixed 52/64/44pt.
- Medium `:606-614, 313-320` white/brand text contrast; `:423-425, 462-464, 540-542` real values shown in `.tertiary`. Medium `:618-626` Cancel ~22pt tall. Medium `:510-528` label+TextField rows never stack; TextField text `.secondary`; no `autocorrectionDisabled` (main app has it); no `.submitLabel`. Medium `:87-102, 645-679` loading/saving/saved not announced; saved view auto-dismisses in ~600ms. Medium `:209-213` sparkle unlabeled.
- Low `:270-275` date read-only here, editable in app; `:404-409, 443-448` checkmarks should be `.isSelected`; `:241-244, 264-267` manual `Binding(get:set:)`; `:813, 756` `repeatForever` ignores Reduce Motion; `:191, 253` `.secondarySystemBackground` vs app's grouped variant.

### `OCRDebugView.swift`
- Medium `:8` — unreferenced anywhere, yet compiled into release (strings "OCR Debug" ship). Wrap in `#if DEBUG` or delete. Low `:34, 40` fixed sizes; `:107-109` unlabeled picker; `:213-214` temp PDF never removed.

## 5. Lists, accounts, budgets, stats

### `AllExpensesView.swift` — a11y PASS
- Medium `:317-334` per-row `confirmationDialog` (S10). Medium `:57-71, 80-114, 116` `filtered`/`sections`/`grandTotal` recomputed per body (S9). Medium `:337-348` section header HStack never wraps. Low `:157` root `.animation` not motion-aware; `:181, 234` `asyncAfter` focus and haptic on sheet close; `:257-258` manual plural; `:247-252` dead `showsDoneButton` branch.

### `ExpenseFilter.swift` — DT FAIL · VO FAIL · Contrast FAIL
- High `:477-487` chip remove button 9pt glyph, ~15pt target, no label. High `:348-377, 267-284` `FilterChip` and date-preset rows never expose `.isSelected`. High `:363, 368` white text on raw category colour (`#F2C94C` 1.6:1, `#56CCF2` 1.9:1, `#6FCF97` 1.9:1, `#FFD43B` 1.5:1); route fills through `cardified()`.
- Medium `:81-83` `DateFormatter()` per call with hard-coded `"d MMM"`. Medium `:186-189, 312-337` sheet-on-sheet for custom range. Medium `:200-214, 235-249` horizontal chip strips inside a Form row hide options. Low `:387-388` duplicate `@Query`s; `:106-111` `last30Days` time-of-day sensitive.

### `AccountsView.swift` — DT FAIL · VO FAIL · Contrast FAIL
- High `:75-78` rows tappable only via `onTapGesture`, no trait/combine. High `:389-400` colour swatches bare `Circle().onTapGesture`. High `:474-488` `iconCell` same + fixed 44pt frame around scalable glyph. High `:481` white on palette colour.
- Medium `:179-181` "Restore" caption in brand colour (3.2:1). Medium `:29-41` no empty state. Medium `:145-152` chevron implies push but row opens a sheet. Low `:70` double-uppercased; `:50-54` "+" unlabeled; `:517` every new account `sortOrder: 100`.

### `AccountDetailView.swift` — DT FAIL · VO FAIL · Contrast FAIL
- High `:230` 38pt fixed hero. High `:447-473` plain tap on an adjustment row opens a delete confirmation with no hint. Medium `:361-381` sort menu icon-only 28pt. Medium `:249-273` credit bar no value. Medium `:314-333` four 48pt action buttons in an HStack overflow at AX sizes. Medium `:599-600, 636, 660, 689` amounts in `.green`/`.orange`/`.blue` at 15pt. Medium `:54-113, 349-351` `timeline` recomputed ≥5× per render. Medium `:391` `enumerated()` + `id: \.offset`. Low `:264` manual percent; `:221` `.uppercased()`.

### `TransferFormView.swift` — DT FAIL · VO FAIL
- High `:280-297` account chips `onTapGesture`, no traits, locked state only via `.opacity(0.4)`. High `:215-235` swap control unlabeled. Medium `:171, 176` 52pt fixed; zero-state `.tertiary`. Medium `:327, 371, 381` `.frame(width: 80)` label columns. Medium `:372, 382` TextField/DatePicker labels disconnected. Medium `:266-275` selected chip jumps to index 0. Low `:152` `asyncAfter`; `:133-142` no dialog message.

### `UpdateBalanceView.swift` — Medium `:68` 44pt fixed. Low `:76` no delta direction; `:102` `asyncAfter`.

### `CategoriesView.swift` — DT FAIL · VO FAIL · Contrast FAIL
- High `:314-334, 449-463` swatches/icon cells `onTapGesture`, fixed 44pt. High `:456` white glyph on palette colours. Medium `:327-333` checkmark means "already used", conflicts with "selected". Medium `:51-77` archived row inner Button + outer tap. Medium `:152-154` `totalSpent` faults relationship per row. Medium `:192` row `.opacity(0.6)` drops caption to ≈2.3:1. Low `:69` Unarchive brand-on-tint ≈2.9:1; `:91-106` two buttons in one `ToolbarItem`, "+" unlabeled; `:13` `@AppStorage`; `:288` unused state; `:406, 420` headers not `.isHeader`.

### `BudgetsView.swift` — DT FAIL · Contrast FAIL · SwiftUI FAIL
- High `:1104-1141` `List` nested in `ScrollView` with `.scrollDisabled(true)` and `.frame(height: count * 72)`; rows clip/overlap on any size bump. High `:20, 84, 93-94, 546-547, 607-612` `@Query` of all expenses, each `BudgetCard` runs 5+ full scans; `sectionedBudgets` sorts by `progress` (2 scans per comparison).
- Medium `:446, 451, 476, 728-730, 720-725, 1014-1019` status captions in `.red`/`.orange`/brand-on-tint (2.2–3.5:1). Medium `:497, 655, 665, 993, 1002, 1064, 1095` fixed fonts; `:657, 707, 996` fixed frames. Medium `:563-585` stacked bar no a11y, no legend. Medium `:1061-1078` `.secondary` on `.ultraThinMaterial` over status tint (NEEDS VERIFICATION). Low `:245` hard `\n`; `:104` manual plural; `:479-483` "—" read as "dash"; dead `barAnimated:542`, `delete:275-279`, `editingBudget:24/228`, `BudgetProgressBar:780-858`; `:393, 1084` headers not `.isHeader`.

### `BudgetFormView.swift` — Medium `:120` zero-state `.secondary.opacity(0.4)` ≈1.5:1; `:190, 198` white on raw category colour; `:145, 235` `.tertiary`; `:167-211` preselected chip may be off-screen (add `scrollTo`). Low `:114, 181` fixed fonts; `:175, 202, 182` hand-rolled springs / un-gated `symbolEffect`; `:180` no-op ternary; `:203` redundant `.isButton`; `:93-98, 286-299` state hydrated in `onAppear` (re-hydrates after nested sheet, discarding edits).

### `StatsView.swift` — DT FAIL · VO FAIL · Contrast FAIL
- High `:911-922` `.accessibilityElement()` on the chart Card swallows the drill-down pill Button and its long-press. High `:1319-1327` calendar numeral switches to white at `intensity > 0.5` (brand at 35–60% over white → 1.5–2.0:1). High `:1759-1801` `categoryRow` `GeometryReader` locked to 52pt with two text lines.
- Medium `:546-580` period chevrons icon-only 28pt. Medium `:601-616` trend badge red/green on tint ≈1.9–2.9:1. Medium `:1103-1120` bars coloured by top category with no legend. Medium `:1696, 1721-1748` legend shows 4 of up to 6 slices. Medium `:1919-1925` `DonutSlice.id = UUID()` per render kills `contentTransition`. Medium `:1287-1342` calendar cells lack `.isSelected`/"Today". Medium `:904-907` Day Story only via undiscoverable long-press. Medium `:1262, 1377, 1387, 1445, 1494, 1322` `.tertiary`/`quaternary` text. Medium `:127, 214-228, 1088-1101` `rangeExpenses` refiltered per bucket/bar/cell. Low fixed fonts `:489, 799, 820, 1320, 1377, 1387, 1459, 1468, 1795, 1857`; `:1677` 120pt donut with `title3` inside; `:756-763` inert context-menu rows; `:257-259, 1706, 1756` manual number formatting; `:757, 1259, 1275, 1813` `id: \.offset`; `:658` no-op ternary; `:1077, 28` unused; `:1024` `.shadow` on a 220pt Chart; `:350-357` `.sheet(isPresented:)` + force-unwrap.

### `EMISetupSheet.swift` — a11y PASS. Medium `:81-102` `Text("…" + "…")` concatenation produces a `String` (untranslatable). Medium `:49, 60, 63, 36-38` raw `TextField` + `Double(text)` for money; reuse `FormattedAmountField`. Low `:119` `%.0f` rounds paise; `:54` manual plural; `:113-114` no reason shown when Create is disabled.

## 6. Settings, onboarding, data, app lock

### `SettingsView.swift` — all FAIL
- High `:469-471, 578-580` "Configured" `.green` caption 2.2:1. High `:870-889` App Lock enabled without policy check (bug #4).
- Medium `:205-219` `exit(0)` to "restart" for theme change (HIG: never quit programmatically); parked but ships. Medium `:464, 573, 780-789, 872, 885, 925, 927` `CloudAIConfig.load()` 6× per body; `LAContext` built per render; `.id(configVersion)` hack. Medium `:185, 480, 589, 609` presentations on List rows (S10). Medium `:230-240` `RemindersView` pushed but wraps its own `NavigationStack` → nested bars; `showingReminders:66,117` dead. Medium `:395-429, 1036-1062, 1089-1116` provider/currency/theme selection exposed only as a checkmark image, no `.isSelected`. Medium `:178, 291, 340, 473, 582, 602, 904, 1000, 1015` decorative chevrons/tile symbols read by VoiceOver. Medium `:465-467, 574-576` "Not set" `.red` caption. Medium `:1281` `.tertiary` footnote. Medium `:1105, 1134, 1129-1136` fixed fonts and 80×32 preview frame. Medium `:415, 903, 998` `lineLimit(1)` subtitles.
- Low `:9-15, 97-105` doc/section mismatch; Privacy holds backups, Tools mixes Transfer with export. Low `:31-34` literal app-group id. Low `:497-508, 620-631` `if showKey { TextField } else { SecureField }` drops focus. Low `:1217` `enumerated()` ids. Low `:109` Done placement inconsistent across sheets.

### `RecurringRulesView.swift` — DT FAIL · VO FAIL · Contrast FAIL
- High `:576-583` urgency badge 9pt white on `.green`/`.orange`/`.red`. High `:1058-1077` weekday buttons 36×36, labeled "S"/"T", no `.isSelected`, white on brand. Medium `:589` label override drops Paused/Overdue/"Missing category"/next date. Medium `:587, 573` paused row `.opacity(0.6)`. Medium `:79` "+" unlabeled. Medium `:547` 10pt warning icon. Low `:441` hard `\n`; `:855, 862` manual plural; `:67` empty subtitle; `:42-44, 500, 577` per-rule recomputation. Delete confirmations are correct.

### `RemindersView.swift` — Medium `:130-131` red footer 3.2:1. Medium `:142-144` `authStatus` fetched once; stays disabled after enabling in iOS Settings (re-query on `scenePhase`). Medium `:155-190` denial snaps toggle off silently. Low `:122-133` denied explanation at the bottom; `:34` inner `NavigationStack`.

### `ExportView.swift` — Medium `:112-127` export runs synchronously on main; large PDFs freeze UI. Medium `:68-75` white on brand. Low `:137-139` `extension URL: @retroactive Identifiable`.

### `ImportView.swift` — DT FAIL · VO FAIL · Contrast FAIL
- High `:389-421` every failure path silently dismisses the sheet. High `:190, 207, 334, 277` fixed 100pt label widths, 44pt icon, `lineLimit(1)`. Medium `:287, 304, 296-298, 348-350, 261-263` `.tertiary`/opacity/orange/green text. Medium `:273-305` preview rows read as 4–5 fragments. Medium `:292` `%.2f` ignores currency. Low `:20, 85-89, 104-136` unreachable placeholder; `:59-75` no back from preview.

### `BackupRestoreView.swift` — High `:214-220` "Restore from Backup" in `.orange` 2.2:1. Medium `:153-157, 222-226` red error captions. Low `:59-75` busy overlay not announced; `:113-116` `.newPassword` triggers strong-password UI; `:296-304` temp file written in `makeUIViewController`. Restore confirmation flow is correct.

### `OnboardingView.swift` — all FAIL
- High `:118-149, 153-180, 267-288, 292-334, 338-413, 419-477` six of seven pages have no `ScrollView`; overflow at AX sizes. High `:122-127` 120pt font, `sin(Date())` in body, `repeatForever` keyed on a continuously changing value, parallax + pulse ignore Reduce Motion. High `:383-402, 564-571` ~30pt chips and ~26pt "Allow" buttons; chips never wrap.
- Medium `:542-543` `permissionTile` combines children including the Allow Button (NEEDS VERIFICATION whether it survives). Medium `:82` Skip hidden with `.opacity(0)` stays hit-testable. Medium `:368-369, 432` fixed 48/52pt. Medium `:405-407, 618-626, 399, 570` `.tertiary` / white on brand. Medium `:96` page indicator removed and replacement unlabeled. Low `:556-562` "Skipped" shown after explicit denial; `:502, 530` `lineLimit`.

### `OnboardingAccountSetup.swift` — Medium `:81-83` `.tertiary`. Low `:17-19, 34-38` green icon on tint 2.2:1; `:75, 78` redundant trait / empty hint; `:73-74` un-gated scale.

### `OnboardingFeatureDemo.swift` — High `:21-38` `.frame(height: 56)` with body text. Medium `:85-86` replay `onTapGesture` no trait; live typing read by VoiceOver. Medium `:43-45, 89-100` pill text on tint 2.0–2.8:1. Low `:42-46` pills never wrap; `:125-138` not motion-gated; `:118-132` three haptics per autoplay loop.

### `OnboardingProgressBar.swift` — Medium `:14-27` no a11y element/value; replace with `ProgressView(value:total:)`. Low `:26` hand-rolled spring.

### `AppLockManager.swift` — High `:45-57, 110-120` all `LAError`s collapse to `false` (bug #4). Medium `:76, 80, 97` fixed 80/48pt and 200pt width. Medium `:94-99` white on brand for the only control. Low `:75-81` watermark and lock icon not hidden from VoiceOver.

## 7. watchOS app and complication

### `QuickLogView.swift` — DT FAIL · VO FAIL
- High `:102-109` dictation `TextFieldLink` icon-only, no label. High `:73, 143` "⌫" key read as the glyph. Medium `:81-87` amount not announced (`.updatesFrequently`). Medium `:205` 10pt fixed. Medium `:167, 120, 105` keys/Next/mic at 30pt height (watch guidance ~38pt). Medium `:249-252` chip names truncate on 41mm. Medium `:244-256, 200, 275` SF Symbol names leak into VoiceOver. Low: no Digital Crown alternative for amount.

### `WatchRootView.swift` — VO FAIL
- High `:94-97` failures shown with checkmark (bug #5). Medium `:72-75, 91-107` status footer is the last section of a scrolling list; off-screen on 41mm. Medium `:147-161` `WeekTrailView` no a11y. Medium `:171-195, 118-142` rows/header read as fragments. Medium `:120` no `isLuminanceReduced` handling; apply `.privacySensitive()` in always-on. Low `:98-101` `isCompanionInstalled` never surfaced; `:59-65` full-swipe delete no undo; `:103-105` `.tertiary`.

### `TulaWatchApp.swift` — Low `:15-16` no app-level `.tint`. `WatchColor.swift:10` — Low: accent hard-coded to Saffron; carry theme hex in the snapshot. `WatchSessionStore.swift:35, 254-262` — Medium: `statusMessage: String?` loses success/failure; use an enum.

### `TulaWatchComplication.swift` — VO FAIL
- Medium `:99-115` circular packs icon + amount + "today" (HIG: one glanceable number). Medium `:94-96` + `Currency.swift:108` `compact` truncates (₹1,999 → "₹1K"). Medium `:103, 135` `indianrupeesign` regardless of currency. Medium `:100-116, 140-160, 166-182` no labels; `WeekBars` unlabeled. Low `:111` 9pt fixed; `:74` `renderingMode` unused; `:146-148` hero amount not `.widgetAccentable()`. Positives: `.privacySensitive()` on all families, `containerBackground`, midnight rollover, `widgetURL`.

## 8. iOS widgets

### `Tula_Widget.swift` — all FAIL
- High `:846-905` Quick Add small widget `Link`s (bug #2). High: no `.privacySensitive()` anywhere (bug #3). High `:887-889, 898-900, 920-922` icon-only tiles unlabeled. High `:203-212, 446-450, 611-620, 715-719, 1025-1029` watermark `Text("तु")` read on every widget; move into `containerBackground`.
- High (DT) 38 fixed `.system(size:)` fonts, many ≤10pt (`:246, 271, 340, 401, 489, 551, 657-664, 1064-1068, 1085, 1097, 1125, 1129`, `:1351` = 7.5pt); `:1356` day labels pinned to 12pt width.
- High (contrast) `:250, 653, 815, 1065, 1082` `.green`/`.red` 9–13pt text. Medium `:1094, 877, 889, 900, 1355` brand text on white. Medium `:490, 553, 657, 665, 673, 730, 1086, 1098, 1130` `.tertiary` ≤10pt.
- Medium `:324-336, 255-267, 391-399, 1050-1060` hand-drawn ring/bars with no value; use `Gauge`. Medium `:243-251, 645-668, 1074-1082` delta uses `abs()`; direction only by arrow + colour. Medium `:140, 430, 580, 703, 843, 943` `.contentMarginsDisabled()` on every widget while views re-add padding; `RectangularTodayView:359-413` has no padding. Medium `:63-101` 17 near-identical timeline entries with `.after(15 min)` burns reload budget. Medium `:48-53` `getSnapshot` ignores `isPreview` (gallery shows ₹0). Medium (NEEDS VERIFICATION) `:529-533, 802-806, 877-905` no `widgetRenderingMode` handling for tinted/accented. Low `:1155-1159` `Slice.id = UUID()`; `:1214-1362` raw `Path` charts with no a11y; `:245, 663, 1084` `ViewThatFits` candidates.

### `Tula_WidgetControl.swift` — High `:12-54` untouched template (bug #6). `Tula_WidgetBundle.swift` — fully commented-out duplicate; delete. `WidgetSnapshot.swift:33-34, 48` — `topBudgets` never rendered; doc says 4 rows, widget shows 3.

---

## 9. Suggested order of work

1. Functional bugs #1–#10 above (one afternoon; all small).
2. S1 brand palette + `Color.onBrand`, S3 Reduce Motion environment, S7 `SectionHeader`. These three fix hundreds of call sites at once.
3. S2 Dynamic Type: `HeroAmountText` first, then widget fonts, then the fixed-height containers in S6.
4. S4 VoiceOver traits on custom tap targets, plus labels on icon-only buttons (watch, widget, voice overlay, share extension).
5. S5 status-colour text and `.tertiary` cleanup.
6. S9/S10 performance and presentation hoisting, then dead-code removal (`SwipeActionRow`, `OCRDebugView`, HomeView dead sections, `OrbitRing`, template control).
