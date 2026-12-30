# TulaTests

Unit cover for the gap-aware catch-up work. **The Xcode target does not exist yet** — the project has exactly two products (`Tula`, `TulaShare`), so these files are on disk but not yet compiled.

## Adding the target (one time, ~30 seconds)

1. **File → New → Target → Unit Testing Bundle**
2. Product Name: `TulaTests` · Target to be Tested: `Tula`
3. Xcode creates the target with a `TulaTests` group. Because the project uses Xcode 16 synchronized file groups (`objectVersion = 77`), **delete the placeholder file Xcode generates** and point the group at this existing folder — every file here is picked up automatically.
4. `⌘U`

The target was not added by script on purpose: hand-editing `project.pbxproj` to add a `PBXNativeTarget`, its build phases, and a scheme entry is easy to get subtly wrong and impossible to verify without a macOS build, which is not available in this environment.

## What is covered

| Suite | Covers |
|---|---|
| `LoggingStreakTests` | today counts (regression on the old `-1 day` walk), gaps terminate, no-spend days bridge, **backfill repairs the streak**, order independence, lookback bound |
| `CatchUpDetectorTests` | window clamping to first expense, today excluded, lookback cap and truncation, no-spend resolution, expense-beats-stale-marker, `notBefore` horizon, recurring filters (auto-generated excluded, paused excluded, paid bills excluded) |
| `UnderBudgetStreakTests` | **regression on the unlogged-day bug** — silent days no longer inflate the streak; over-budget still breaks; no-spend days still count |
| `BankMessageParserTests` | amount/direction/account/merchant/reference/date extraction, balance and helpline traps |
| `BankFormatAuditTests` | **SBI amount bug** (no currency marker; masked account never the amount), HDFC/ICICI/Axis/Kotak/PNB/BoB/Canara/Union formats, OTP/statement/mandate/decline/promo rejection, bank email phrasing |
| `TransactionDedupeTests` | duplicate-alert comparison rules |
| `MerchantSuggestionEngineTests` | merchant canonicalisation (case/accents/punctuation/bank-alert noise merge, conservative stripping, clean display spelling), prefix-on-any-word matching, frecency ordering, exact-amount boost, rule-over-history and user-over-default category precedence, mode category/account, stable ids |
| `ExpenseInterpreterTests` | the shared text and voice parser: whole figures (`1,25,000`, `1.5 lakh`, `dedh sau`), counts, weights, dates and times never read as the price, several expenses in one sentence, bills with priced items, accounts, corrections, what must ask, alternative transcripts |
| `DateAnchoringTests` | day words resolve against the day being filled in; `DayKey` round-trips; `NoSpendDayStore` marks, persists, prunes |
| `EntitlementsTests` | contract payload decoding (ms dates, promo, unknown values), feature access per plan, Free caps and `softLimit`, downgrade "Paused · Plus" ordering, 3-month stats window, insight/theme gating, 7-day offline cache and expiry rules, store-plan merge, Tula ID; `TrialEndingPolicyTests`; `PerDayFramingTests` (contract copy) |
| `AIRoutingTests` | route chains per plan (Free rules-only, Plus receipts via Tula AI + BYOK, Pro override), consent/transport/quota preconditions, Gemini → JSON Schema conversion and Plus item stripping, request clamping and payload fields, response parsing, UTC quota month; `TulaAITransportTests` drive `CloudAIParser` through a fake transport (success, quota fallback reported once, receipt without image refused) |
| `ExportManifestTests` | "Export all my data" file list, receipt naming, README contents |
| `MonthlyReportTests` | paise totals and previous-month change, top-5 categories with share/change, monthly budgets within/over, biggest expense, bills, no-spend days, contract wire keys, 1st-09:00 notification date and copy, email retry outcomes, eligible months |
| `ReportInsightsTests` | v1.4 story: verdict tones and headlines, wins ranking and thresholds, category-up with "mostly <merchant>", ₹500-rounded budget suggestion, raise-or-keep, loans never flagged, big expense / weekend / no-spend tip, title/detail/kind limits, set-aside classification and exclusion from spend, whole-rupee formatting |
| `PrivacyTests` | PIN validity, salted PBKDF2 hash/verify (RFC 7914 vector), constant-time compare, lockout schedule (5 free, 30s/1m/5m/15m/1h) and persistence, PIN-vs-biometrics rule (24h cold start, enrollment change), private scope decision and merchant patterns, split / "Private" aggregate, report exclusion and one-total mode, on-device-only AI routing and guard, account-export bundle filtering, encrypted export round-trip, amount redaction, generic notifications, Pro gating |

## Notes

Everything under test takes an injected `now` and `calendar`, so the suites pin a UTC gregorian calendar via `TestCalendar` and cannot pass locally while failing in CI on a time-zone difference.

The one exception is `UnderBudgetStreakTests`: `InsightEngine.underBudgetStreak` reads `Calendar.current` and `Date.now` internally, so those cases build dates the same way. The only theoretical flake is a run that straddles local midnight. If that ever bites, add injected `now`/`calendar` parameters to the public `underBudgetStreak` the way `LoggingStreak.current` has them.

No `ModelContainer` is needed anywhere — SwiftData `@Model` instances are ordinary objects until inserted, and none of these suites insert.
