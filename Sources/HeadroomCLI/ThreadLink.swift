import Foundation
import HeadroomKit

/// The link that opens a session's own thread in the app hosting it, recorded in `run.meta`'s
/// `link` so a click on a run's notification (or Open Session) lands on that thread, not just in
/// the app. Only T3 Code says which thread a session is: `$T3CODE_THREAD_ID`. Its links are
/// `t3code://threads/<environment>/<thread>`, the environment being the id T3 Code keeps in
/// `$T3CODE_HOME/userdata/environment-id` (`~/.t3` by default).
///
/// Self-contained on purpose: hooks and `headroom task` commands each add one call.
enum ThreadLink {
    /// The session's thread link, when it runs in T3 Code.
    static func current(environment: [String: String], read: (String) -> String? = readSmallFile) -> String? {
        guard let thread = component(environment["T3CODE_THREAD_ID"]) else { return nil }
        let base = environment["T3CODE_HOME"].flatMap { $0.isEmpty ? nil : $0 }
            ?? environment["HOME"].flatMap { $0.isEmpty ? nil : ($0 as NSString).appendingPathComponent(".t3") }
        guard let base, let env = component(read((base as NSString).appendingPathComponent("userdata/environment-id"))) else { return nil }
        return "t3code://threads/\(env)/\(thread)"
    }

    /// A `run.meta` event carrying the session's thread link, when there is one and the run's
    /// journal hasn't recorded it last. None outside T3 Code, without reading anything.
    static func update(run: String, home: URL, environment: [String: String], at: Date, source: TaskSource) -> [TaskEvent] {
        guard let link = current(environment: environment) else { return [] }
        // Only `run.meta` lines carry links: the rest needn't be decoded to find the last.
        let journal = (try? Data(contentsOf: TaskJournal.url(run: run, stream: .journal, home: home))) ?? Data()
        let meta = Data("run.meta".utf8)
        let metas = journal.split(separator: 0x0A).filter { $0.range(of: meta) != nil }.flatMap { TaskJournal.decode(Data($0)) }
        guard recorded(metas) != link else { return [] }
        return [TaskEvent(at: at, run: run, source: source, op: .meta(title: nil, project: nil, harness: nil, link: link))]
    }

    /// The latest link a run's metadata recorded.
    static func recorded(_ events: [TaskEvent]) -> String? {
        var link: String?
        for e in events {
            if case .meta(_, _, _, _, _, _, _, _, let l) = e.op, let l { link = l }
        }
        return link
    }

    /// An id fit for a path segment: ASCII letters and digits, `-` and `_`, at most 128.
    static func component(_ raw: String?) -> String? {
        guard let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty, s.count <= 128,
              s.unicodeScalars.allSatisfy({ ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || $0 == "-" || $0 == "_" }) else { return nil }
        return s
    }

    static func readSmallFile(_ path: String) -> String? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        return (try? h.read(upToCount: 512)).map { String(decoding: $0, as: UTF8.self) }
    }
}
