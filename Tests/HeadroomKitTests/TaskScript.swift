import Foundation
import Testing
@testable import HeadroomKit

// Shared by HeadroomKitTests and HeadroomCLITests (there by a symbolic link): both tell their runs as scripts.

/// A named script: a line at the margin names it, and what happens is indented under it. `TL` plays one as a run's events,
/// `Transcript` as commands. After ` # ` comes a comment.
struct Scenario: CustomTestStringConvertible {
    var testDescription: String
    var lines: [(text: Substring, at: SourceLocation)] = []

    /// `opening`: how every one of them begins. In `@Test(arguments:)`, where this belongs, `location` is the function under the script.
    static func all(_ script: String, opening: String = "", at location: SourceLocation = #_sourceLocation) -> [Scenario] {
        let lines = script.split(separator: "\n", omittingEmptySubsequences: false)
        var all: [Scenario] = [], at = location
        at.line -= lines.count + 1
        for text in lines {
            at.line += 1
            if text.isEmpty { continue }
            if text.hasPrefix(" ") { all[all.count - 1].lines.append((text, at)) } else {
                all.append(Scenario(testDescription: String(text), lines: opening.split(separator: "\n").map { ($0, location) }))
            }
        }
        return all
    }
}

enum Script {
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// Split at spaces and `;` outside quotes.
    static func words(_ line: some StringProtocol) -> ArraySlice<Substring> {
        Substring(line).matches(of: /;|(?:[^\s;"]|"(?:\\.|[^"\\])*")+/).map(\.output).prefix { $0 != "#" }
    }

    /// `90`, `2h`, `1d+60`.
    static func seconds(_ text: Any) -> Double? {
        "\(text)".split(separator: "+").reduce(0) { sum, part in
            let unit = ["m": 60.0, "h": 3600, "d": 86400][String(part.suffix(1))]
            return Double(unit == nil ? part : part.dropLast()).flatMap { n in sum.map { $0 + n * (unit ?? 1) } }
        }
    }

    /// The `field=value`s among `words`; a value is JSON, or else itself.
    static func fields(_ words: [Substring]) -> [String: Any] {
        words.reduce(into: [:]) { fields, word in
            let parts = word.split(separator: "=", maxSplits: 1)
            if parts.count == 2, !word.hasPrefix("\"") { fields[String(parts[0])] = value(parts[1]) }
        }
    }

    static func value(_ word: Substring) -> Any {
        (try? JSONSerialization.jsonObject(with: Data(word.utf8), options: .fragmentsAllowed)) ?? String(word.replacing("\"", with: ""))
    }
}

extension TaskRun {
    func node(_ id: String) -> TaskNode { nodes.first { $0.id == id }! }

    /// Checks written as in a script, for a run that isn't straight from a fold.
    func check(_ checks: String, at location: SourceLocation = #_sourceLocation) {
        for step in Script.words(checks).split(separator: ";") { check(Array(step), checks, location) }
    }

    /// `words[0]` names the run or one of its tasks; the rest is what must hold of it.
    func check(_ words: [Substring], _ line: String, _ location: SourceLocation) {
        let node = nodes.first { $0.id == words[0] }
        let facts = if words[0] == "run" {
            self.facts(["attention": "\(attention)", "settled": isSettled, "your_turn": yourTurn, "needs_input": needsInput,
                        "best_title": bestTitle ?? "nil", "agent_title": agentTitle ?? "nil", "tokens_per_effort": TaskFold.tokensPerEffortUnit([self]) ?? "nil",
                        "job_nodes": jobNodes.map(\.id), "earlier_jobs": earlierJobs.map(\.id)])
        } else { node?.facts(["attention": "\(node!.attention)"]) ?? [:] }
        // A misspelt field, or a task that isn't there, must not pass for a field that isn't.
        facts.check(words.dropFirst(), "\(line): \(words[0])", location) { key in
            facts.count > 0 && (TaskRun.CodingKeys(stringValue: key) != nil || TaskNode.CodingKeys(stringValue: key) != nil)
        }
    }
}

extension NSDictionary {
    /// What must hold of a JSON object: `key.path=value` (`nil`: it isn't there, a list: `a,b`), `flag`, `!flag`, or just its state.
    /// A path through a list is the list of what each item has there; `key.keys` is what an object has, sorted.
    func check(_ words: some Sequence<Substring>, _ subject: String, _ location: SourceLocation, known: (String) -> Bool = { _ in true }) {
        for word in words {
            let parts = word.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false), flag = String(word.drop { $0 == "!" })
            let isFlag = self[flag].map { CFGetTypeID($0 as CFTypeRef) == CFBooleanGetTypeID() } ?? false
            let key = parts.count == 2 ? String(parts[0]) : isFlag ? flag : "state"
            let expected = parts.count == 2 ? "\(Script.value(parts[1]))" : isFlag ? (word == flag ? "1" : "0") : flag
            let found: Any? = key.hasSuffix(".keys") ? (value(forKeyPath: String(key.dropLast(5))) as? [String: Any])?.keys.sorted()
                : ["", "progress.", "attempts."].lazy.compactMap { self.value(forKeyPath: $0 + key) }.first
            #expect((found != nil || known(String(key.prefix { $0 != "." }))) && agrees(found, expected),
                    "\(subject) \(key) is \(found ?? "nil")", sourceLocation: location)
        }
    }

    private func agrees(_ found: Any?, _ expected: String) -> Bool {
        switch found {
        case let n as NSNumber: return Double(expected).map { abs(n.doubleValue - $0) <= 1e-9 * Swift.max(1, abs($0)) } ?? false
        case let s as String:
            if s == expected { return true }
            guard let date = try? Date(s, strategy: .iso8601), let seconds = Script.seconds(expected) else { return false }
            return date == Script.t0.addingTimeInterval(seconds)
        case let object as [String: Any]: return agrees(object.sorted { $0.key < $1.key }.map(\.value), expected)
        case let nested as [[Any]] where !nested.isEmpty: return agrees(nested.flatMap(\.self), expected)
        case let list as [Any]:
            let items = expected.split(separator: ",", omittingEmptySubsequences: false)
            return list.isEmpty && expected.isEmpty || list.count == items.count && zip(list, items).allSatisfy { agrees($0, "\($1)") }
        case is NSNull: return ["nil", "<null>"].contains(expected) // `null` in JSON; in a list read through, any nil
        default: return expected == "nil"
        }
    }
}

extension Encodable {
    /// Its JSON, with what it works out from that.
    func facts(_ derived: [String: Any] = [:]) -> NSDictionary {
        let json = try! JSONSerialization.jsonObject(with: TasksFile.encoder().encode(self)) as! [String: Any]
        return json.merging(derived) { $1 } as NSDictionary
    }
}
