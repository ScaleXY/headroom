import HeadroomKit
import HeadroomSync
import HeadroomWidgetUI
import SwiftUI

/// The canonical privacy promise (the README's wording).
enum PrivacyPromise {
    static let headline = "Nothing leaves your Apple Account, even when you sync."
    static let body = "Headroom on your Mac sends its readings, history, token counts, account emails and how its agent runs are going through your own private iCloud to devices signed in to the same Apple Account, end-to-end encrypted. There's no Headroom server and no sign-up, so we never see any of it. Prompts, project names, file paths and sign-in details never leave your Mac, and run and task names only when you include them in Headroom's settings on the Mac."
}

struct MobileSettingsView: View {
    var model: MobileModel
    // Kept as stored: a value this version doesn't know leaves its picker unset, and reads as the first style.
    @AppStorage(RunStyleKeys.list) private var listStyle = RunsListStyle.ledger.rawValue
    @AppStorage(RunStyleKeys.page) private var pageStyle = RunPageStyle.briefing.rawValue

    var body: some View {
        @Bindable var prefs = model.prefs
        Form {
            Section("Appearance") {
                Picker("Appearance", selection: $prefs.appearance) { ForEach(MobileAppearance.allCases, id: \.self) { Text($0.title).tag($0) } }
                    .pickerStyle(.segmented)
            }
            section("Notifications", "These are scheduled on this device from the reset times your Mac reported, so they arrive on time even while your Mac sleeps.") {
                toggle("When a 5-hour session is back", .sessionBack)
                toggle("Before the week renews unused", .weekRenews)
            }
            section("Agent runs", "These arrive when your Mac syncs, usually within a minute or two. Each run alerts once per question and once when it stops or ends. While you're using the Mac, a question waits two minutes here, so you only hear about it once.") {
                toggle("When a run needs your input", .runNeedsInput)
                toggle("When a run stops with work left", .runStopped)
                toggle("When a run finishes", .runFinished)
            }
            section("Runs layout", "\((RunsListStyle(rawValue: listStyle) ?? .ledger).words.detail) \((RunPageStyle(rawValue: pageStyle) ?? .briefing).detail) Lanes needs the Mac to share task names; a finished run always reads as a briefing.") {
                Picker("List", selection: $listStyle) { ForEach(RunsListStyle.allCases, id: \.self) { Text($0.words.title).tag($0.rawValue) } }
                Picker("Run page", selection: $pageStyle) { ForEach(RunPageStyle.allCases, id: \.self) { Text($0.title).tag($0.rawValue) } }
            }
            if model.setTracking != nil {
                section("Live Activity", "Shows the 5-hour session on the Lock Screen and in the Dynamic Island when you open Headroom during one. Countdowns stay exact; the rest updates as your Mac syncs. A live agent run gets its own, started when you open Headroom and ended when the run finishes or its Mac goes quiet.") {
                    toggle("Track sessions automatically", .trackSessions)
                    toggle("Show live agent runs", .trackRuns)
                }
            }
            if !model.reader.accounts.isEmpty {
                Section("Accounts") {
                    ForEach(model.reader.accounts) { a in
                        Toggle(isOn: prefs.hides(a.id, inverted: true)) {
                            Column {
                                Text(a.label)
                                Text(a.provider.displayName + (a.isActive ? "" : " · not signed in on any Mac")).set(.caption, .secondary)
                            }
                        }
                    }
                }
            }
            Section("Data") {
                Toggle("Show sample data", isOn: Binding(get: { model.reader.isDemo }, set: { on in Task { await model.setDemo(on) } }))
                    .disabled(model.iCloud == .unsupported)
                LabeledContent("iCloud", value: iCloudText)
                #if os(iOS)
                if UIApplication.shared.backgroundRefreshStatus != .available {
                    Text("Background App Refresh is off for Headroom, so widgets, Live Activities and run alerts only catch up when you open it.")
                        .set(.footnote, .secondary)
                    if let url = URL(string: UIApplication.openSettingsURLString) { Link("Open Settings", destination: url) }
                }
                #endif
            }
            Section("Privacy") {
                Column(6) {
                    Text(PrivacyPromise.headline).font(.subheadline.semibold)
                    Text(PrivacyPromise.body).set(.footnote, .secondary)
                }
                .padding(.vertical, 4)
            }
            Section {
                LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev")
                Link("Headroom for Mac", destination: URL(string: "https://github.com/ScaleXY/headroom")!)
            } footer: {
                Text("Claude is a trademark of Anthropic. OpenAI and Codex are trademarks of OpenAI. Headroom is an independent project and isn't affiliated with either.")
            }
        }
        .navigationTitle("Settings")
    }

    private func section(_ title: String, _ note: String, @ViewBuilder _ rows: () -> some View) -> some View {
        Section(content: rows) { Text(title) } footer: { Text(note) }
    }

    private func toggle(_ title: String, _ s: PhoneSwitch) -> some View {
        Toggle(title, isOn: Binding(get: { model.prefs[s] }, set: { model.prefs[s] = $0 }))
    }

    private var iCloudText: String {
        switch model.iCloud {
        case .checking: "Checking…"
        case .available: model.reader.isDemo ? "Signed in (showing samples)" : "Signed in"
        case .noAccount: "Not signed in"
        case .restricted: "Restricted"
        case .paused: "Not ready"
        case .unsupported: "Not in this build"
        case .unknown: "Unavailable"
        }
    }
}
