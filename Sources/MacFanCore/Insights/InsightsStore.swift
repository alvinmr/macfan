import Foundation

/// Everything Insights remembers between launches.
///
/// The file format is a promise: every MacFan from 1.0 on reads every file an earlier one
/// wrote. Adding an optional field needs nothing. A change older MacFans can't read bumps
/// `currentVersion` and teaches `init(from:)` to read the previous version too. The tests
/// keep a file from each version and check it still loads.
public struct InsightsData: Codable, Hashable, Sendable {
    public static let momentRetention: TimeInterval = 30 * 24 * 3600
    /// MacFan 0.3 to 0.5 wrote no version; their files are version 1.
    public static let currentVersion = 1

    /// Newest first.
    public private(set) var moments: [HotMoment] = []
    public var cooling = CoolingLog()

    public init() {}

    public mutating func add(_ moment: HotMoment) {
        moments.insert(moment, at: 0)
        let cutoff = moment.end.addingTimeInterval(-Self.momentRetention)
        moments.removeAll { $0.end < cutoff }
    }

    public mutating func clearMoments() {
        moments = []
    }

    private enum CodingKeys: String, CodingKey {
        case version, moments, cooling
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        guard version <= Self.currentVersion else {
            throw DecodingError.dataCorruptedError(
                forKey: .version, in: container,
                debugDescription: "Written by a newer MacFan (version \(version), this one reads up to \(Self.currentVersion))"
            )
        }
        moments = try container.decodeIfPresent([HotMoment].self, forKey: .moments) ?? []
        cooling = try container.decodeIfPresent(CoolingLog.self, forKey: .cooling) ?? CoolingLog()
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.currentVersion, forKey: .version)
        try container.encode(moments, forKey: .moments)
        try container.encode(cooling, forKey: .cooling)
    }
}

/// Reads and writes `InsightsData` as one small JSON file. A file that can't be read is
/// treated as empty rather than an error, so MacFan always starts. It is moved aside first,
/// never overwritten: it may come from a newer MacFan, or be worth recovering by hand.
public struct InsightsFile: Sendable {
    public let url: URL

    public init(url: URL = InsightsFile.defaultURL) {
        self.url = url
    }

    public static var defaultURL: URL {
        URL.applicationSupportDirectory.appending(path: "MacFan/insights.json")
    }

    public func load() -> InsightsData {
        loadReportingProblems().insights
    }

    /// Also says where an unreadable file was moved, and why it couldn't be read.
    public func loadReportingProblems() -> (insights: InsightsData, setAside: URL?, problem: String?) {
        guard let data = try? Data(contentsOf: url) else { return (InsightsData(), nil, nil) }
        do {
            return (try JSONDecoder().decode(InsightsData.self, from: data), nil, nil)
        } catch {
            return (InsightsData(), setAside(), String(describing: error))
        }
    }

    /// Moves the file to `insights-unreadable-<date>.json` next to it.
    private func setAside() -> URL? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = "insights-unreadable-\(formatter.string(from: Date())).json"
        let destination = url.deletingLastPathComponent().appending(path: name)
        do {
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        } catch {
            return nil
        }
    }

    public func save(_ insights: InsightsData) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(insights).write(to: url, options: .atomic)
    }
}
