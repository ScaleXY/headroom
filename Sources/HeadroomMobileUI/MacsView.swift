import HeadroomKit
import HeadroomSync
import HeadroomWidgetUI
import SwiftUI

/// The Macs that sync: when each was last heard from, its Headroom version, and the accounts it reports.
struct MacsView: View {
    var model: MobileModel
    @Environment(\.palette) private var p

    var body: some View {
        let snapshot = model.reader.snapshot, now = model.reader.now
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if snapshot.devices.isEmpty, let state = EmptyState.current(model) { EmptyStateView(model: model, state: state) }
                ForEach(snapshot.devices) { d in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            Image(systemName: d.symbol).font(.title2).foregroundStyle(d.isQuiet(now: now) ? p.muted : p.ink).frame(width: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(d.name).set(.headline, p.ink)
                                Text(d.status(now: now)).set(.caption, p.muted)
                            }
                            Spacer()
                            Text("Headroom \(d.appVersion)").set(.caption2.medium, p.muted2)
                        }
                        ForEach(d.accounts, id: \.self) { id in
                            if let a = snapshot.account(id) {
                                HStack(spacing: 8) {
                                    BrandTile(a.provider, 16)
                                    Text(a.label).line(.footnote.medium, p.ink)
                                    Spacer()
                                    if let fault = d.faults[id] {
                                        Text(fault.code.replacingOccurrences(of: "_", with: " ")).set(.caption2.semibold, p.rose)
                                    }
                                }
                                .padding(.leading, 48)
                            }
                        }
                    }
                    .panel(p)
                }
                if !snapshot.devices.isEmpty {
                    Text("A Mac that stops syncing stays listed with its last readings. Remove it from iCloud in Headroom on that Mac, under Settings → iPhone & Watch.")
                        .set(.caption, p.muted).padding(.horizontal, 4)
                }
            }
            .readableColumn()
        }
        .background(p.pageBackground)
        .navigationTitle("Macs")
    }
}

/// The Macs that report this account, and what each one last said.
struct MacsPanel: View {
    var model: MobileModel
    var account: MergedAccount
    @Environment(\.palette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(account.deviceIDs.count == 1 ? "From your Mac" : "From \(account.deviceIDs.count) Macs").set(.headline, p.ink)
            ForEach(account.deviceIDs, id: \.self) { id in
                if let d = model.reader.snapshot.device(id) {
                    let fault = account.deviceFaults[id]?.message(for: account.provider, lastGood: nil)
                    HStack(spacing: 10) {
                        Image(systemName: d.symbol).frame(width: 24).foregroundStyle(p.muted)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(d.name).set(.subheadline.medium, p.ink)
                            Text(fault ?? d.status(now: model.reader.now)).set(.caption, fault == nil ? p.muted : p.rose)
                        }
                    }
                }
            }
        }
        .fullWidth()
        .panel(p)
    }
}

extension DeviceInfo {
    fileprivate var symbol: String { isLaptop ? "laptopcomputer" : "desktopcomputer" }

    /// "Awake · synced 2m ago", "Asleep since 11:02 PM".
    fileprivate func status(now: Date) -> String {
        let copy = Copy(now: now)
        switch state {
        case .sleeping: return "Asleep since \(copy.when(lastSeenAt))"
        case .quitting: return "Headroom quit at \(copy.when(lastSeenAt))"
        case .awake: return isQuiet(now: now) ? "Last heard from \(copy.when(lastSeenAt))" : "Awake · synced \(copy.ago(lastSeenAt))"
        }
    }
}
