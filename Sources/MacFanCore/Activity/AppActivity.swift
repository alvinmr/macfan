import CPrivateIOKit
import Darwin
import Foundation

/// CPU time a process has used so far.
public struct ProcessSample: Hashable, Sendable {
    public let pid: Int32
    /// Path of the executable, e.g. `/Applications/Safari.app/Contents/MacOS/Safari`.
    public let path: String
    public let cpuNanoseconds: UInt64
    /// When the process started, in any unit. Tells a reused pid from the process that had it before.
    public let startTime: UInt64
    /// The resource coalition the process belongs to, when known.
    public let coalition: UInt64?
    /// Started since the previous sample, so all its CPU time is new. `false` for a process
    /// that was running but not read last time: its time is unknown until the next sample.
    public let isNew: Bool

    public init(pid: Int32, path: String, cpuNanoseconds: UInt64, startTime: UInt64 = 0,
                coalition: UInt64? = nil, isNew: Bool = true) {
        self.pid = pid
        self.path = path
        self.cpuNanoseconds = cpuNanoseconds
        self.startTime = startTime
        self.coalition = coalition
        self.isNew = isNew
    }
}

/// CPU time a resource coalition has used so far: every process in it, including the ones
/// that have already exited. macOS shares these for every process, the system's included.
public struct CoalitionSample: Hashable, Sendable {
    public let id: UInt64
    public let cpuNanoseconds: UInt64

    public init(id: UInt64, cpuNanoseconds: UInt64) {
        self.id = id
        self.cpuNanoseconds = cpuNanoseconds
    }
}

/// CPU time used by the whole Mac so far, in scheduler ticks summed over every core.
public struct CPULoad: Hashable, Sendable {
    public let busyTicks: UInt64
    public let totalTicks: UInt64

    public init(busyTicks: UInt64, totalTicks: UInt64) {
        self.busyTicks = busyTicks
        self.totalTicks = totalTicks
    }

    /// The counters right now. A single cheap kernel call.
    public static func current() -> CPULoad? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let ticks = info.cpu_ticks
        let user = UInt64(ticks.0), system = UInt64(ticks.1), idle = UInt64(ticks.2), nice = UInt64(ticks.3)
        return CPULoad(busyTicks: user + system + nice, totalTicks: user + system + idle + nice)
    }

    /// Each `mach_host_self()` call adds a port reference, so take one and keep it.
    private static let host = mach_host_self()
}

/// An app and how hard it is working the CPU right now.
public struct AppActivity: Identifiable, Hashable, Sendable {
    public static let systemID = "system"

    /// The app bundle's path, or the executable's for command-line tools.
    public let id: String
    public let name: String
    /// For the app's icon. `nil` for command-line tools.
    public let bundlePath: String?
    /// Share of one core, like Activity Monitor: 200 means two cores flat out.
    public let cpuPercent: Double
    /// Share of the whole Mac's processing power, 0…100.
    public let shareOfMac: Double

    public init(id: String, name: String, bundlePath: String?, cpuPercent: Double, cores: Int) {
        self.id = id
        self.name = name
        self.bundlePath = bundlePath
        self.cpuPercent = cpuPercent
        self.shareOfMac = cpuPercent / Double(max(cores, 1))
    }

    /// Everything macOS won't itemize for us: the kernel, WindowServer, other users' processes.
    public var isSystem: Bool { id == Self.systemID }

    /// Part of macOS rather than something the user installed.
    public var isSystemComponent: Bool { Self.isSystemComponent(id: id) }

    static func isSystemComponent(id: String) -> Bool {
        id == systemID || isSystemPath(id) || id.hasPrefix(ActivityTracker.knownPrefix)
    }

    /// Where macOS keeps its own programs. Not `/usr/local`, which is Homebrew's and the user's.
    static func isSystemPath(_ path: String) -> Bool {
        path.hasPrefix("/System/") || path.hasPrefix("/sbin/") || path.hasPrefix("/bin/")
            || (path.hasPrefix("/usr/") && !path.hasPrefix("/usr/local/"))
    }
}

/// Turns successive process samples into per-app CPU usage. Helper processes count
/// toward the app that contains them, so "Google Chrome" shows up once, not as forty helpers.
public struct ActivityTracker: Sendable {
    private struct ProcessKey: Hashable {
        let pid: Int32
        let startTime: UInt64
    }

    private let cores: Int
    /// `owner(ofExecutable:)` by path, which would otherwise split hundreds of paths per sample.
    private var owners: [String: (id: String, name: String, bundlePath: String?)] = [:]
    private var previous: (date: Date, load: CPULoad?)?
    /// The last reading of each process. Processes in a quiet coalition aren't read, so a
    /// reading can be older than `previous`.
    private var processReadings: [ProcessKey: (date: Date, cpu: UInt64)] = [:]
    /// The last reading of each coalition. Quiet ones are read less often than every sample,
    /// so a reading can be older than `previous`.
    private var coalitionReadings: [UInt64: (date: Date, cpu: UInt64, isBusy: Bool)] = [:]
    private var updates = 0

    /// How long a quiet coalition may go unread. Its CPU time is cumulative, so reading it
    /// late loses nothing but latency.
    public static let quietCoalitionInterval: TimeInterval = 10

    public init(cores: Int = ProcessInfo.processInfo.activeProcessorCount) {
        self.cores = cores
    }

    /// Whether a coalition with none of the user's processes is worth reading at `date`:
    /// unknown and busy ones every sample, quiet ones every `quietCoalitionInterval`.
    public func wantsCoalition(_ id: UInt64, at date: Date) -> Bool {
        guard let reading = coalitionReadings[id] else { return true }
        return reading.isBusy || date.timeIntervalSince(reading.date) >= Self.quietCoalitionInterval
    }

    /// Whether a coalition just read has used no CPU worth mentioning since its last reading,
    /// so its processes needn't be read: none of them can have been busy.
    public func isQuiet(_ coalition: CoalitionSample, at date: Date) -> Bool {
        guard let reading = coalitionReadings[coalition.id], date > reading.date,
              coalition.cpuNanoseconds >= reading.cpu else { return false }
        return Double(coalition.cpuNanoseconds - reading.cpu) < date.timeIntervalSince(reading.date) * 1_000_000_000 / 200
    }

    /// Busiest first. `nil` on the first call, which only sets the baseline.
    ///
    /// macOS only shares per-process CPU time for the user's own processes, but it shares
    /// per-coalition totals for everything. Time a coalition used beyond what its listed
    /// processes account for (system daemons, processes that exited between samples) is
    /// credited to the executable `coalitionLeader` names, or to `AppActivity.isSystem` when
    /// it names none, as for the kernel. `coalitions` may leave out quiet ones; see
    /// `wantsCoalition(_:at:)`. With the whole Mac's `load`, whatever is still unaccounted
    /// for goes to `AppActivity.isSystem` too.
    public mutating func update(_ samples: [ProcessSample], coalitions: [CoalitionSample] = [], load: CPULoad? = nil,
                                at date: Date, coalitionLeader: (UInt64) -> String? = { _ in nil }) -> [AppActivity]? {
        defer { previous = (date, load) }
        guard let previous, date > previous.date else {
            for sample in samples {
                processReadings[ProcessKey(pid: sample.pid, startTime: sample.startTime)] = (date, sample.cpuNanoseconds)
            }
            for coalition in coalitions { coalitionReadings[coalition.id] = (date, coalition.cpuNanoseconds, true) }
            return nil
        }
        let elapsed = date.timeIntervalSince(previous.date) * 1_000_000_000

        var usage: [String: (name: String, bundlePath: String?, nanoseconds: Double)] = [:]
        var listed: [UInt64: Double] = [:]
        for sample in samples {
            let key = ProcessKey(pid: sample.pid, startTime: sample.startTime)
            let reading = processReadings.updateValue((date, sample.cpuNanoseconds), forKey: key)
            let before: UInt64
            if let reading {
                // Not read last time: its time since then is left to its coalition's leftover.
                guard reading.date == previous.date else { continue }
                before = reading.cpu
            } else {
                // A process that started since the last sample used all its time in between.
                guard sample.isNew else { continue }
                before = 0
            }
            guard sample.cpuNanoseconds > before else { continue }
            let used = Double(sample.cpuNanoseconds - before)
            let owner = cachedOwner(ofExecutable: sample.path)
            usage[owner.id, default: (owner.name, owner.bundlePath, 0)].nanoseconds += used
            if let coalition = sample.coalition { listed[coalition, default: 0] += used }
        }

        // Below this a coalition's leftover is the two readings being a moment apart.
        let noise = elapsed / 100
        var system = 0.0
        for coalition in coalitions {
            let before = coalitionReadings[coalition.id]
            // A coalition seen for the first time counts as busy, so its next reading gives it a rate.
            var isBusy = true
            defer { coalitionReadings[coalition.id] = (date, coalition.cpuNanoseconds, isBusy) }
            guard let before, date > before.date, coalition.cpuNanoseconds >= before.cpu else { continue }
            let span = date.timeIntervalSince(before.date) * 1_000_000_000
            let used = Double(coalition.cpuNanoseconds - before.cpu)
            isBusy = used >= span / 200
            let rest: Double
            if before.date == previous.date {
                rest = used - listed[coalition.id, default: 0]
            } else if listed[coalition.id] == nil {
                // Read less often than every sample: its average rate, over this sample.
                rest = used / span * elapsed
            } else {
                continue
            }
            guard rest >= noise else { continue }
            if let leader = coalitionLeader(coalition.id) {
                let owner = cachedOwner(ofExecutable: leader)
                usage[owner.id, default: (owner.name, owner.bundlePath, 0)].nanoseconds += rest
            } else {
                system += rest
            }
        }

        // Forget coalitions that are gone, now and then: rebuilding the table costs more than reading it.
        updates &+= 1
        if updates % 32 == 0 {
            let horizon = 6 * Self.quietCoalitionInterval
            coalitionReadings = coalitionReadings.filter { date.timeIntervalSince($0.value.date) < horizon }
            processReadings = processReadings.filter { date.timeIntervalSince($0.value.date) < horizon }
        }

        var apps = usage.map {
            AppActivity(id: $0.key, name: $0.value.name, bundlePath: $0.value.bundlePath,
                        cpuPercent: $0.value.nanoseconds / elapsed * 100, cores: cores)
        }
        var systemPercent = system / elapsed * 100
        if let load, let before = previous.load, load.totalTicks > before.totalTicks, load.busyTicks >= before.busyTicks {
            let total = Double(load.busyTicks - before.busyTicks) / Double(load.totalTicks - before.totalTicks) * Double(cores) * 100
            // Ticks and process times are read a moment apart, so small differences are noise.
            let rest = total - apps.map(\.cpuPercent).reduce(0, +) - systemPercent
            if rest > 0 { systemPercent += rest }
        }
        if systemPercent >= 1 {
            apps.append(AppActivity(id: AppActivity.systemID, name: "macOS", bundlePath: nil, cpuPercent: systemPercent, cores: cores))
        }
        return apps.sorted { $0.cpuPercent > $1.cpuPercent }
    }

    private mutating func cachedOwner(ofExecutable path: String) -> (id: String, name: String, bundlePath: String?) {
        if let owner = owners[path] { return owner }
        if owners.count > 4096 { owners = [:] }
        let owner = Self.owner(ofExecutable: path)
        owners[path] = owner
        return owner
    }

    static let knownPrefix = "known:"

    /// Background processes that belong to a feature people recognise, by executable name.
    static let knownProcesses: [String: (name: String, bundlePath: String?)] = {
        let shortcuts = ("Shortcuts", "/System/Applications/Shortcuts.app")
        let spotlight = ("Spotlight", "/System/Library/CoreServices/Spotlight.app")
        let photos = ("Photos", "/System/Applications/Photos.app")
        let storage = ("Storage Cleanup", "/System/Applications/System Settings.app")
        let icloud = ("iCloud Sync", "/System/Applications/System Settings.app")
        return [
            "BackgroundShortcutRunner": shortcuts, "siriactionsd": shortcuts, "WorkflowKitBackgroundRunner": shortcuts,
            "mds": spotlight, "mds_stores": spotlight, "mdworker": spotlight, "mdworker_shared": spotlight,
            "corespotlightd": spotlight, "Spotlight": spotlight,
            "photoanalysisd": photos, "photolibraryd": photos, "mediaanalysisd": photos,
            "deleted": storage, "deleted_helper": storage,
            "bird": icloud, "cloudd": icloud, "fileproviderd": icloud,
        ]
    }()

    /// Who to credit for an executable's CPU time:
    /// - the outermost `.app` or `.appex` bundle containing it, so helpers inside
    ///   `Foo.app/Contents/Frameworks/…` belong to Foo;
    /// - a known feature for macOS background processes ("Shortcuts", not "siriactionsd");
    /// - otherwise the executable, named after its folder when the file is just a version number.
    ///   Copies of one tool in different places (an `ffmpeg` in each of two projects) are one
    ///   row; macOS's own programs keep their path, so they're still recognised as macOS.
    public static func owner(ofExecutable path: String) -> (id: String, name: String, bundlePath: String?) {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        if let index = components.firstIndex(where: { $0.hasSuffix(".app") || $0.hasSuffix(".appex") }) {
            let bundle = components[...index].joined(separator: "/")
            let name = components[index].split(separator: ".").dropLast().joined(separator: ".")
            return (bundle, name, bundle)
        }
        let executable = String(components.last ?? Substring(path))
        if let known = knownProcesses[executable] {
            return (knownPrefix + known.name, known.name, known.bundlePath)
        }
        let isVersion = { (name: Substring) in !name.isEmpty && name.allSatisfy { $0.isNumber || $0 == "." } }
        var name = executable
        if isVersion(Substring(executable)),
           let folder = components.dropLast().last(where: { !isVersion($0) && $0 != "versions" && !$0.isEmpty }) {
            name = String(folder)
        }
        return (AppActivity.isSystemPath(path) ? path : toolPrefix + name, name, nil)
    }

    static let toolPrefix = "tool:"
}

/// Reads CPU time for every process the user owns, through `libproc`, and for every resource
/// coalition, the way sysmond does for Activity Monitor. Needs no privileges.
///
/// Not thread-safe; `ActivityMonitor` owns it.
final class ProcessReader {
    private struct Known {
        let startTime: UInt64
        let path: String
        let coalition: UInt64?
    }

    /// What doesn't change for the life of a process, so each is looked up once.
    private var known: [Int32: Known] = [:]
    /// Leader executables by coalition. Coalition IDs are never reused.
    private var leaders: [UInt64: String?] = [:]
    /// How many of the user's processes each coalition holds, as of the last `sample()`.
    private var ownProcesses: [UInt64: Int] = [:]
    private var pids: [Int32] = []
    private var coalitionList: [CPKCoalitionInfo] = []
    private let uid = getuid()
    /// `ri_user_time`, `ri_system_time` and coalition CPU time are in Mach time units,
    /// which aren't nanoseconds on Apple Silicon.
    private let timebase: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (UInt64(info.numer), UInt64(max(info.denom, 1)))
    }()

    private func nanoseconds(_ machTime: UInt64) -> UInt64 {
        timebase.denom.dividingFullWidth(machTime.multipliedFullWidth(by: timebase.numer)).quotient
    }

    /// The user's processes, except those in a coalition `isQuiet` says used no CPU: reading
    /// each process is most of the cost, and most belong to idle apps. Others' processes fail
    /// `proc_pid_rusage` anyway, so they aren't listed.
    func sample(skippingCoalitions isQuiet: (UInt64) -> Bool = { _ in false }) -> [ProcessSample] {
        let uid = self.uid
        let count = Self.list(into: &pids, blank: 0) { proc_listpids(UInt32(PROC_UID_ONLY), uid, $0, $1) }
        guard count > 0 else { return [] }

        var samples: [ProcessSample] = []
        samples.reserveCapacity(count)
        var seen: [Int32: Known] = [:]
        seen.reserveCapacity(count)
        let knownIsEmpty = known.isEmpty
        for pid in pids.prefix(count) where pid > 0 {
            let cached = known[pid]
            if let cached, let coalition = cached.coalition, isQuiet(coalition) {
                seen[pid] = cached
                continue
            }
            guard let usage = usage(of: pid) else { continue }
            let process: Known
            var isNew = false
            if let cached, cached.startTime == usage.start {
                process = cached
            } else if let path = path(of: pid) {
                // Every pid is listed each sample, so one not seen before has just started.
                isNew = !knownIsEmpty
                process = Known(startTime: usage.start, path: path, coalition: coalition(of: pid))
            } else {
                continue
            }
            seen[pid] = process
            samples.append(ProcessSample(pid: pid, path: process.path, cpuNanoseconds: nanoseconds(usage.cpu),
                                         startTime: usage.start, coalition: process.coalition, isNew: isNew))
        }
        known = seen
        ownProcesses = [:]
        for process in seen.values {
            if let coalition = process.coalition { ownProcesses[coalition, default: 0] += 1 }
        }
        return samples
    }

    /// Resource coalitions that still have a process in it: every one holding several of the
    /// user's processes, and the others `wanted` asks for. Those holding just one of the user's
    /// processes are skipped: `sample()` reads that process anyway, and they are half of all
    /// coalitions. Which coalitions hold the user's processes is as of the last `sample()`.
    func coalitions(where wanted: (UInt64) -> Bool) -> [CoalitionSample] {
        let count = Self.list(into: &coalitionList, blank: CPKCoalitionInfo()) {
            CPKListCoalitions(CPKListCoalitionsSingleType, CPKCoalitionTypeResource, $0, $1)
        }
        guard count > 0 else { return [] }

        var samples: [CoalitionSample] = []
        samples.reserveCapacity(count)
        var usage = CPKCoalitionUsage()
        for info in coalitionList.prefix(count) where info.taskCount > 0 {
            switch ownProcesses[info.coalitionID] {
            case 1 where info.taskCount == 1: continue
            case nil: guard wanted(info.coalitionID) else { continue }
            default: break
            }
            guard CPKCoalitionResourceUsage(info.coalitionID, &usage, MemoryLayout<CPKCoalitionUsage>.size) == 0 else { continue }
            samples.append(CoalitionSample(id: info.coalitionID, cpuNanoseconds: nanoseconds(usage.cpuTime)))
        }
        if leaders.count > 4 * count {
            let live = Set(coalitionList.prefix(count).map(\.coalitionID))
            leaders = leaders.filter { live.contains($0.key) }
        }
        return samples
    }

    /// The executable that leads a coalition: the app, or the launchd job's program.
    /// `nil` for the kernel's. Asks launchd once per coalition, and only when needed.
    func leader(of coalition: UInt64) -> String? {
        if let cached = leaders[coalition] { return cached }
        var path: String?
        if let info = CPKCoalitionCopyInfo(coalition), xpc_get_type(info) == XPC_TYPE_DICTIONARY {
            let pid = Int32(clamping: xpc_dictionary_get_int64(info, CPKCoalitionInfoKeyLeaderPID))
            if pid > 0 { path = self.path(of: pid) }
        }
        leaders[coalition] = path
        return path
    }

    func load() -> CPULoad? {
        CPULoad.current()
    }

    /// Fills `buffer` through a kernel list call that takes a buffer and its size in bytes and
    /// returns the bytes written, or the bytes needed when given no buffer. The buffer is kept
    /// between calls, so the kernel walks its list once per sample, not once to size it and
    /// again to fill it. Returns the number of entries.
    private static func list<Element>(into buffer: inout [Element], blank: Element,
                                      _ call: (UnsafeMutableRawPointer?, Int32) -> Int32) -> Int {
        let stride = MemoryLayout<Element>.stride
        for _ in 0..<2 {
            if !buffer.isEmpty {
                let bytes = buffer.withUnsafeMutableBytes { call($0.baseAddress, Int32($0.count)) }
                let count = Int(bytes) / stride
                // A full buffer may have been cut short.
                if count < buffer.count { return max(count, 0) }
            }
            let needed = Int(call(nil, 0)) / stride
            guard needed > 0 else { return 0 }
            buffer = [Element](repeating: blank, count: needed + needed / 4 + 64)
        }
        return 0
    }

    private func usage(of pid: Int32) -> (cpu: UInt64, start: UInt64)? {
        var info = rusage_info_v2()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
            }
        }
        return result == 0 ? (info.ri_user_time + info.ri_system_time, info.ri_proc_start_abstime) : nil
    }

    private func coalition(of pid: Int32) -> UInt64? {
        var info = CPKPIDCoalitionInfo()
        let size = Int32(MemoryLayout<CPKPIDCoalitionInfo>.size)
        guard proc_pidinfo(pid, CPKPIDCoalitionInfoFlavor, 0, &info, size) == size else { return nil }
        let id = info.coalitionID.0
        return id > 0 ? id : nil
    }

    private func path(of pid: Int32) -> String? {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 4 * Int(MAXPATHLEN)) { buffer in
            let length = Int(proc_pidpath(pid, buffer.baseAddress, UInt32(buffer.count)))
            guard length > 0 else { return nil }
            return String(decoding: buffer.prefix(length), as: UTF8.self)
        }
    }
}

/// Which apps are keeping the CPU busy. Sampling walks every process and coalition, so
/// callers should only ask while someone is looking at the answer.
public actor ActivityMonitor {
    private let reader = ProcessReader()
    private var tracker = ActivityTracker()

    public init() {}

    public func sample(at date: Date = Date()) -> [AppActivity]? {
        // Coalitions first: processes in one that has been quiet needn't be read at all.
        let coalitions = reader.coalitions { tracker.wantsCoalition($0, at: date) }
        let quiet = Set(coalitions.lazy.filter { self.tracker.isQuiet($0, at: date) }.map(\.id))
        let processes = reader.sample { quiet.contains($0) }
        let load = reader.load()
        let reader = self.reader
        return tracker.update(processes, coalitions: coalitions, load: load, at: date) { reader.leader(of: $0) }
    }

    /// Forgets the baseline, so stale totals aren't averaged over a long pause.
    public func reset() {
        tracker = ActivityTracker()
    }
}
