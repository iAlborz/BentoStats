import Foundation

/// One app's reading and writing over the ledger's window.
public struct AppDiskUsage: Sendable, Equatable, Identifiable {
    public var id: String { name }
    public var name: String
    /// The app's bundle, or the executable of a process outside any app.
    public var path: String?
    public var readBytes: UInt64
    public var writtenBytes: UInt64

    public init(name: String, path: String? = nil, readBytes: UInt64 = 0, writtenBytes: UInt64 = 0) {
        self.name = name
        self.path = path
        self.readBytes = readBytes
        self.writtenBytes = writtenBytes
    }
}

public struct DiskUsageReport: Sendable, Equatable {
    /// The furthest back it reaches.
    public static let window: TimeInterval = 3600

    /// Heaviest first, by what was read and written together.
    public var apps: [AppDiskUsage]
    /// How far back it reaches: an hour, once it has been kept that long.
    public var span: TimeInterval

    public init(apps: [AppDiskUsage] = [], span: TimeInterval = 0) {
        self.apps = apps
        self.span = span
    }
}

/// Who has been reading and writing the disk over the last hour.
///
/// The process list ranks what is moving now, and only while the panel is open. This
/// keeps the longer account: every half minute it reads each process's lifetime totals,
/// which the kernel keeps, and files what was added since the last reading under the
/// process's app, a minute at a time, for an hour. A reading is one `proc_pid_rusage`
/// call for each of this user's processes, a few milliseconds for several hundred,
/// and nothing between readings.
///
/// A process that starts and exits between two readings is never seen, so a build's
/// compilers are undercounted. A gap between readings, which is the Mac asleep or the
/// engine paused, starts the account again: what was written across a night is not the
/// last hour's.
///
/// Concurrency: `read` hops to the ledger's own queue, which is the only place its
/// state is touched; `reading` is that work, callable directly from a test.
final class ProcessDiskLedger: @unchecked Sendable {
    static let interval: TimeInterval = 30
    private static let longestGap: TimeInterval = 120
    private static let rowLimit = 10

    /// Filed by name alone: two copies of an app, or two versions of a tool, are one
    /// thing to whoever is reading the list.
    private struct Owner: Hashable {
        var name: String
        var path: String?

        static func == (a: Owner, b: Owner) -> Bool { a.name == b.name }
        func hash(into hasher: inout Hasher) { hasher.combine(name) }
    }

    private struct Baseline {
        /// Tells a process from a later one given its pid.
        var started: UInt64
        var read: UInt64
        var written: UInt64
        var owner: Owner
    }

    private struct Minute {
        var index: Int
        var usage: [Owner: (read: UInt64, written: UInt64)]
    }

    private let queue = DispatchQueue(label: "com.airstat.disk-ledger", qos: .utility)
    private var baselines: [pid_t: Baseline] = [:]
    private var minutes: [Minute] = []
    private var coveredSince: Date?
    private var lastReading: Date?
    /// `mach_absolute_time` at the last reading, the clock process start times are in.
    private var lastReadingTicks: UInt64 = 0
    private var pids: [pid_t] = []

    func read(at now: Date = Date(), completion: @escaping @Sendable (DiskUsageReport) -> Void) {
        queue.async { completion(self.reading(at: now)) }
    }

    func reading(at now: Date) -> DiskUsageReport {
        guard let count = ownPIDs() else {
            return report(at: now)
        }
        let restarting = lastReading.map { now.timeIntervalSince($0) > Self.longestGap } ?? true
        if restarting {
            minutes.removeAll()
            coveredSince = now
        }

        var added: [Owner: (read: UInt64, written: UInt64)] = [:]
        var live = Set<pid_t>(minimumCapacity: count)
        var usage = rusage_info_v4()
        for index in 0..<count {
            let pid = pids[index]
            guard pid > 0 else { continue }
            let ok = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
                }
            } == 0
            guard ok else { continue }
            live.insert(pid)
            let read = usage.ri_diskio_bytesread
            let written = usage.ri_diskio_byteswritten
            var delta: (read: UInt64, written: UInt64) = (0, 0)
            let owner: Owner
            if var known = baselines[pid], known.started == usage.ri_proc_start_abstime {
                if read >= known.read, written >= known.written {
                    delta = (read - known.read, written - known.written)
                }
                known.read = read
                known.written = written
                baselines[pid] = known
                owner = known.owner
            } else {
                guard let identity = AppIdentity.owner(of: pid) else { continue }
                owner = Owner(name: identity.name, path: identity.path)
                // Started since the last reading, so all it has done falls inside it.
                if usage.ri_proc_start_abstime >= lastReadingTicks { delta = (read, written) }
                baselines[pid] = Baseline(started: usage.ri_proc_start_abstime, read: read,
                                          written: written, owner: owner)
            }
            guard !restarting, delta.read + delta.written > 0 else { continue }
            let sum = added[owner] ?? (0, 0)
            added[owner] = (sum.read + delta.read, sum.written + delta.written)
        }
        if baselines.count > live.count {
            baselines = baselines.filter { live.contains($0.key) }
        }

        let minute = Int(now.timeIntervalSince1970 / 60)
        if !added.isEmpty {
            if minutes.last?.index == minute {
                for (owner, delta) in added {
                    let sum = minutes[minutes.count - 1].usage[owner] ?? (0, 0)
                    minutes[minutes.count - 1].usage[owner] = (sum.read + delta.read, sum.written + delta.written)
                }
            } else {
                minutes.append(Minute(index: minute, usage: added))
            }
        }
        minutes.removeAll { $0.index <= minute - Int(DiskUsageReport.window / 60) }
        lastReading = now
        lastReadingTicks = mach_absolute_time()
        return report(at: now)
    }

    /// This user's processes, the ones whose totals can be read, into `pids`.
    private func ownPIDs() -> Int? {
        if pids.isEmpty { pids = [pid_t](repeating: 0, count: 2048) }
        let pidSize = MemoryLayout<pid_t>.size
        while true {
            let bytes = pids.withUnsafeMutableBufferPointer {
                proc_listpids(UInt32(PROC_UID_ONLY), geteuid(), $0.baseAddress, Int32($0.count * pidSize))
            }
            // Refused, as the App Sandbox refuses it: the same list through `sysctl`.
            guard bytes > 0 else {
                return errno == EPERM ? kernProcPIDs(&pids, filter: UInt32(PROC_UID_ONLY), argument: geteuid()) : nil
            }
            let count = Int(bytes) / pidSize
            // An exactly full buffer means the list was cut short.
            guard count == pids.count else { return count }
            pids = [pid_t](repeating: 0, count: pids.count * 2)
        }
    }

    private func report(at now: Date) -> DiskUsageReport {
        var totals: [Owner: (read: UInt64, written: UInt64)] = [:]
        for minute in minutes {
            for (owner, delta) in minute.usage {
                let sum = totals[owner] ?? (0, 0)
                totals[owner] = (sum.read + delta.read, sum.written + delta.written)
            }
        }
        let apps = totals
            .map { AppDiskUsage(name: $0.key.name, path: $0.key.path, readBytes: $0.value.read, writtenBytes: $0.value.written) }
            .sorted { ($0.readBytes + $0.writtenBytes, $1.name) > ($1.readBytes + $1.writtenBytes, $0.name) }
            .prefix(Self.rowLimit)
        return DiskUsageReport(apps: Array(apps),
                               span: coveredSince.map { min(now.timeIntervalSince($0), DiskUsageReport.window) } ?? 0)
    }
}
