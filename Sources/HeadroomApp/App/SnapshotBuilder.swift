import Foundation
import HeadroomKit

extension Presenter {
    /// `snapshot.json` from the same inputs the cards use, so the CLI and the popover agree.
    @MainActor func snapshot(_ model: AppModel) -> Snapshot {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        return snapshot(appVersion: version, model.paceInputs().map { input in
            let day = input.provider == .gemini ? nil : model.buckets.totals(input.provider, from: now - 86400, to: now)
            return snapshot(input, day: day.map { ($0.tokens, $0.dollars) }, outage: model.majorOutages[input.provider])
        })
    }
}
