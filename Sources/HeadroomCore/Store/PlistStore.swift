import Foundation

/// Writes `data` atomically (a `.<name>.<pid>.tmp` beside it, then a rename), so readers never see a partial file.
public func writeAtomically(_ data: Data, to url: URL, as name: String, mode: mode_t) throws {
    let folder = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let tmp = folder.appendingPathComponent(".\(name).\(getpid()).tmp")
    try data.write(to: tmp)
    chmod(tmp.path, mode)
    if rename(tmp.path, url.path) != 0 {
        try? FileManager.default.removeItem(at: tmp)
        throw CocoaError(.fileWriteUnknown)
    }
}

/// Atomic binary-plist persistence for one Codable value (PLAN §4.2: `state.plist`).
public struct PlistStore<Value: Codable & Sendable>: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// `~/Library/Application Support/Headroom/<name>`.
    public static func standardDirectory() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Headroom", isDirectory: true)
    }

    public static func standard(named name: String) -> Self {
        Self(url: standardDirectory().appendingPathComponent(name))
    }

    public func load() -> Value? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        if let value = try? PropertyListDecoder().decode(Value.self, from: data) { return value }
        // The caller starts fresh and its next save replaces this file: keep the one that couldn't
        // be read beside it, so history isn't gone for good.
        try? data.write(to: url.appendingPathExtension("undecodable"), options: [.atomic])
        return nil
    }

    public func save(_ value: Value) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(value)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: [.atomic])
    }
}

/// Coalesces saves: the first `schedule()` arms a timer; `flush()` saves immediately (on quit).
public actor DebouncedSaver {
    private let delay: Duration
    private let save: @Sendable () async -> Void
    private var pending: Task<Void, Never>?

    public init(delay: Duration = .seconds(300), save: @escaping @Sendable () async -> Void) {
        self.delay = delay
        self.save = save
    }

    public func schedule() {
        guard pending == nil else { return }
        pending = Task { [weak self, delay] in
            if (try? await Task.sleep(for: delay)) != nil { await self?.fire() }
        }
    }

    public func flush() async {
        pending?.cancel()
        pending = nil
        await save()
    }

    public var isPending: Bool { pending != nil }

    /// Not `flush()`: cancelling the task this runs in would cancel the save with it.
    private func fire() async {
        pending = nil
        await save()
    }
}
