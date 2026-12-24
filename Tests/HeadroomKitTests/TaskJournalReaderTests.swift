import Foundation
import Testing
@testable import HeadroomKit

/// The incremental reader must answer exactly as a full read does, whatever happened to the files.
@Suite struct TaskJournalReaderTests {
    let home = Home()

    /// Reads `run` again: the same events a full read finds. How many there are.
    private func read(_ reader: inout TaskJournalReader, _ run: String = "r1", at location: SourceLocation = #_sourceLocation) -> Int {
        let events = reader.read(run: run, home: home.url)
        #expect(events == home.read(run), sourceLocation: location)
        return events.count
    }

    @Test func appendsAreReadWithoutLosingOrRepeatingALine() throws {
        var reader = TaskJournalReader()
        #expect(read(&reader) == 0)
        try home.append(TL("0.12 add a \"A\""))
        #expect(read(&reader) == 1)
        for i in 1...40 {
            try home.append(TL("\(i).12 progress a step=\(i) steps=40 \"step \(i)\""))
            if i % 3 == 0 { try home.append(TL("\(i).5 activity agent:x tokens=\(i)00"), to: .observed) }
            #expect(read(&reader) == 1 + i + i / 3)
        }
        // Asked again with nothing new: the same events.
        #expect(read(&reader) == 54)
    }

    @Test func aLineStillBeingWrittenIsNotCountedTwice() throws {
        var reader = TaskJournalReader()
        try home.append(TL("0 add a"))
        _ = read(&reader)
        let line = String(decoding: try TaskJournal.line(TL("5 start a").events[0]).dropLast(), as: UTF8.self), half = line.count / 2
        let writes = [
            (String(line.prefix(half)), 1), // half a line: skipped, as a full read skips it
            (String(line.dropFirst(half)), 2), // the rest without its newline: a whole line, read by both
            ("\n", 2),
            (String(decoding: try TaskJournal.line(TL("6 done a").events[0]), as: UTF8.self), 3),
            // Junk and blank lines are skipped one by one.
            ("not json\n\n{\"op\":\"nope\",\"run\":\"r1\",\"ts\":\"2026-11-12T10:00:00Z\"}\n", 3),
            (String(decoding: try TaskJournal.line(TL("7 end").events[0]), as: UTF8.self), 4),
        ]
        for (text, count) in writes {
            let file = try FileHandle(forWritingTo: home.file(.journal))
            try file.seekToEnd()
            try file.write(contentsOf: Data(text.utf8))
            #expect(read(&reader) == count, "\(text)")
        }
    }

    @Test func aReplacedShrunkOrDeletedFileIsReadAfresh() throws {
        var reader = TaskJournalReader()
        try home.append(TL("0 add a"))
        try home.append(TL((0..<30).map { "\($0) activity agent:x tokens=\($0)\n" }.joined()), to: .observed)
        #expect(read(&reader) == 31)
        // Renamed over, as compaction does, by a longer file with other content.
        let observed = home.file(.observed), other = observed.appendingPathExtension("swap")
        let kept = try String(contentsOf: observed, encoding: .utf8).split(separator: "\n").suffix(3).joined(separator: "\n") + "\n"
        try Data(String(repeating: kept, count: 20).utf8).write(to: other)
        #expect(rename(other.path, observed.path) == 0 && read(&reader) == 61)
        // Truncated in place.
        try Data(kept.utf8).write(to: observed, options: [])
        #expect(read(&reader) == 4)
        // Rewritten in place at the same length.
        try FileHandle(forWritingTo: observed).write(contentsOf: Data(kept.replacing("agent:x", with: "agent:y").utf8))
        #expect(read(&reader) == 4)
        try FileManager.default.removeItem(at: observed)
        #expect(read(&reader) == 1)
        try home.append(TL("40 activity agent:x tokens=1"), to: .observed)
        #expect(read(&reader) == 2)
    }

    /// A long observed run written in batches, compacted on the way as the app does, read after
    /// every batch: the reader never differs from a full read, and holds only the runs it is told to.
    @Test func compactionAndForgottenRunsReadTheSame() throws {
        var reader = TaskJournalReader(), inodes: Set<Int?> = []
        let (journal, observed) = TaskCompactionTests.stream(seed: 7, hours: 16), count = observed.events.count
        try home.append(journal)
        try home.append(TL("0 add b run=r2"))
        for i in stride(from: 0, to: count, by: 50) {
            try home.append(TL(Array(observed.events[i..<min(i + 50, count)])), to: .observed)
            // A full read each time is the slow part: every eighth batch, and the last.
            if i % 400 == 0 || i + 50 >= count { _ = read(&reader) }
            inodes.insert(try home.attribute(.systemFileNumber, home.file(.observed)))
        }
        // Compaction replaced the file on the way.
        #expect(inodes.count > 1 && TaskJournal.compactObserved(run: "r1", home: home.url) > 0)
        _ = read(&reader)
        #expect(read(&reader, "r2") == 1)
        reader.keep(only: ["r2"])
        try home.append(TL("90000 done b run=r2"))
        _ = read(&reader)
        #expect(read(&reader, "r2") == 2)
    }
}
