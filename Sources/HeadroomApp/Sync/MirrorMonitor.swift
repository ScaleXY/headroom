import CloudKit
import CoreData
import Foundation
import HeadroomSync
import os

/// Keeps `MirrorHealth` from what Core Data says of its exports and imports. It hears that on Core
/// Data's own threads, so it can be waited on while the main one is held (the Mac going to sleep).
final class MirrorMonitor: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: MirrorHealth())

    var health: MirrorHealth { state.withLock { $0 } }

    func update(_ change: @Sendable (inout MirrorHealth) -> Void) { state.withLock { change(&$0) } }

    /// Listens until the returned token is removed; `changed` runs on the main actor after each event.
    func observe(_ changed: @escaping @MainActor () -> Void) -> NSObjectProtocol {
        let name = NSPersistentCloudKitContainer.eventChangedNotification, key = NSPersistentCloudKitContainer.eventNotificationUserInfoKey
        return NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
            guard let self, let event = note.userInfo?[key] as? NSPersistentCloudKitContainer.Event, let end = event.endDate else { return }
            let start = event.startDate, type = event.type, problem = event.error.flatMap(Self.problem)
            if event.succeeded {
                update { if type == .export { $0.exportEnded(started: start, at: end) } else if type == .import { $0.importEnded(at: end) } }
            } else if type != .import, let problem {
                // Without its setup the mirror exports nothing either.
                update { $0.exportFailed(problem) }
            }
            Task { @MainActor in changed() }
        }
    }

    /// Waits until everything saved has reached iCloud. False when it hasn't by then.
    @discardableResult
    func waitUntilSent(within seconds: TimeInterval) async -> Bool { await wait(seconds) { $0.isSent } }

    /// Waits for an import that ended after `date`.
    func waitForImport(since date: Date, within seconds: TimeInterval) async { _ = await wait(seconds) { $0.lastImport.map { $0 >= date } ?? false } }

    private func wait(_ seconds: TimeInterval, _ done: (MirrorHealth) -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !done(health) {
            guard Date() < end, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    /// What an error means for the user; nil when it means nothing: a request the system put off, or one another took the place of.
    static func problem(_ error: any Error) -> MirrorHealth.Problem? {
        let e = error as NSError
        if e.domain == CKErrorDomain, let code = CKError.Code(rawValue: e.code) {
            switch code {
            case .quotaExceeded: return .storageFull
            case .notAuthenticated: return .signedOut
            case .networkUnavailable, .networkFailure, .serviceUnavailable, .requestRateLimited, .zoneBusy, .accountTemporarilyUnavailable: return .unreachable
            case .partialFailure:
                // Each record's own error; the ones that only fell with the batch say nothing.
                let errors = (e.userInfo[CKPartialErrorsByItemIDKey] as? [AnyHashable: any Error])?.values.map { $0 as NSError } ?? []
                let telling = errors.filter { $0.code != CKError.batchRequestFailed.rawValue }.compactMap(problem)
                return telling.contains(.storageFull) ? .storageFull : telling.first ?? .other
            default: return .other
            }
        }
        if e.domain == NSCocoaErrorDomain {
            // Core Data's mirroring errors, which it doesn't publish: 134400 is no account; from 134405 to 134419 requests
            // dropped because the account changed, the store closed, one was already waiting, or the system deferred it.
            if e.code == 134400 { return .signedOut }
            if (134405...134419).contains(e.code), e.userInfo[NSUnderlyingErrorKey] == nil { return nil }
        }
        return (e.userInfo[NSUnderlyingErrorKey] as? any Error).map { problem($0) } ?? .other
    }
}
