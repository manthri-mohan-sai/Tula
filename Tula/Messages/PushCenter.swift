//
//  PushCenter.swift
//  Tula
//
//  Firebase Cloud Messaging: this phone's token, its topics, and telling the server
//  which account it belongs to. Every failure is silent and tried again at the next
//  launch, so the app is the same before push is set up, in the simulator and offline.
//
//  Firebase fetches the token by itself (its auto-init stays on): every install gets
//  service messages, so there's no choice to wait for, and it asks only once iOS has
//  given an APNs token. It never shows a permission prompt.
//

import Foundation
import OSLog
import UIKit
#if canImport(FirebaseMessaging)
import FirebaseMessaging
#endif

@MainActor
final class PushCenter: NSObject {
    static let shared = PushCenter()

    /// "News and Offers", for this phone only. Off until it's turned on.
    nonisolated static let newsKey = "push.news"
    static var wantsNews: Bool { UserDefaults.standard.bool(forKey: newsKey) }

    private static let recordKey = "push.registration"
    private static let topicsKey = "push.topics"
    private static let log = Logger(subsystem: "com.app.Tula", category: "Push")

    private var token: String?
    /// The server answered at least once, so the account is settled and it can be reached.
    private var hasAccount = false
    /// Tried this launch: the same values are never sent twice.
    private var attempted: PushRegistration?
    private var isSyncingTopics = false

    private override init() {}

    /// Before Firebase is set up this does nothing.
    func start() {
        #if canImport(FirebaseMessaging)
        guard FirebaseBootstrap.isConfigured else { return }
        Messaging.messaging().delegate = self
        // Turned off by `forget`, and Firebase remembers that.
        if !Messaging.messaging().isAutoInitEnabled { Messaging.messaging().isAutoInitEnabled = true }
        // Needs no permission and asks for none.
        UIApplication.shared.registerForRemoteNotifications()
        #endif
    }

    /// Swizzling is off (Info.plist), so Firebase has to be given the APNs token.
    func received(apnsToken: Data) {
        #if canImport(FirebaseMessaging)
        guard FirebaseBootstrap.isConfigured else { return }
        Messaging.messaging().apnsToken = apnsToken
        #endif
    }

    func failedToRegister(_ error: Error) {
        Self.log.info("No push on this phone: \(error.localizedDescription, privacy: .public)")
    }

    /// After every `getEntitlements`.
    func accountLoaded() {
        hasAccount = true
        sync()
    }

    func newsChanged() {
        sync()
        AppMessageCenter.shared.settle()
    }

    private func sync() {
        guard let token else { return }
        Task { await syncTopics(token) }
        Task { await register(token) }
    }

    // MARK: Server

    private func register(_ token: String) async {
        let backend = AppServices.shared.backend
        guard hasAccount, let uid = backend.accountSummary.uid else { return }
        let registration = PushRegistration(token: token, uid: uid, news: Self.wantsNews, appVersion: TulaVersion.current)
        guard registration != attempted, registration.isDue(after: record, now: .now) else { return }
        attempted = registration
        do {
            try await backend.registerPushDevice(token: token, news: registration.news, appVersion: registration.appVersion)
            // Signed out or switched meanwhile: not true any more.
            guard attempted == registration else { return }
            record = .init(registration: registration, date: .now)
        } catch {
            Self.log.info("Not registered: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Before sign-out, while the account can still say so.
    func unregister() async {
        attempted = nil
        guard let token, record != nil else { return }
        record = nil
        try? await AppServices.shared.backend.unregisterPushDevice(token: token)
    }

    /// Account deletion: Firebase forgets this phone too, and its topics with it. `start` gets a new token, once
    /// the keychain is wiped: one fetched now would be lost with it and keep getting messages twice.
    func forget() async {
        attempted = nil
        hasAccount = false
        record = nil
        #if canImport(FirebaseMessaging)
        guard FirebaseBootstrap.isConfigured, token != nil else { return }
        token = nil
        Messaging.messaging().isAutoInitEnabled = false
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            Messaging.messaging().deleteData { @Sendable _ in done.resume() }
        }
        #endif
    }

    private var record: PushRegistration.Record? {
        get { Self.load(Self.recordKey) }
        set { Self.save(newValue, Self.recordKey) }
    }

    // MARK: Topics

    /// One change at a time; a toggle flipped meanwhile is picked up before it ends.
    private func syncTopics(_ token: String) async {
        #if canImport(FirebaseMessaging)
        guard !isSyncingTopics else { return }
        isSyncingTopics = true
        defer { isSyncingTopics = false }
        var topics: PushTopics = Self.load(Self.topicsKey) ?? PushTopics(token: token)
        if topics.token != token { topics = PushTopics(token: token) }
        while let change = topics.nextChange(news: Self.wantsNews) {
            guard await Self.apply(change), self.token == token else { return }
            topics.subscribed[change.topic] = change.subscribes
            Self.save(topics, Self.topicsKey)
        }
        #endif
    }

    #if canImport(FirebaseMessaging)
    private static func apply(_ change: PushTopics.Change) async -> Bool {
        await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            let finish: @Sendable (Error?) -> Void = { done.resume(returning: $0 == nil) }
            if change.subscribes {
                Messaging.messaging().subscribe(toTopic: change.topic, completion: finish)
            } else {
                Messaging.messaging().unsubscribe(fromTopic: change.topic, completion: finish)
            }
        }
    }
    #endif

    // MARK: Storage

    private static func load<Value: Decodable>(_ key: String) -> Value? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }

    private static func save<Value: Encodable>(_ value: Value?, _ key: String) {
        UserDefaults.standard.set(value.flatMap { try? JSONEncoder().encode($0) }, forKey: key)
    }
}

#if canImport(FirebaseMessaging)
extension PushCenter: MessagingDelegate {
    /// Once per launch, and whenever Firebase replaces the token.
    nonisolated func messaging(_ messaging: Messaging, didReceiveRegistrationToken fcmToken: String?) {
        Task { @MainActor in
            guard let fcmToken else { return }
            token = fcmToken
            sync()
        }
    }
}
#endif

enum TulaVersion {
    static var current: String? { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String }
}
