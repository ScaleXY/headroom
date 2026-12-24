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
        Screen(title: "Macs", model: model, empty: snapshot.devices.isEmpty ? .current(model) : nil) {
            Column(12) {
                ForEach(snapshot.devices) { d in
                    Column(10) {
                        HStack(spacing: 12) {
                            Icon(d.symbol, .title2, d.isQuiet(now: now) ? p.muted : p.ink).frame(width: 36)
                            p.titled(d.name, .headline, d.status(now: now))
                            Spacer()
                            Text("Headroom \(d.appVersion)").set(.caption2.medium, p.muted2)
                        }
                        ForEach(d.accounts, id: \.self) { id in
                            if let a = snapshot.account(id) {
                                HStack(spacing: 8) {
                                    p.tile(a.provider, 16)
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
        }
    }
}

extension DeviceInfo {
    var symbol: String { isLaptop ? "laptopcomputer" : "desktopcomputer" }

    /// "Awake · synced 2m ago", "Asleep since 11:02 PM".
    func status(now: Date) -> String {
        let copy = Copy(now: now)
        switch state {
        case .sleeping: return "Asleep since \(copy.when(lastSeenAt))"
        case .quitting: return "Headroom quit at \(copy.when(lastSeenAt))"
        case .awake: return isQuiet(now: now) ? "Last heard from \(copy.when(lastSeenAt))" : "Awake · synced \(copy.ago(lastSeenAt))"
        }
    }
}
