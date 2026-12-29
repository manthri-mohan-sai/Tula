import SwiftUI
import SwiftData
import UniformTypeIdentifiers

/// First-run restore ("I already use Tula"), as designed on the "Tula welcome
/// back" canvas. Sign in, enter the backup passphrase once, and the newest
/// backup is restored; Home opens and `RestoreCatchUp` syncs the rest. Older
/// backups are offered only when the passphrase doesn't open the newest.
struct WelcomeBackView: View {
    /// Leaves for the setup steps: nothing to restore, or not wanted.
    let onStartFresh: () -> Void

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("onboardingComplete") private var onboardingComplete = false

    /// Everything the signed-in account can bring back.
    private struct Found: Equatable {
        var backups: [CloudBackupFile]
        var canSync: Bool
    }

    /// What the passphrase opens.
    private enum Source: Equatable {
        case backup(CloudBackupFile)
        /// Sync has the data and there's no backup.
        case sync
        case file(data: Data, name: String)
    }

    private enum Step: Equatable {
        case signIn, passphrase(Source), restoring(Source), nothing
    }

    @State private var step: Step = .signIn
    @State private var found: Found?
    /// Signed in, but the account couldn't be checked.
    @State private var lookupFailed = false
    @State private var busy: String?
    @State private var message: String?
    @State private var passphrase = ""
    @State private var showsPassphrase = false
    @State private var wrongPassphrase = false
    @State private var needsHelp = false
    @State private var choosingOlder = false
    @State private var choosingFile = false
    @State private var tilt: Double = -12
    @State private var coins = 0
    @FocusState private var passphraseFocused: Bool

    private var services: AppServices { AppServices.shared }

    var body: some View {
        ZStack {
            switch step {
            case .signIn: signIn
            case .passphrase(let source): enterPassphrase(source)
            case .restoring(let source): restoring(source)
            case .nothing: nothingFound
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(OB.ground.ignoresSafeArea())
        .animation(reduceMotion ? nil : OBMotion.spring, value: step)
        .task {
            // Already signed in, as after leaving this screen and coming back: go straight to the account's data.
            if services.account.isSignedIn, found == nil { await checkAccount() }
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.data], onCompletion: pickedFile)
        .confirmationDialog("Older backups", isPresented: $choosingOlder, titleVisibility: .visible) {
            ForEach(olderBackups) { file in
                Button(Self.when(file.createdAt)) { choose(.backup(file)) }
            }
        }
    }

    /// "today, 9:12 am", "yesterday, 6:40 pm" or "12 Dec, 9:12 am".
    static func when(_ date: Date, calendar: Calendar = .current) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(date) { return "today, \(time)" }
        if calendar.isDateInYesterday(date) { return "yesterday, \(time)" }
        return "\(date.formatted(.dateTime.day().month(.abbreviated))), \(time)"
    }

    // MARK: Sign in

    private var signIn: some View {
        page(onBack: { dismiss() }) {
            ZStack {
                Circle().fill(OB.soft).frame(width: 240, height: 240)
                BalanceScale(tilt: -12, leftPhone: true, rightCoins: 0, showsMissingCoins: true)
                    .frame(width: 270, height: 219)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 250)
            AccentHeadline(text: "Welcome *back.*", size: 54).padding(.top, 8)
            lead("Sign in with the account you used before. Your plan and your spending come back with it.")
        } actions: {
            if let message { errorLine(message) }
            if let busy {
                HStack(spacing: 12) {
                    ProgressView()
                    Text(busy).font(OB.sans(16, .medium)).foregroundStyle(OB.muted)
                }
                .frame(maxWidth: .infinity, minHeight: 122)
                .accessibilityElement(children: .combine)
            } else if lookupFailed {
                OnboardingPrimaryButton(title: "Try again") { Task { await checkAccount() } }
            } else {
                pill("Continue with Apple", filled: true, action: signInWithApple) { Image(systemName: "apple.logo") }
                if GoogleSignInFlow.isAvailable {
                    pill("Continue with Google", filled: false, action: signInWithGoogle) {
                        Text("G").font(.tulaSystem(size: 19, weight: .bold, design: .rounded))
                            .foregroundStyle(Color(red: 0.26, green: 0.52, blue: 0.96))
                    }
                }
            }
            link("I have a backup file instead") { choosingFile = true }.disabled(busy != nil)
        }
    }

    private func signInWithApple() {
        Task {
            do {
                guard let result = try await AppleSignInFlow().run() else { return }
                await afterSignIn(provider: "apple.com") {
                    _ = try await services.signInWithApple(idToken: result.idToken, rawNonce: result.rawNonce, fullName: result.fullName)
                }
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func signInWithGoogle() {
        Task {
            do {
                guard let tokens = try await GoogleSignInFlow.run() else { return }
                await afterSignIn(provider: "google.com") {
                    _ = try await services.signInWithGoogle(idToken: tokens.idToken, accessToken: tokens.accessToken)
                }
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func afterSignIn(provider: String, _ signIn: () async throws -> Void) async {
        busy = "Signing in…"
        message = nil
        do {
            try await signIn()
        } catch {
            // Linking a login the account already has fails; the person is signed in all the same.
            guard services.account.isSignedIn, services.account.providerIDs.contains(provider) else {
                busy = nil
                message = error.localizedDescription
                return
            }
        }
        await checkAccount()
    }

    /// Finds what the account can bring back. A failed check says so: reading
    /// it as "no backup" would send someone with data off to start over.
    private func checkAccount() async {
        busy = "Looking for your data…"
        message = nil
        lookupFailed = false
        defer { busy = nil }
        await services.refreshEntitlements(force: true)
        do {
            let backups = try await CloudBackupCenter.shared.list()
            var canSync = false
            if CloudSyncCenter.shared.canUse, let uid = services.account.uid {
                canSync = try await FirestoreSyncRemote.getKey(uid: uid) != nil
            }
            let found = Found(backups: backups, canSync: canSync)
            self.found = found
            if let newest = backups.first {
                await open(.backup(newest))
            } else if canSync {
                await open(.sync)
            } else {
                step = .nothing
            }
        } catch {
            lookupFailed = true
            message = "Couldn't look for your backups. \(error.localizedDescription)"
        }
    }

    /// Reinstalled on the same iPhone, the passphrase is still in its
    /// Keychain: use it, and ask only if it doesn't fit.
    private func open(_ source: Source) async {
        if let saved = CloudBackupCenter.shared.storedPassphrase {
            passphrase = saved
            await restore(source, isSavedPassphrase: true)
        } else {
            choose(source)
        }
    }

    private func choose(_ source: Source) {
        wrongPassphrase = false
        needsHelp = false
        message = nil
        passphrase = ""
        step = .passphrase(source)
    }

    /// Signs out so a different login can be used. This phone's data stays.
    private func useAnotherAccount() {
        message = nil
        Task {
            do {
                try await services.signOut()
                found = nil
                lookupFailed = false
                step = .signIn
            } catch {
                message = error.localizedDescription
            }
        }
    }

    // MARK: Passphrase

    private func enterPassphrase(_ source: Source) -> some View {
        page(onBack: { leavePassphrase(source) }) {
            AccentHeadline(text: wrongPassphrase ? "Not quite *that one.*" : "Found *it.*", size: 46).padding(.top, 28)
            lead(wrongPassphrase
                 ? "Check capitals and spaces. Your backup is safe, and you can try as often as you like."
                 : "Only your passphrase can open your backup. You'll enter it once on this phone.")
            if !wrongPassphrase { sourceCard(source).padding(.top, 24) }
            passphraseField.padding(.top, 24)
            if wrongPassphrase || needsHelp { help(source).padding(.top, 28) }
        } actions: {
            if let message { errorLine(message) }
            OnboardingPrimaryButton(title: wrongPassphrase ? "Try again" : "Bring it all back", enabled: !passphrase.isEmpty) {
                Task { await restore(source) }
            }
            if wrongPassphrase || needsHelp {
                link("Start fresh, keep my plan", action: startFresh)
            } else {
                link("I forgot my passphrase") { passphraseFocused = false; needsHelp = true }
            }
        }
        .onAppear { passphraseFocused = true }
    }

    private func leavePassphrase(_ source: Source) {
        guard case .file = source else { return dismiss() }
        leaveFile()
    }

    /// Back to what was on screen before a file was picked.
    private func leaveFile() {
        if let newest = found?.backups.first {
            choose(.backup(newest))
        } else if let found {
            if found.canSync { choose(.sync) } else { step = .nothing }
        } else {
            step = .signIn
        }
    }

    private func sourceCard(_ source: Source) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "lock")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(OB.onInk)
                    .frame(width: 44, height: 44)
                    .background(OB.ink, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(sourceTitle(source)).font(OB.sans(16, .bold)).foregroundStyle(OB.ink)
                    if let detail = sourceDetail(source) {
                        Text(detail).font(OB.sans(14, relativeTo: .footnote)).foregroundStyle(OB.muted)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(16)
            if services.account.isSignedIn, found != nil {
                Rectangle().fill(OB.hairline.opacity(0.6)).frame(height: 1).padding(.horizontal, 16)
                HStack {
                    Text(accountName).foregroundStyle(OB.muted).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 12)
                    Button("Not you?", action: useAnotherAccount).foregroundStyle(OB.accent).fontWeight(.semibold)
                        .frame(minHeight: 44)
                }
                .font(OB.sans(14, relativeTo: .footnote))
                .padding(.horizontal, 16)
            }
        }
        .modifier(PaperCard())
    }

    private var accountName: String {
        services.account.email ?? services.account.providerEmails.values.first ?? "Your account"
    }

    private func sourceTitle(_ source: Source) -> String {
        switch source {
        case .backup(let file): "Backed up \(Self.when(file.createdAt))"
        case .sync: "Synced with your other phone"
        case .file(_, let name): name
        }
    }

    private func sourceDetail(_ source: Source) -> String? {
        switch source {
        case .backup: found?.canSync == true ? "Newer changes will sync after" : nil
        case .sync: "It uses your backup passphrase"
        case .file: "Your backup file"
        }
    }

    private var passphraseField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Backup passphrase").font(OB.sans(14, .semibold, relativeTo: .footnote)).foregroundStyle(OB.ink)
                .accessibilityHidden(true)
            HStack(spacing: 0) {
                Group {
                    if showsPassphrase {
                        TextField("Backup passphrase", text: $passphrase, prompt: Text(""))
                    } else {
                        SecureField("Backup passphrase", text: $passphrase, prompt: Text(""))
                    }
                }
                .textContentType(.password)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($passphraseFocused)
                .submitLabel(.go)
                .onSubmit { if case .passphrase(let source) = step, !passphrase.isEmpty { Task { await restore(source) } } }
                .font(OB.sans(17, .semibold))
                .foregroundStyle(OB.ink)
                Button {
                    showsPassphrase.toggle()
                    passphraseFocused = true
                } label: {
                    Image(systemName: showsPassphrase ? "eye.slash" : "eye").foregroundStyle(OB.muted).frame(width: 44, height: 44)
                }
                .accessibilityLabel(showsPassphrase ? "Hide passphrase" : "Show passphrase")
            }
            .padding(.leading, 16)
            .padding(.trailing, 6)
            .frame(height: 56)
            .background(OB.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(wrongPassphrase ? Color.red : OB.ink, lineWidth: 2)
            }
            if wrongPassphrase {
                Text("This passphrase doesn't open your backup.")
                    .font(OB.sans(14, .semibold, relativeTo: .footnote)).foregroundStyle(.red)
            }
        }
    }

    private var olderBackups: [CloudBackupFile] {
        guard case .passphrase(.backup(let current)) = step else { return [] }
        return (found?.backups ?? []).filter { $0.id != current.id }
    }

    private func help(_ source: Source) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Can't remember it?").font(OB.sans(14, .semibold, relativeTo: .footnote)).foregroundStyle(OB.muted)
            VStack(spacing: 0) {
                row("Still have your old phone?", "Save a backup file there with a new passphrase, send it here, then open it.") {
                    choosingFile = true
                }
                if !olderBackups.isEmpty {
                    Rectangle().fill(OB.hairline.opacity(0.6)).frame(height: 1).padding(.horizontal, 16)
                    row("Use an older backup", "It may have an earlier passphrase") { choosingOlder = true }
                }
            }
            .modifier(PaperCard())
        }
    }

    // MARK: Restoring

    private func restoring(_ source: Source) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            ZStack {
                Circle().fill(OB.soft).frame(width: 268, height: 268)
                BalanceScale(tilt: tilt, leftPhone: true, rightCoins: coins, showsMissingCoins: true).frame(width: 290, height: 235)
            }
            AccentHeadline(text: "Coming back into *balance.*", size: 46, alignment: .center).padding(.top, 24)
            HStack(spacing: 12) {
                ProgressView().tint(OB.accent)
                Text(restoringLabel(source)).font(OB.sans(16, .semibold)).foregroundStyle(OB.ink)
            }
            .padding(.top, 28)
            .accessibilityElement(children: .combine)
            Spacer()
            Text("Home opens as soon as this is done.").font(OB.sans(14, relativeTo: .footnote)).foregroundStyle(OB.muted)
                .padding(.bottom, 24)
        }
        .padding(.horizontal, 28)
        .task {
            if reduceMotion { coins = 2; tilt = -4; return }
            coins = 0
            tilt = -12
            for landed in 1...2 {
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled else { return }
                coins = landed
                withAnimation(OBMotion.wobble) { tilt = landed == 1 ? -8 : -4 }
            }
        }
    }

    private func restoringLabel(_ source: Source) -> String {
        switch source {
        case .backup(let file): "Restoring your backup from \(Self.when(file.createdAt))"
        case .sync: "Getting everything from sync"
        case .file: "Restoring your backup file"
        }
    }

    private func restore(_ source: Source, isSavedPassphrase: Bool = false) async {
        let pass = passphrase
        passphraseFocused = false
        message = nil
        step = .restoring(source)
        do {
            switch source {
            case .backup(let file):
                let restored = try await CloudBackupCenter.shared.restore(file, passphrase: pass, into: context)
                CloudBackupCenter.shared.setPassphrase(pass)
                if found?.canSync == true, let uid = services.account.uid {
                    RestoreCatchUp.shared.begin(after: restored, uid: uid, container: context.container)
                }
            case .sync:
                // A new phone has nothing to merge: take the account's data as it is.
                switch await CloudSyncCenter.shared.enable(passphrase: pass, join: .replace, container: context.container) {
                case .enabled:
                    CloudBackupCenter.shared.setPassphrase(pass)
                case .failed(let reason) where reason == SyncKeyError.wrongPassphrase.errorDescription:
                    throw BackupError.wrongPassphrase
                case .failed(let reason):
                    throw CloudBackupError.failed(reason)
                case .needsJoinChoice:
                    throw CloudBackupError.failed("Couldn't start syncing. Try again.")
                }
            case .file(let data, _):
                let json = try await BackupManager.unlock(data, passphrase: pass)
                try BackupManager.importBackup(json, into: context, passphrase: pass)
            }
            await levelScale()
            Haptics.success()
            finish()
        } catch BackupError.wrongPassphrase {
            step = .passphrase(source)
            if isSavedPassphrase {
                passphrase = ""   // an older one this iPhone remembered; the person hasn't typed anything yet
            } else {
                wrongPassphrase = true
                Haptics.error()
            }
        } catch {
            // A file without a passphrase has no passphrase screen to go back to.
            if case .file(let data, _) = source, BackupManager.isPlainBackup(data) { leaveFile() } else { step = .passphrase(source) }
            message = error.localizedDescription
            Haptics.error()
        }
    }

    /// The last coin lands and the beam settles level before Home opens.
    private func levelScale() async {
        coins = 3
        withAnimation(reduceMotion ? nil : OBMotion.wobble) { tilt = 0 }
        try? await Task.sleep(for: .milliseconds(reduceMotion ? 200 : 700))
    }

    private func finish() {
        // Restoring counts as continuing past the first-run Terms line.
        TulaLegal.recordAcceptance()
        onboardingComplete = true
        dismiss()
    }

    private func startFresh() {
        dismiss()
        onStartFresh()
    }

    private func pickedFile(_ result: Result<URL, Error>) {
        guard case .success(let url) = result else { return }
        // Read now, while the picker's security-scoped access is live.
        let didStart = url.startAccessingSecurityScopedResource()
        defer { if didStart { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let source = Source.file(data: data, name: url.lastPathComponent)
            if BackupManager.isPlainBackup(data) {
                passphrase = ""
                Task { await restore(source) }
            } else {
                choose(source)
            }
        } catch {
            message = "Couldn't read the file: \(error.localizedDescription)"
        }
    }

    // MARK: Nothing found

    private var nothingFound: some View {
        page(onBack: { dismiss() }) {
            AccentHeadline(text: "No backup on this *account.*", size: 46).padding(.top, 28)
            lead("You're signed in as \(accountName), but nothing was backed up here. Did you use another login before?")
            VStack(spacing: 0) {
                row("Try another login", "Apple and Google can differ", icon: "person", action: useAnotherAccount)
                Rectangle().fill(OB.hairline.opacity(0.6)).frame(height: 1).padding(.horizontal, 16)
                row("Open a backup file", "From iPhone or Android", icon: "arrow.down.doc") { choosingFile = true }
            }
            .modifier(PaperCard())
            .padding(.top, 26)
        } actions: {
            if let message { errorLine(message) }
            OnboardingPrimaryButton(title: "Set up Tula fresh", action: startFresh)
            Text("Your plan stays with this account.").font(OB.sans(14, relativeTo: .footnote)).foregroundStyle(OB.muted)
                .frame(maxWidth: .infinity, minHeight: 36)
        }
    }

    // MARK: Pieces

    private func page(onBack: @escaping () -> Void, @ViewBuilder content: () -> some View,
                      @ViewBuilder actions: () -> some View) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Button { Haptics.tap(); onBack() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(OB.ink)
                        .frame(width: 44, height: 44)
                        .background(OB.surface, in: Circle())
                        .overlay(Circle().strokeBorder(OB.hairline))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back")
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) { actions() }
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .padding(.bottom, 8)
                .background(OB.ground)
        }
        .transition(.opacity)
    }

    private func lead(_ text: String) -> some View {
        Text(text).font(OB.sans(16)).foregroundStyle(OB.muted).lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 10)
    }

    private func errorLine(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(OB.sans(14, .medium, relativeTo: .footnote))
            .foregroundStyle(OB.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func pill(_ title: LocalizedStringKey, filled: Bool, action: @escaping () -> Void,
                      @ViewBuilder icon: () -> some View) -> some View {
        Button { Haptics.tap(); action() } label: {
            HStack(spacing: 10) {
                icon().accessibilityHidden(true)
                Text(title)
            }
            .font(OB.sans(17, .semibold))
            .foregroundStyle(filled ? OB.onInk : OB.ink)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(filled ? OB.ink : OB.surface, in: Capsule())
            .overlay { if !filled { Capsule().strokeBorder(OB.track) } }
        }
        .buttonStyle(PressableScaleStyle(scale: 0.98))
    }

    private func link(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(title) { Haptics.tap(); action() }
            .font(OB.sans(15, .semibold))
            .foregroundStyle(OB.ink)
            .frame(maxWidth: .infinity, minHeight: 44)
    }

    private func row(_ title: LocalizedStringKey, _ detail: LocalizedStringKey, icon: String? = nil,
                     action: @escaping () -> Void) -> some View {
        Button { Haptics.tap(); action() } label: {
            HStack(spacing: 14) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(OB.ink)
                        .frame(width: 44, height: 44)
                        .background(OB.ground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(OB.sans(16, .bold)).foregroundStyle(OB.ink)
                    Text(detail).font(OB.sans(14, relativeTo: .footnote)).foregroundStyle(OB.muted)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(OB.muted)
                    .accessibilityHidden(true)
            }
            .padding(16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// The white card with a hairline edge the onboarding screens use.
    private struct PaperCard: ViewModifier {
        func body(content: Content) -> some View {
            content
                .background(OB.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(OB.hairline) }
        }
    }
}
