import HeadroomKit
import HeadroomWidgetUI
import SwiftUI

/// Why there's nothing to show yet, in the order to fix it.
enum EmptyState {
    case loading
    case noICloud
    case waitingForMac
    case noAccounts

    @MainActor static func current(_ model: MobileModel) -> EmptyState? {
        let r = model.reader
        if r.isDemo { return r.accounts.isEmpty ? .loading : nil }
        if !r.loaded { return .loading }
        if model.iCloud == .noAccount || model.iCloud == .restricted { return .noICloud }
        if !r.hasMac { return .waitingForMac }
        return r.accounts.isEmpty ? .noAccounts : nil
    }
}

struct EmptyStateView: View {
    var model: MobileModel
    var state: EmptyState
    @Environment(\.palette) private var p

    var body: some View {
        VStack(spacing: 18) {
            HeadroomMarkView(64).padding(.top, 24)
            switch state {
            case .loading:
                ProgressView()
                Text("Reading from iCloud…").set(.subheadline, p.muted)
            case .noICloud:
                title("Sign in to iCloud")
                detail("Use the same Apple Account as the Mac running Headroom. Your readings travel through your own private iCloud, and nowhere else.")
                #if os(iOS)
                Button("Open Settings") {
                    if let url = URL(string: "App-prefs:") { UIApplication.shared.open(url) }
                }
                .buttonStyle(.borderedProminent)
                #endif
                explore
            case .waitingForMac:
                title("Waiting for your Mac")
                VStack(alignment: .leading, spacing: 12) {
                    step(1, "Install Headroom on your Mac", "It reads your Claude, Codex and Gemini limits and sits in the menu bar.")
                    step(2, "Turn on sync", "In Headroom's Settings → iPhone & Watch, choose Turn On.")
                    step(3, "Keep this open", "Your readings appear here within a minute or two.")
                }
                .padding(16)
                .plate(18, p.cardSolid)
                Text(PrivacyPromise.headline).set(.footnote.semibold, p.muted).multilineTextAlignment(.center)
                explore
            case .noAccounts:
                title("No accounts yet")
                detail("Your Mac is syncing, but hasn't read Claude, Codex or Gemini yet. Check that one is signed in on that Mac.")
            }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: 480)
        .frame(maxWidth: .infinity)
    }

    private func title(_ text: String) -> some View { Text(text).set(.title2.semibold, p.ink) }
    private func detail(_ text: String) -> some View { Text(text).set(.subheadline, p.muted).multilineTextAlignment(.center) }

    private var explore: some View {
        Button("Explore with Sample Data") { Task { await model.setDemo(true) } }.buttonStyle(.bordered)
    }

    private func step(_ n: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)").set(.headline.digits, .white).square(28).background(Circle().fill(p.azure))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).set(.subheadline.semibold, p.ink)
                Text(detail).set(.footnote, p.muted)
            }
        }
    }
}
