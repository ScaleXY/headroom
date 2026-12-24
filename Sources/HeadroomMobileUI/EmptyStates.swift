import HeadroomKit
import HeadroomWidgetUI
import SwiftUI

/// Why there's nothing to show yet, in the order to fix it.
enum EmptyState {
    case loading
    case noICloud
    case iCloudPaused
    /// The synced data on this device couldn't be read.
    case unreadable
    case waitingForMac
    case noAccounts

    @MainActor static func current(_ model: MobileModel) -> EmptyState? {
        let r = model.reader
        if r.isDemo { return r.accounts.isEmpty ? .loading : nil }
        if !r.loaded { return .loading }
        if model.iCloud == .noAccount || model.iCloud == .restricted { return .noICloud }
        // What's already here stays good while iCloud is away for a moment.
        if r.accounts.isEmpty, model.iCloud == .paused { return .iCloudPaused }
        if r.accounts.isEmpty, r.lastError != nil { return .unreadable }
        if !r.hasMac { return r.awaitingImport ? .loading : .waitingForMac }
        return r.accounts.isEmpty ? .noAccounts : nil
    }
}

@MainActor
extension Palette {
    /// The state in words, with what to do about it.
    func nothingYet(_ state: EmptyState, _ model: MobileModel) -> some View {
        VStack(spacing: 18) {
            HeadroomMark(64).padding(.top, 24)
            switch state {
            case .loading:
                ProgressView()
                Text("Reading from iCloud…").set(.subheadline, muted)
            case .noICloud:
                title("Sign in to iCloud")
                detail("Use the same Apple Account as the Mac running Headroom. Your readings travel through your own private iCloud, and nowhere else.")
                #if os(iOS)
                Button("Open Settings") {
                    if let url = URL(string: "App-prefs:") { UIApplication.shared.open(url) }
                }
                .buttonStyle(.borderedProminent)
                #endif
                explore(model)
            case .iCloudPaused:
                title("iCloud isn't ready")
                detail("You're signed in, but iCloud can't be reached with your Apple Account right now. If this stays, look for a message at the top of Settings.")
            case .unreadable:
                title("Couldn't read your synced data")
                detail("Headroom tries again every minute. If this stays, restart this device.")
            case .waitingForMac:
                title("Waiting for your Mac")
                Column(12) {
                    step(1, "Install Headroom on your Mac", "It reads your Claude, Codex and Gemini limits and sits in the menu bar.")
                    step(2, "Turn on sync", "It's in Headroom's Settings on the Mac, under iPhone & Watch.")
                    step(3, "Keep this open", "Your readings appear here within a minute or two.")
                }
                .padding(16)
                .plate(18, cardSolid)
                Text(PrivacyPromise.headline).set(.footnote.semibold, muted).multilineTextAlignment(.center)
                explore(model)
            case .noAccounts:
                title("No accounts yet")
                detail("Your Mac is syncing, but hasn't read Claude, Codex or Gemini yet. Check that one is signed in on that Mac.")
            }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: 480)
        .frame(maxWidth: .infinity)
    }

    private func title(_ text: String) -> some View { Text(text).set(.title2.semibold, ink) }
    private func detail(_ text: String) -> some View { Text(text).set(.subheadline, muted).multilineTextAlignment(.center) }

    private func explore(_ model: MobileModel) -> some View {
        Button("Explore with Sample Data") { Task { await model.setDemo(true) } }.buttonStyle(.bordered)
    }

    private func step(_ n: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)").set(.headline.digits, .white).square(28).background(Circle().fill(azure))
            Column(2) {
                Text(title).set(.subheadline.semibold, ink)
                Text(detail).set(.footnote, muted)
            }
        }
    }
}
