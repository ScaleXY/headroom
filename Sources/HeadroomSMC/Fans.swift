import Foundation

/// The fan curve: lowest speed at `minTemp`, full speed at `maxTemp`, a straight line between.
/// Below `minTemp` the fans are macOS's again.
public struct FanCurve: Equatable, Sendable {
    /// Full speed must come by this temperature (°C); the app offers up to 95.
    public static let highestMaxTemp: Double = 100

    public var minTemp: Double
    public var maxTemp: Double

    public init(minTemp: Double, maxTemp: Double) {
        self.minTemp = minTemp
        self.maxTemp = maxTemp
    }

    public var isValid: Bool { minTemp.isFinite && maxTemp.isFinite && minTemp < maxTemp }

    /// How far along the fan's range to run at this temperature, 0...1.
    public func level(at temperature: Double) -> Double {
        guard isValid else { return 1 }
        return min(1, max(0, (temperature - minTemp) / (maxTemp - minTemp)))
    }
}

/// Turns temperature readings into fan levels, one tick at a time. Pure, so it can be tested.
///
/// It takes the fans from macOS once the sensor reaches the min temperature and gives
/// them back a little below it, so they don't flap at the threshold. Speeds go up at once and
/// come down gently: chip sensors swing by tens of degrees in a second under bursty load.
public struct FanGovernor: Sendable {
    public var curve: FanCurve
    /// Degrees below the min temperature before the fans go back to macOS.
    private static let releaseMargin: Double = 3
    /// The most the level may drop per tick.
    private static let maxFallPerTick: Double = 0.04
    /// The level last asked for; nil while macOS has the fans.
    public private(set) var level: Double?

    public init(curve: FanCurve) { self.curve = curve }

    /// The level to run at for this reading; nil = leave the fans to macOS. `hottestAverage` is the
    /// CPU's or the GPU's, whichever is hotter: a curve on a cool GPU mustn't hold the fans down
    /// while the CPU cooks.
    public mutating func tick(temperature: Double?, hottestAverage: Double? = nil) -> Double? {
        // No reading: don't guess, run flat out until one comes back.
        guard let temperature else { level = 1; return level }
        if level == nil, temperature < curve.minTemp { return nil }
        if let level, level <= 0, temperature < curve.minTemp - Self.releaseMargin {
            self.level = nil
            return nil
        }
        let want = (hottestAverage ?? 0) >= FanCurve.highestMaxTemp ? 1 : curve.level(at: temperature)
        level = max(want, (level ?? want) - Self.maxFallPerTick)
        return level
    }
}

/// What the fan curve follows. Die sensor names vary by chip; their prefixes don't:
/// `Tp` performance cores, `Te` efficiency cores, `Tg` GPU.
public enum FanSensor: String, CaseIterable, Sendable {
    /// Every CPU and GPU die sensor, averaged: tracks the whole chip and moves smoothly.
    case chipAverage
    case cpuAverage
    case gpuAverage
    /// The single hottest die sensor: reacts fastest, but jumps with every burst of load.
    case hottest

    public static let `default` = FanSensor.chipAverage

    public var title: String { about.title }
    public var help: String { about.help }

    private var about: (title: String, help: String, prefixes: [String]) {
        switch self {
        case .chipAverage:
            ("CPU & GPU average", "The average of every CPU and GPU core. Follows the whole chip and changes smoothly.", ["Tp", "Te", "Tg"])
        case .cpuAverage: ("CPU average", "The average of the CPU cores. Suits builds, tests and agents running tools.", ["Tp", "Te"])
        case .gpuAverage: ("GPU average", "The average of the GPU cores. Suits local models.", ["Tg"])
        case .hottest: ("Hottest core", "The single hottest core. Reacts fastest, but jumps around with bursts of load.", ["Tp", "Te", "Tg"])
        }
    }

    func includes(_ key: SMC.Key) -> Bool { about.prefixes.contains(where: key.description.hasPrefix) }

    /// Combines raw readings into this sensor's temperature, in °C.
    func temperature(_ readings: [SMC.Key: Double]) -> Double? {
        // Unused sensors read 0; a few report garbage.
        let values = readings.filter { includes($0.key) && $0.value > 5 && $0.value < 130 }.map(\.value)
        guard !values.isEmpty else { return nil }
        return self == .hottest ? values.max() : values.reduce(0, +) / Double(values.count)
    }
}

/// The fans and chip temperatures on this Mac.
public final class Thermals {
    private let smc: SMC
    /// Every CPU and GPU die sensor, found once.
    private var sensors: [SMC.Key]?

    public init() throws(SMC.Failure) { smc = try SMC() }

    public var fanCount: Int { number("FNum").map { Int($0) } ?? 0 }

    /// Current speed in rpm.
    public func speed(fan: Int) -> Double? { number("F\(fan)Ac") }

    public func temperature(_ sensor: FanSensor) -> Double? { sensor.temperature(readings(sensor)) }

    /// The sensor's temperature, and the CPU's or GPU's average, whichever is hotter.
    public func temperatures(_ sensor: FanSensor) -> (followed: Double?, hottestAverage: Double?) {
        let all = readings(.hottest)
        return (sensor.temperature(all), [FanSensor.cpuAverage, .gpuAverage].compactMap { $0.temperature(all) }.max())
    }

    private func readings(_ sensor: FanSensor) -> [SMC.Key: Double] {
        // Kept only once the keys could be listed: a failed first try isn't "no sensors" for good.
        if sensors == nil, let keys = try? smc.allKeys() {
            sensors = keys.filter { FanSensor.hottest.includes($0) && (try? smc.info($0))?.type == "flt " }
        }
        var readings: [SMC.Key: Double] = [:]
        for key in sensors ?? [] where sensor.includes(key) { readings[key] = number(key) }
        return readings
    }

    private func number(_ key: SMC.Key) -> Double? { try? smc.number(key) }
}

// MARK: Control (root only)

extension Thermals {
    /// Runs a fan at `level` (0...1) of its range, taking it from macOS if needed.
    public func run(fan: Int, level: Double) throws(SMC.Failure) {
        guard let lowest = number("F\(fan)Mn"), let highest = number("F\(fan)Mx"), highest > lowest else { throw .badSize }
        if number("F\(fan)Md") != 1 {
            // Apple Silicon before M4 hides manual mode behind the fan test flag, and thermalmonitord
            // takes a few seconds to let go once it's set: until then the mode write fails with 0x82.
            let unlocking = smc.has("Ftst")
            if unlocking, number("Ftst") != 1 { try smc.setNumber("Ftst", 1) }
            try Self.retrying(for: unlocking ? Self.unlockTimeout : 0) { () throws(SMC.Failure) in
                try smc.setNumber("F\(fan)Md", 1)
            }
        }
        try smc.setNumber("F\(fan)Tg", lowest + (highest - lowest) * min(1, max(0, level)))
    }

    /// How long to keep asking for manual mode after setting `Ftst`.
    static let unlockTimeout: TimeInterval = 6

    /// Runs `body`, retrying while the SMC answers 0x82 (busy: macOS still has the fans) until
    /// `timeout` has passed. Any other failure, or 0x82 past the deadline, is thrown.
    static func retrying(
        for timeout: TimeInterval,
        every interval: TimeInterval = 0.1,
        now: () -> Date = Date.init,
        sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
        _ body: () throws(SMC.Failure) -> Void
    ) throws(SMC.Failure) {
        let deadline = now().addingTimeInterval(timeout)
        while true {
            do {
                try body()
                return
            } catch {
                guard error == .result(0x82), now() < deadline else { throw error }
                sleep(interval)
            }
        }
    }

    /// Hands every fan back to macOS. False when one may still be held, so ask again.
    public func release() -> Bool {
        let fans = fanCount
        var released = fans > 0  // 0: the SMC couldn't say, and nothing was handed back
        for key in (0..<fans).map({ SMC.Key("F\($0)Md") }) + ["Ftst"] {
            do { try smc.setNumber(key, 0) } catch {
                // No such key, or macOS has it back already.
                if error != .result(0x84), number(key) ?? 1 == 1 { released = false }
            }
        }
        return released
    }
}
