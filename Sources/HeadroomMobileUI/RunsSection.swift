import HeadroomKit
import HeadroomSync
import HeadroomWidgetUI
import SwiftUI

/// The keys Settings and the runs list share; the Mac uses the same names for its own.
enum RunStyleKeys {
    static let list = "runsListStyle"
    static let page = "runPageStyle"
}

/// Agent runs from every Mac, at the top of Now: what needs you first, then the other live runs,
/// then the last day's finished ones, in the list style Settings picks. A line opens the run's own
/// page. It's there only while some Mac syncs a run.
struct RunsSection: View {
    var model: MobileModel
    @State private var showFinished = false
    @State private var openRun: String?
    @AppStorage(RunStyleKeys.list) private var style = RunsListStyle.ledger

    var body: some View {
        let page = RunsPresenter(now: model.reader.now, calendar: .current, locale: .current).page(model.reader.runs)
        Group {
            if !page.isEmpty {
                RunsSectionContent(page: page, style: style, showFinished: $showFinished, setStyle: { s in withAnimation(.snappy) { style = s } },
                                   open: { openRun = $0 })
            }
        }
        .navigationDestination(item: $openRun) { RunPageScreen(model: model, id: $0) }
    }
}

/// The section itself, from a page model, so the PNG renderer draws exactly what the app does.
public struct RunsSectionContent: View {
    var page: RunsPageModel
    var style: RunsListStyle
    @Binding var showFinished: Bool
    /// Picks the list style from the header's menu; no menu without it.
    var setStyle: ((RunsListStyle) -> Void)?
    var open: (String) -> Void
    @Environment(\.palette) private var p

    public init(page: RunsPageModel, style: RunsListStyle, showFinished: Binding<Bool>, setStyle: ((RunsListStyle) -> Void)? = nil,
                open: @escaping (String) -> Void = { _ in }) {
        self.page = page; self.style = style; self._showFinished = showFinished; self.setStyle = setStyle; self.open = open
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Agent runs").set(.headline, p.ink).accessibilityAddTraits(.isHeader)
                Spacer()
                if let setStyle {
                    Menu {
                        Picker("List style", selection: Binding(get: { style }, set: { setStyle($0) })) {
                            ForEach(RunsListStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                    } label: {
                        Image(systemName: "list.bullet.below.rectangle").font(.footnote.semibold).foregroundStyle(p.muted)
                            .frame(width: 32, height: 28).plate(8, p.chipFill)
                    }
                    .accessibilityLabel("List style, \(style.title)")
                }
            }
            .padding(.horizontal, 4)
            RunsListView(page: page, style: style, showFinished: $showFinished, open: open)
        }
    }
}

/// A run's own page, pushed from the list. It follows the synced run as it changes, and its menu
/// switches the page style for every run.
private struct RunPageScreen: View {
    var model: MobileModel
    var id: String
    @AppStorage(RunStyleKeys.page) private var style = RunPageStyle.briefing
    @Environment(\.palette) private var p

    var body: some View {
        let presenter = RunsPresenter(now: model.reader.now, calendar: .current, locale: .current), listed = presenter.page(model.reader.runs)
        let card = (listed.live + listed.recent).first { $0.id == id } ?? model.reader.runs.first { $0.id == id }.map { presenter.card($0) }
        ScrollView {
            if let card {
                RunPageView(card: card, style: style).padding(16).animation(.snappy, value: style)
            } else {
                ContentUnavailableView("This run isn't synced anymore", systemImage: "checklist",
                                       description: Text("Its Mac stopped sharing it, or it finished more than a day ago."))
                    .padding(.top, 80)
            }
        }
        .background(p.pageBackground)
        .navigationTitle(card?.live == false ? "Finished run" : "Run")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem {
                Menu {
                    Picker("Page style", selection: $style) {
                        ForEach(RunPageStyle.allCases, id: \.self) { Label($0.title, systemImage: symbol($0)).tag($0) }
                    }
                } label: {
                    Label("Page style", systemImage: symbol(style))
                }
            }
        }
        .refreshable { await model.reader.reload() }
    }

    private func symbol(_ style: RunPageStyle) -> String { style == .lanes ? "chart.bar.xaxis" : "text.alignleft" }
}
