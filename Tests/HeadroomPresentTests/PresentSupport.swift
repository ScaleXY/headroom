import Foundation
@testable import HeadroomKit

let american = Locale(identifier: "en_US")

/// The calendar in a time zone, so what a test expects doesn't depend on where it runs.
func gregorian(_ zone: String) -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: zone)!
    c.locale = american
    return c
}
