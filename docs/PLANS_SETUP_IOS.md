# Plans, Tula AI, trial and account — iOS setup

The plans code (`Tula/Entitlements.swift`, `Tula/AIRouting.swift`, `Tula/Plans/`) builds **without** any of the steps below: everything Firebase or RevenueCat is behind `#if canImport(...)`, and at runtime the app falls back to Free with on-device parsing when `GoogleService-Info.plist` or the RevenueCat key is missing (the paywall then says "Purchases unavailable"). Do these steps to switch the real thing on.

Contract: `tula-backend/docs/CONTRACT.md` (v1.2). Firebase project `tula-balance-spend`, Functions region `asia-south1`.

## 1. Swift packages (Tula app target only)

File › Add Package Dependencies…

| Package URL | Version rule | Products → target **Tula** |
|---|---|---|
| `https://github.com/firebase/firebase-ios-sdk` | Up to Next Major from 12.0.0 (13.x also works) | `FirebaseAuth`, `FirebaseFunctions`, `FirebaseAppCheck`, `FirebaseMessaging` (FirebaseCore comes with them) |
| `https://github.com/RevenueCat/purchases-ios-spm` | Up to Next Major from 5.0.0 | `RevenueCat` |

Do **not** add these products to `TulaShare`, `Tula WidgetExtension` or the watch targets. The share extension compiles `AIRouting.swift` / `Entitlements.swift` but never imports Firebase; it reads the plan from the App Group mirror.

## 2. Firebase config

1. Firebase console › Project settings › Your apps › iOS app `com.app.tula-native` (App ID `1:826687779594:ios:03b50122dfa9800fed00f3`) › download `GoogleService-Info.plist`, or `npx firebase apps:sdkconfig IOS <that App ID> --project tula-balance-spend`. The older `com.app.Tula` app is unused.
2. Put it at `Tula/GoogleService-Info.plist`. The `Tula` folder is a synchronized group, so it joins the Tula target automatically. Check File Inspector › Target Membership: **Tula only** (untick TulaShare/widget if Xcode ticked them).
3. It is gitignored (`.gitignore`); every developer downloads their own copy.

## 3. RevenueCat key (xcconfig → Info.plist)

1. `cp Tula/Config/Secrets.xcconfig.example Tula/Config/Secrets.xcconfig` and set `REVENUECAT_API_KEY = appl_…` (RevenueCat › Project › API keys › App Store public key). `Secrets.xcconfig` is gitignored.
2. Project › Info › Configurations: set **Debug** and **Release** of the **Tula** target to `Secrets` (Tula/Config/Secrets.xcconfig).
3. `Tula/Info.plist` already contains `RevenueCatAPIKey = $(REVENUECAT_API_KEY)`. An empty or unexpanded value counts as "no key".
4. If Xcode lists `Secrets.xcconfig(.example)` under Tula › Build Phases › Copy Bundle Resources, remove it there (Target Membership: none).

`Info.plist` also sets `FirebaseAppDelegateProxyEnabled = NO`: no swizzling of the notification delegate the app already owns, so `TulaAppDelegate` hands the APNs token to Firebase itself.

## 4. Capabilities (Tula target › Signing & Capabilities)

- **Sign in with Apple** (adds `com.apple.developer.applesignin`). Also enable Apple as a sign-in provider in Firebase console › Authentication › Sign-in method (Services ID not needed for native iOS).
- **App Attest** (adds `com.apple.developer.devicecheck.appattest-environment`; Xcode sets `development` for debug, use `production` for App Store builds).
- **Anonymous** sign-in must be enabled in Firebase Authentication.
- DeviceCheck needs no capability; the backend holds the DeviceCheck key.
- In-App Purchase capability is implied by StoreKit; add it if Xcode asks.

## 5. App Check

- Devices use App Attest (`AppAttestProvider`); the simulator uses `AppCheckDebugProvider` (`TulaAppCheckProviderFactory` in `Tula/Plans/TulaBackend.swift`).
- Simulator: run once, copy the debug token printed in the Xcode console (`Firebase App Check debug token: …`) into Firebase console › App Check › Apps › iOS › Manage debug tokens.
- Register the iOS app for App Attest in Firebase console › App Check before enforcing.

## 6. App Store Connect / RevenueCat

- Products: `tula_plus_monthly` ₹59, `tula_plus_yearly` ₹499, `tula_pro_monthly` ₹129 with introductory offer ₹99 × 3 months (pay as you go), `tula_pro_yearly` ₹1,299 with introductory offer ₹899 for 1 year (pay up front or pay as you go). **No free-trial offers** — the 14-day trial is Tula's own reverse trial.
- RevenueCat: entitlements `plus` and `pro` (attach `pro` to Pro products only), offering `default` with custom packages `plus_monthly`, `plus_yearly`, `pro_monthly`, `pro_yearly`.
- Offer codes: create them in App Store Connect; users redeem in Settings › Plan › Redeem code (Tula launch codes first, App Store codes as the fallback).
- Webhook: RevenueCat › Integrations › Webhooks → the `revenuecatWebhook` function URL with the bearer secret.

## 7. Legal

`TulaLegal.baseURLString` (`Tula/Plans/Legal.swift`) = `https://tula.app`; Terms `/terms`, Privacy `/privacy`. Bump `TulaLegal.currentTermsVersion` when the Terms change — existing users get a one-time "We've updated our Terms" sheet.

App Store Connect: add the same Privacy Policy URL, a Terms of Use (EULA) link in the app description, and update the privacy nutrition label (identifiers: user ID; purchases; user content sent to Tula AI only with consent).

## 8. Monthly report (contract v1.3)

- `Tula/Info.plist` › `BGTaskSchedulerPermittedIdentifiers` now lists `com.app.Tula.monthlyReport` next to `com.app.Tula.widgetRefresh` (already committed in the plist; keep both). Background Modes › Background fetch is already on.
- Reports are built on device on the 1st (BGAppRefreshTask) or the first foreground after it, kept for 12 months, and announced by a local notification on the 1st at 09:00.
- The email toggle (Settings › AI & reports › Reports) needs a linked Apple account with a verified email and calls `setReportEmail` / `submitMonthlyReport`.

## 9. Push and in-app messages (contract v1.8)

1. **Push Notifications** capability on the app id `com.app.tula-native`. The entitlement (`aps-environment`) is in `Tula/Tula.entitlements`; with automatic signing Xcode adds the capability and the new profile itself. `development` in the file is right: Xcode signs App Store and TestFlight builds with `production`.
2. Apple Developer › Certificates, Identifiers & Profiles › Keys: an **APNs** key (.p8, for sandbox and production). It downloads once.
3. Firebase console › Project settings › Cloud Messaging › the iOS app `com.app.tula-native` › APNs authentication key: upload it with its Key ID and the Team ID.
4. Deploy the backend before the app. An older backend refuses `appVersion`, so every plan refresh would take a second call without it.

Without these steps the app works as before; the log (`Push`) says why there's no push. In the app's code: `Tula/Messages/`. Feature counts (`usageCounts`) are in `Tula/Usage/`: nothing is counted before the Terms of 2027-01-01 are accepted. The token API is used on purpose (`FirebaseMessagingInstallationIdEnabled` stays unset): the server sends to tokens.

## 10. Tests

`TulaTests/EntitlementsTests.swift`, `AIRoutingTests.swift`, `ExportManifestTests.swift` use Swift Testing. Add the TulaTests target as described in `TulaTests/README.md`.

## Where things live

| Area | File |
|---|---|
| Plan model, gating, offline rules, App Group mirror | `Tula/Entitlements.swift` (also in TulaShare) |
| AI routing, `ai` callable contract, consent, quota, counters | `Tula/AIRouting.swift` (also in TulaShare) |
| Firebase Auth / Functions / App Check | `Tula/Plans/TulaBackend.swift` |
| RevenueCat | `Tula/Plans/PurchasesService.swift` |
| Store of record for views | `Tula/Plans/EntitlementsStore.swift` |
| Launch orchestration, Apple sign-in, promo codes | `Tula/Plans/AppServices.swift` |
| Trial start, ending reminder and sheet | `Tula/Plans/TrialManager.swift` |
| Export ZIP, account deletion | `Tula/Plans/AccountDataService.swift` |
| Screens | `PaywallView`, `PlanSettingsView`, `AISettingsView`, `UseYourOwnKeyView`, `AccountSettingsView`, `PlanSheets`, `RedeemCodeSheet`, `PlanComponents` |
