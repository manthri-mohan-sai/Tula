//
//  ReceiptZipJob.swift
//  Tula
//
//  Saving receipts as a ZIP, kept going when the user leaves Tula.
//  iOS 26+: a continued-processing background task, with the system's own
//  progress on the Lock Screen and in the Dynamic Island. iOS 18–25: the
//  usual extra background time; if that runs out the job stops, a
//  notification says so, and photos already downloaded stay on the iPhone
//  so the next try only fetches the rest.
//

import BackgroundTasks
import SwiftData
import UIKit
import UserNotifications

@MainActor
@Observable
final class ReceiptZipJob {
    static let shared = ReceiptZipJob()
    static let taskIdentifier = "com.app.tula-native.receiptZip"

    private(set) var isRunning = false
    private(set) var done = 0
    private(set) var total = 0
    /// The finished ZIP, until its delete question was shown.
    private(set) var result: ReceiptZipResult?
    /// Stopped by the system before finishing; the year to try again.
    private(set) var pausedYear: Int??
    private(set) var lastError: String?

    private var work: Task<Void, Never>?
    private var backgroundID: UIBackgroundTaskIdentifier = .invalid
    private var continued: AnyObject?   // BGContinuedProcessingTask on iOS 26+
    private var currentYear: Int?
    private var handlerRegistered = false

    func start(year: Int?, container: ModelContainer) {
        guard !isRunning else { return }
        isRunning = true
        done = 0
        total = 0
        lastError = nil
        pausedYear = nil
        result = nil
        currentYear = year
        if !requestContinuedProcessing() {
            backgroundID = UIApplication.shared.beginBackgroundTask(withName: "Save receipts") { [weak self] in
                self?.stop(pausedYear: year)
            }
        }
        work = Task { [weak self] in
            guard let self else { return }
            do {
                let context = ModelContext(container)
                let saved = try await ReceiptSyncCenter.shared.saveZip(year: year, context: context) { [weak self] done, total in
                    self?.report(done: done, total: total)
                }
                self.result = saved
                self.notifyIfBackground(title: "Saved \(saved.saved) receipts",
                                        body: "In Files › On My iPhone › Tula › Receipts.")
                self.finish(success: true)
            } catch is CancellationError {
                self.finish(success: false)
            } catch {
                self.lastError = error.localizedDescription
                self.finish(success: false)
            }
        }
    }

    func cancel() {
        work?.cancel()
    }

    func consumeResult() { result = nil }

    // MARK: Progress

    private func report(done: Int, total: Int) {
        self.done = done
        self.total = total
        if #available(iOS 26.0, *), let task = continued as? BGContinuedProcessingTask {
            task.progress.totalUnitCount = Int64(max(total, 1))
            task.progress.completedUnitCount = Int64(done)
            task.updateTitle("Saving receipts", subtitle: "\(done) of \(total)")
        }
    }

    private func stop(pausedYear year: Int?) {
        guard isRunning else { return }
        work?.cancel()
        pausedYear = .some(year)
        notifyIfBackground(title: "Saving receipts paused", body: "Open Tula to continue. Receipts already downloaded are kept.")
    }

    private func finish(success: Bool) {
        isRunning = false
        work = nil
        if #available(iOS 26.0, *), let task = continued as? BGContinuedProcessingTask {
            task.setTaskCompleted(success: success)
        }
        continued = nil
        if backgroundID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundID)
            backgroundID = .invalid
        }
    }

    // MARK: iOS 26 continued processing

    /// True when the system accepted the request to run on with its own progress UI.
    private func requestContinuedProcessing() -> Bool {
        guard #available(iOS 26.0, *) else { return false }
        // Continued tasks may register their handler when the work starts; once per launch.
        if !handlerRegistered {
            handlerRegistered = BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.taskIdentifier, using: .main) { task in
                MainActor.assumeIsolated {
                    guard let task = task as? BGContinuedProcessingTask else { task.setTaskCompleted(success: false); return }
                    let job = ReceiptZipJob.shared
                    guard job.isRunning else { task.setTaskCompleted(success: true); return }
                    job.continued = task
                    task.expirationHandler = {
                        Task { @MainActor in ReceiptZipJob.shared.stop(pausedYear: ReceiptZipJob.shared.currentYear) }
                    }
                    job.report(done: job.done, total: job.total)
                }
            }
        }
        guard handlerRegistered else { return false }
        let request = BGContinuedProcessingTaskRequest(identifier: Self.taskIdentifier,
                                                       title: "Saving receipts", subtitle: "Preparing…")
        request.strategy = .fail   // start now or fall back to ordinary background time
        do {
            try BGTaskScheduler.shared.submit(request)
            return true
        } catch {
            return false
        }
    }

    // MARK: Notifications

    private func notifyIfBackground(title: String, body: String) {
        guard UIApplication.shared.applicationState != .active else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "receiptZip", content: content, trigger: nil))
    }
}
