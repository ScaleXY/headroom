import HeadroomKit
import HeadroomSync
import HeadroomWidgetUI
import SwiftUI

/// The app's sections: tabs on a phone (and the Duo's outer screen), a sidebar when there's room
/// (iPad, the Duo unfolded).
enum MobileSection: String, CaseIterable {
    case now, activity, macs, settings

    var label: (title: String, symbol: String) {
        switch self {
        case .now: ("Limits", "gauge.with.dots.needle.67percent")
        case .activity: ("Activity", "chart.bar.xaxis")
        case .macs: ("Macs", "laptopcomputer")
        case .settings: ("Settings", "gearshape")
        }
    }
}

/// The whole app. Layout follows the width it's given, never the device model, so folding and
/// unfolding a Duo (or resizing a Stage Manager window) keeps the place.
public struct HeadroomRootView: View {
    /// Where the sidebar points: a section, or one account.
    private enum SidebarItem: Hashable {
        case section(MobileSection)
        case account(String)
    }

    var model: MobileModel
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    @SceneStorage("section") private var section: MobileSection = .now
    @SceneStorage("sidebar.account") private var sidebarAccount: String?
    @State private var path: [String] = []
    /// A link to open at launch (UI tests and screenshots pass `-HeadroomOpen <url>`).
    var launchURL: URL?

    public init(model: MobileModel, launchURL: URL? = nil) { self.model = model; self.launchURL = launchURL }

    private var compact: Bool {
        #if os(iOS)
        sizeClass == .compact
        #else
        false
        #endif
    }

    public var body: some View {
        Group {
            if compact { tabs } else { split }
        }
        .preferredColorScheme(model.prefs.appearance.scheme)
        .tint(Color.accentColor)
        .onOpenURL(perform: open)
        .task { if let launchURL { open(launchURL) } }
    }

    @ViewBuilder
    private func screen(_ section: MobileSection, columns: Int = 1) -> some View {
        switch section {
        case .now: NowView(model: model, columns: columns)
        case .activity: ActivityView(model: model)
        case .macs: MacsView(model: model)
        case .settings: MobileSettingsView(model: model)
        }
    }

    // MARK: Phone

    private var tabs: some View {
        TabView(selection: $section) {
            ForEach(MobileSection.allCases, id: \.self) { s in
                Tab(s.label.title, systemImage: s.label.symbol, value: s) {
                    if s == .now {
                        NavigationStack(path: $path) {
                            screen(s).navigationDestination(for: String.self) { AccountDetailView(model: model, accountID: $0) }
                        }
                    } else {
                        NavigationStack { screen(s) }
                    }
                }
            }
        }
    }

    // MARK: iPad and the unfolded Duo

    private var selection: Binding<SidebarItem?> {
        Binding {
            sidebarAccount.map { .account($0) } ?? .section(section)
        } set: { item in
            switch item {
            case .section(let s): section = s; sidebarAccount = nil
            case .account(let id): sidebarAccount = id
            case nil: break
            }
        }
    }

    private var split: some View {
        NavigationSplitView {
            List(selection: selection) {
                Section {
                    ForEach(MobileSection.allCases, id: \.self) { Label($0.label.title, systemImage: $0.label.symbol).tag(SidebarItem.section($0)) }
                }
                if !model.orderedAccounts.isEmpty {
                    Section("Accounts") { ForEach(model.orderedAccounts) { row($0).tag(SidebarItem.account($0.id)) } }
                }
            }
            .navigationTitle("Headroom")
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
        } detail: {
            NavigationStack {
                if let id = sidebarAccount { AccountDetailView(model: model, accountID: id) } else { screen(section, columns: 2) }
            }
        }
    }

    private func row(_ account: MergedAccount) -> some View {
        HStack(spacing: 10) {
            BrandTile(account.provider, 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(account.label).font(.subheadline.semibold).lineLimit(1)
                if let w = model.reader.feed.account(account.id)?.week {
                    Text("\(w.left.percent) left · \(w.state.word)").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// `headroom://account/<id>` (widgets, the Live Activity) and `headroom://activity`.
    private func open(_ url: URL) {
        guard url.scheme == "headroom" else { return }
        switch url.host() {
        case "account":
            let id = url.pathComponents.dropFirst().joined(separator: "/")
            guard !id.isEmpty else { return }
            if compact { section = .now; path = [id] } else { sidebarAccount = id }
        case "activity":
            section = .activity; sidebarAccount = nil
        default:
            // `headroom://runs` (the run Live Activity): Now itself, not an account pushed on it earlier.
            section = .now; sidebarAccount = nil; path = []
        }
    }
}
