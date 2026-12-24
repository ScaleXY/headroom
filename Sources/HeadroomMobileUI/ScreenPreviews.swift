import HeadroomKit
import HeadroomSync
import HeadroomWidgetUI
import SwiftUI

/// The phone's screens drawn without their scroll views or navigation, for the PNG renderer
/// (`HeadroomWidgetPreview --mobile`). ImageRenderer can't draw a scroll view's content.
@MainActor public enum MobileScreenPreview {
    /// The Limits tab: every visible account's card, the tightest first.
    public static func limits(_ model: MobileModel) -> some View {
        VStack(spacing: 14) { ForEach(model.orderedAccounts) { PaceCardView(model: model, account: $0) } }
    }

    /// The first account's Limits card in full, as its account page shows it.
    public static func limitsDetail(_ model: MobileModel) -> some View {
        model.orderedAccounts.first.map { PaceCardView(model: model, account: $0, full: true) }
    }

    /// The runs on Now in one list style, and a run's own page.
    public static func runs(_ page: RunsPageModel, _ style: RunsListStyle) -> some View {
        RunsSection(page: page, model: MobileModel(live: nil), pinned: style, showFinished: true)
    }
    public static func run(_ card: RunCardModel, _ style: RunPageStyle) -> some View { RunPageView(card: card, style: style) }

    /// The Activity tab for a range, with cached reads counted or not.
    /// `selection` selects those bars on every card, to show the span chip.
    public static func activity(_ model: MobileModel, range: ActivityRange, mode: ActivityMode, selection: Range<Int>? = nil) -> some View {
        ActivityTabContent(model: model, range: .constant(range), mode: .constant(mode), preselected: selection)
    }

    /// Past weeks for every account, as the bottom of the Activity tab draws them.
    public static func pastWeeks(_ model: MobileModel, dark: Bool) -> some View {
        Palette(dark ? .dark : .light).pastWeeks(model.orderedAccounts, now: model.reader.now) { $0.shortLabel }
    }
}
