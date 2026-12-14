import HeadroomKit
import HeadroomSync
import HeadroomWidgetUI
import SwiftUI

/// One Pace card per account, the one that needs watching first at the top. Accounts no Mac is
/// signed in to (or hidden ones) wait at the bottom, collapsed. Agent runs, when a Mac syncs any,
/// come first: a run waiting on an answer is the most pressing thing there is.
struct NowView: View {
    var model: MobileModel
    var columns = 1
    @State private var showInactive = false
    @Environment(\.palette) private var p

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if let state = EmptyState.current(model) {
                    EmptyStateView(model: model, state: state)
                } else {
                    banners
                    RunsSection(model: model)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: columns), spacing: 14) {
                        ForEach(model.orderedAccounts) { account in
                            NavigationLink(value: account.id) { PaceCardView(model: model, account: account) }.buttonStyle(.plain)
                        }
                    }
                    let inactive = model.hiddenOrInactive
                    if !inactive.isEmpty {
                        DisclosureGroup(isExpanded: $showInactive) {
                            VStack(spacing: 10) {
                                ForEach(inactive) { a in NavigationLink(value: a.id) { row(a) }.buttonStyle(.plain) }
                            }
                            .padding(.top, 8)
                        } label: {
                            Text("Not signed in on any Mac, or hidden (\(inactive.count))").font(.footnote.semibold).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 4)
                    }
                }
            }
            .padding(16)
        }
        .background(p.pageBackground)
        .navigationTitle("Limits")
        .refreshable { await model.reader.reload() }
    }

    /// An account no Mac reports now: its last reading, rolled forward by the clock.
    private func row(_ account: MergedAccount) -> some View {
        let when = TimeFormat.freshness(since: account.updatedAt, now: model.reader.now)
        let seen = (when == "now" ? "Seen just now" : "Last seen \(when) ago") + (account.projected ? " · renewed since" : "")
        return HStack(spacing: 12) {
            BrandTile(account.provider, 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(account.label).line(.subheadline.semibold, p.ink)
                Text(seen).set(.caption, p.muted)
            }
            Spacer()
            if model.prefs.hiddenAccounts.contains(account.id) { Image(systemName: "eye.slash").foregroundStyle(p.muted) }
        }
        .padding(12)
        .plate(14, p.cardSolid)
    }

    /// Notes above the cards: sample data, Macs gone quiet, an app update needed.
    private var banners: some View {
        let r = model.reader
        return VStack(spacing: 8) {
            // App Store screenshots (`-HeadroomScreenshots YES`) leave out the sample-data note.
            if r.isDemo, !UserDefaults.standard.bool(forKey: "HeadroomScreenshots") {
                Note(symbol: "sparkles", color: p.azure, text: "Sample data. Turn on sync in Headroom on your Mac to see your own.", banner: true,
                     button: ("Use iCloud", { Task { await model.setDemo(false) } }))
            }
            if !r.isDemo, r.macsQuiet, let last = r.snapshot.lastHeard {
                Note(symbol: "moon.zzz", color: p.amber,
                     text: "Your Macs haven't synced since \(Copy(now: r.now).when(last)). Readings resume when one is awake.", banner: true)
            }
            if r.snapshot.tooNew > 0 {
                Note(symbol: "arrow.down.circle", color: p.amber, text: "A Mac sent data this version can't read. Update Headroom on this device.", banner: true)
            }
        }
    }
}
