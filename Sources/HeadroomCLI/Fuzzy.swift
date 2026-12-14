import Foundation
import HeadroomKit

/// Edit distance, for "did you mean".
enum Fuzzy {
    static func distance(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        // `d[i][j]`: from the first i letters of one to the first j of the other.
        var d = (0...x.count).map { i in (0...y.count).map { i + $0 } }
        for i in x.indices {
            for j in y.indices {
                var edits = min(d[i][j + 1] + 1, d[i + 1][j] + 1, d[i][j] + (x[i] == y[j] ? 0 : 1))
                // Optimal string alignment: a swapped pair of letters counts as one edit.
                if i > 0, j > 0, x[i] == y[j - 1], x[i - 1] == y[j] { edits = min(edits, d[i - 1][j - 1] + 1) }
                d[i + 1][j + 1] = edits
            }
        }
        return d[x.count][y.count]
    }

    /// Up to `limit` of `candidates` close to `word`, closest first: by the whole id, or by its
    /// last part (so `schema` finds `api/schema`).
    static func closest(_ word: String, in candidates: [String], limit: Int = 3) -> [String] {
        let scored = candidates.map { c -> (String, Int) in
            let whole = distance(word, c)
            let tail = distance(TaskPath.last(word), TaskPath.last(c))
            return (c, min(whole, tail + (TaskPath.last(word) == word ? 0 : 1)))
        }
        let near = scored.filter { $0.1 <= max(2, word.count / 3) }.sorted { ($0.1, $0.0) < ($1.1, $1.0) }
        return near.prefix(limit).map(\.0)
    }
}
