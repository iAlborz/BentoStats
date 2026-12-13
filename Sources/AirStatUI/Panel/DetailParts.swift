import SwiftUI
import AppKit
import AirStatKit

// The pieces of a detail that do more than show a reading: a process that can be quit,
// the apps on the network, the Wi-Fi signal, and the power moving between the adapter,
// the battery and the Mac.

// MARK: - Processes

/// The app a process can be quit through.
@MainActor
enum AppQuit {
    /// The running app whose bundle holds this process, so that a browser's helper
    /// offers to quit the browser. Nil for a process outside any app, for what the Mac
    /// itself runs and would only start again, for this app, and in the App Sandbox,
    /// which lets no app quit another.
    static func app(owning process: ProcessRow) -> NSRunningApplication? {
        guard !Capabilities.isSandboxed, let path = process.executablePath,
              let bundle = AppIdentity.bundlePath(forExecutable: path) else { return nil }
        let url = URL(fileURLWithPath: bundle).resolvingSymlinksInPath()
        return NSWorkspace.shared.runningApplications.first {
            $0.bundleURL?.resolvingSymlinksInPath() == url && isQuittable($0)
        }
    }

    private static func isQuittable(_ app: NSRunningApplication) -> Bool {
        guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              app.bundleIdentifier != "com.apple.finder" else { return false }
        switch app.activationPolicy {
        case .regular: return true
        // A menu bar app is the user's to quit; Control Centre and its like are not.
        case .accessory: return app.bundleURL?.path.hasPrefix("/System/") == false
        default: return false
        }
    }
}

/// One process in a detail's list: its icon, its name, and what it is ranked by. Under
/// the pointer, a row that belongs to an app offers to quit that app, the way its own
/// Quit command would, so it can still ask about unsaved work. If it is still running a
/// few seconds later, the offer becomes Force Quit.
struct DetailProcessRow<Trailing: View>: View {
    let process: ProcessRow
    @ViewBuilder var trailing: Trailing

    @State private var isHovering = false
    @State private var stage = Stage.idle

    private enum Stage { case idle, asked, stuck }

    var body: some View {
        let app = isHovering || stage != .idle ? AppQuit.app(owning: process) : nil
        HStack(spacing: Design.Space.s) {
            ProcessIcon(process: process, size: 14)
            Text(process.name)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Design.Palette.primaryText)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: Design.Space.s)
            if let app { quit(app) }
            trailing
        }
        .frame(height: 18)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
    }

    @ViewBuilder
    private func quit(_ app: NSRunningApplication) -> some View {
        let name = app.localizedName ?? process.name
        switch stage {
        case .idle:
            pill(String(localized: "Quit"), help: String(localized: "Quit \(name)"), isUrgent: false) {
                app.terminate()
                stage = .asked
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(4))
                    if !app.isTerminated { stage = .stuck }
                }
            }
        case .asked:
            Text("Quitting…")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Design.Palette.tertiaryText)
        case .stuck:
            pill(String(localized: "Force Quit"), help: String(localized: "Force Quit \(name)"), isUrgent: true) {
                app.forceTerminate()
                stage = .asked
            }
        }
    }

    private func pill(_ title: String, help: String, isUrgent: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(isUrgent ? Color.white : Design.Palette.primaryText)
                .padding(.horizontal, Design.Space.m)
                .frame(height: 16)
                .background(Capsule().fill(isUrgent ? Color(nsColor: .systemRed) : Color.white.opacity(0.16)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

// MARK: - Network

/// Which apps are on the network right now, and how fast.
///
/// macOS keeps this account itself and `nettop` reads it out, as Activity Monitor's
/// Network tab does. It is asked for one reading at a time, 30 ms each, every two
/// seconds while the list is on screen and never otherwise: left running it spins a
/// whole core. Two readings make a rate, and a browser's helpers are added up under the
/// browser. Not in the App Sandbox, which will not run it.
@MainActor
@Observable
final class NetworkAppMonitor {
    struct Usage: Identifiable, Equatable {
        var id: String { name }
        var name: String
        var path: String?
        var down: Double
        var up: Double
    }

    /// Nil until two readings have been taken.
    private(set) var apps: [Usage]?

    private var previous: [pid_t: Counters] = [:]
    private var previousAt: Date?
    private var owners: [pid_t: (name: String, path: String?)] = [:]

    struct Counters: Sendable {
        var down: UInt64
        var up: UInt64
    }

    /// Reads until the task it runs in is cancelled, which is when its view goes away.
    func run() async {
        while !Task.isCancelled {
            if let reading = await Self.reading() { take(reading, at: Date()) }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private func take(_ reading: [pid_t: Counters], at now: Date) {
        defer {
            previous = reading
            previousAt = now
            owners = owners.filter { reading[$0.key] != nil }
        }
        guard let previousAt, now.timeIntervalSince(previousAt) > 0.5 else { return }
        let elapsed = now.timeIntervalSince(previousAt)
        var totals: [String: Usage] = [:]
        for (pid, counters) in reading {
            // A connection that closed takes its bytes out of the total; that is not
            // traffic, so a total that fell counts as nothing.
            guard let before = previous[pid], counters.down >= before.down, counters.up >= before.up else { continue }
            let down = Double(counters.down - before.down) / elapsed
            let up = Double(counters.up - before.up) / elapsed
            guard down + up > 0 else { continue }
            guard let owner = owners[pid] ?? AppIdentity.owner(of: pid) else { continue }
            owners[pid] = owner
            // By name: two copies of an app, or two versions of a tool, are one thing
            // to whoever is reading the list.
            var usage = totals[owner.name] ?? Usage(name: owner.name, path: owner.path, down: 0, up: 0)
            usage.down += down
            usage.up += up
            totals[owner.name] = usage
        }
        // Under a couple of kilobytes a second is every app's idle chatter.
        apps = totals.values.filter { $0.down + $0.up >= 2048 }
            .sorted { ($0.down + $0.up, $1.name) > ($1.down + $1.up, $0.name) }
    }

    nonisolated private static func reading() async -> [pid_t: Counters]? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { continuation.resume(returning: nettop()) }
        }
    }

    /// One reading: each process's bytes in and out over the connections it has open,
    /// leaving out what never leaves the Mac.
    nonisolated private static func nettop() -> [pid_t: Counters]? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        process.arguments = ["-P", "-L", "1", "-x", "-n", "-t", "external", "-J", "bytes_in,bytes_out"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return parse(String(decoding: data, as: UTF8.self))
    }

    /// Lines of "Google Chrome H.1234,5678,910,": a name cut short, its pid, bytes in
    /// and bytes out.
    nonisolated static func parse(_ text: String) -> [pid_t: Counters] {
        var reading: [pid_t: Counters] = [:]
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count >= 3, let dot = fields[0].lastIndex(of: "."),
                  let pid = pid_t(fields[0][fields[0].index(after: dot)...]),
                  let down = UInt64(fields[1]), let up = UInt64(fields[2]) else { continue }
            reading[pid] = Counters(down: down, up: up)
        }
        return reading
    }
}

/// The apps on the network now, busiest first, each with what it is taking in and
/// sending out, in the colours the card gives the two directions.
struct NetworkApps: View {
    let formatter: MetricFormatter
    @State private var monitor = NetworkAppMonitor()

    var body: some View {
        NetworkAppRows(apps: monitor.apps, formatter: formatter)
            .task { await monitor.run() }
    }
}

struct NetworkAppRows: View {
    let apps: [NetworkAppMonitor.Usage]?
    let formatter: MetricFormatter

    var body: some View {
        if let apps, !apps.isEmpty {
            VStack(spacing: 3) {
                ForEach(apps.prefix(5)) { app in
                    DetailProcessRow(process: ProcessRow(pid: 0, name: app.name, executablePath: app.path)) {
                        rate("arrow.down", app.down, BentoGrid.downColors[0])
                        rate("arrow.up", app.up, BentoGrid.upColors[0])
                    }
                }
            }
        } else {
            Text(apps == nil ? String(localized: "Measuring…") : String(localized: "Nothing is using the network"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Design.Palette.tertiaryText)
                .frame(maxWidth: .infinity, minHeight: 18)
        }
    }

    private func rate(_ symbol: String, _ bytesPerSecond: Double, _ color: Color) -> some View {
        HStack(spacing: 2) {
            Image(systemName: symbol).font(.system(size: 8, weight: .bold))
            Text(formatter.networkRate(bytesPerSecond))
                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                .lineLimit(1)
        }
        .foregroundStyle(color)
        .frame(width: 70, alignment: .trailing)
        .opacity(bytesPerSecond >= 1 ? 1 : 0.35)
    }
}

// MARK: - Wi-Fi signal

/// Wi-Fi's fan of arcs, six marks where the menu bar has three, as many lit as the
/// signal is strong.
struct SignalArcs: View {
    /// 0 for no signal to 1 for the strongest.
    let quality: Double
    let colors: [Color]

    private static let arcs = 5

    var body: some View {
        Canvas { context, size in
            let marks = Self.arcs + 1
            // Any signal at all lights the dot.
            let lit = max(1, Int((min(max(quality, 0), 1) * Double(marks)).rounded()))
            let center = CGPoint(x: size.width / 2, y: size.height - 2.5)
            let step = (size.height - 4) / CGFloat(Self.arcs)
            let on = GraphicsContext.Shading.linearGradient(
                Gradient(colors: colors), startPoint: CGPoint(x: 0, y: size.height), endPoint: CGPoint(x: size.width, y: 0))
            let off = GraphicsContext.Shading.color(Design.Palette.track)
            context.fill(Path(ellipseIn: CGRect(x: center.x - 2.2, y: center.y - 2.2, width: 4.4, height: 4.4)), with: on)
            for arc in 1...Self.arcs {
                var path = Path()
                path.addArc(center: center, radius: step * CGFloat(arc), startAngle: .degrees(-135),
                            endAngle: .degrees(-45), clockwise: false)
                context.stroke(path, with: arc < lit ? on : off, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
            }
        }
        .accessibilityHidden(true)
    }

    /// The signal in a word, at the strengths a router's own guidance draws its lines.
    static func word(rssi: Int) -> String {
        switch rssi {
        case (-55)...: return String(localized: "Excellent")
        case (-67)...: return String(localized: "Good")
        case (-75)...: return String(localized: "Okay")
        default: return String(localized: "Weak")
        }
    }
}

// MARK: - Power

/// Where the Mac's power is coming from and going to. The adapter, the battery and the
/// Mac stand in a row; a line runs from the adapter to the battery and on from the
/// battery to the Mac, and one over the top from the adapter straight to the Mac. A line
/// carrying power has its watts on it and dots running the way the power does.
///
/// What the adapter delivers and what goes in or out of the battery are both measured;
/// what reaches the Mac from the adapter is the first less what is charging the battery.
struct PowerFlow: View {
    let power: PowerSnapshot
    let formatter: MetricFormatter
    let colors: [Color]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let size = CGSize(width: 306, height: 104)
    private static let row: CGFloat = 54
    private static let over: CGFloat = 14
    private static let adapter: CGFloat = 38
    private static let battery: CGFloat = 153
    private static let mac: CGFloat = 268

    /// Under this, a figure is the meter's noise.
    private static let floor = 0.1

    var body: some View {
        let charging = max(power.batteryWatts ?? 0, 0)
        let discharging = max(-(power.batteryWatts ?? 0), 0)
        let incoming: Double? = power.isPluggedIn ? power.adapterInWatts : 0
        let direct = incoming.map { max($0 - charging, 0) }
        let total = direct.map { $0 + discharging }
        // Plugged in with no figure for it, the line still runs, at a walk.
        let lines = [
            FlowLines.Line(points: [CGPoint(x: Self.adapter, y: Self.row - 22), CGPoint(x: Self.adapter, y: Self.over),
                                    CGPoint(x: Self.mac, y: Self.over), CGPoint(x: Self.mac, y: Self.row - 28)],
                           watts: power.isPluggedIn ? direct ?? 1 : 0),
            FlowLines.Line(points: [CGPoint(x: Self.adapter + 24, y: Self.row), CGPoint(x: Self.battery - 31, y: Self.row)],
                           watts: charging),
            FlowLines.Line(points: [CGPoint(x: Self.battery + 30, y: Self.row), CGPoint(x: Self.mac - 30, y: Self.row)],
                           watts: discharging),
        ]
        ZStack {
            FlowLines(lines: lines.map { $0.watts >= Self.floor ? $0 : $0.idle },
                      color: NSColor(colors[0]), isMoving: !reduceMotion)
            icon("powerplug.fill", isLit: power.isPluggedIn).position(x: Self.adapter, y: Self.row)
            caption(String(localized: "Adapter"),
                    power.isPluggedIn ? power.adapterWatts.map { "\(formatter.count($0)) W" } : String(localized: "Unplugged"),
                    isLit: power.isPluggedIn, at: Self.adapter)
            BatteryGraphic(fraction: (power.percentage ?? 0) / 100, isCharging: power.isCharging,
                           charge: colors[0], scale: 0.42)
                .frame(width: 40, height: 18)
                .position(x: Self.battery, y: Self.row)
            caption(String(localized: "Battery"), power.percentage.map { formatter.percentValue($0) },
                    isLit: true, at: Self.battery)
            icon("laptopcomputer", isLit: true).position(x: Self.mac, y: Self.row)
            caption(String(localized: "Mac"), total.map { formatter.watts($0) }, isLit: true, at: Self.mac)
            if power.isPluggedIn, let direct, direct >= Self.floor {
                // Set into the line, which it breaks.
                figure(direct)
                    .padding(.horizontal, Design.Space.s)
                    .background(BentoGrid.surface)
                    .position(x: Self.battery, y: Self.over)
            }
            if charging >= Self.floor {
                figure(charging).position(x: (Self.adapter + Self.battery) / 2 - 2, y: Self.row - 12)
            }
            if discharging >= Self.floor {
                figure(discharging).position(x: (Self.battery + Self.mac) / 2 - 2, y: Self.row - 12)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: summary(direct: direct, charging: charging, discharging: discharging)))
    }

    private func icon(_ symbol: String, isLit: Bool) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(isLit ? Design.Palette.primaryText : Design.Palette.tertiaryText)
            .frame(width: 38, height: 38)
            .background(Circle().fill(Color.white.opacity(0.08)))
    }

    private func caption(_ name: String, _ value: String?, isLit: Bool, at x: CGFloat) -> some View {
        VStack(spacing: 1) {
            Text(name)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Design.Palette.secondaryText)
            Text(value ?? " ")
                .font(.system(size: 11, weight: .bold).monospacedDigit())
                .foregroundStyle(isLit ? Design.Palette.primaryText : Design.Palette.tertiaryText)
                .contentTransition(.numericText())
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(width: 76)
        .position(x: x, y: Self.row + 36)
    }

    private func figure(_ watts: Double) -> some View {
        Text(formatter.watts(watts))
            .font(.system(size: 11, weight: .bold).monospacedDigit())
            .foregroundStyle(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            .contentTransition(.numericText())
    }

    private func summary(direct: Double?, charging: Double, discharging: Double) -> String {
        var parts: [String] = []
        if power.isPluggedIn, let direct, direct >= Self.floor {
            parts.append(String(localized: "Adapter to Mac: \(formatter.watts(direct))"))
        }
        if charging >= Self.floor {
            parts.append(String(localized: "Adapter to battery: \(formatter.watts(charging))"))
        }
        if discharging >= Self.floor {
            parts.append(String(localized: "Battery to Mac: \(formatter.watts(discharging))"))
        }
        return parts.joined(separator: ", ")
    }
}

/// The lines of the power diagram. A line carrying power is a row of dots in the
/// battery's green that run towards its arrowhead, faster the more it carries; an idle
/// one is a faint rule. Core Animation moves the dots, in the window server, so they
/// cost the app nothing while they run.
struct FlowLines: NSViewRepresentable {
    struct Line: Equatable {
        /// The corners it turns, first to last.
        var points: [CGPoint]
        var watts: Double

        var idle: Line { Line(points: points, watts: 0) }
    }

    let lines: [Line]
    let color: NSColor
    let isMoving: Bool

    func makeNSView(context: Context) -> FlowLinesView { FlowLinesView() }

    func updateNSView(_ view: FlowLinesView, context: Context) {
        view.show(lines, color: color, isMoving: isMoving)
    }
}

final class FlowLinesView: NSView {
    private var lines: [FlowLines.Line] = []
    private var isMoving = false
    private static let gap: CGFloat = 7

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Top-left origin, as the SwiftUI drawing over it has.
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ lines: [FlowLines.Line], color: NSColor, isMoving: Bool) {
        // Only the watts changing, which they do at every reading, leaves the dots
        // running as they were: starting them again each time would make them stutter.
        let shape = lines.map { $0.watts > 0 }
        guard shape != self.lines.map({ $0.watts > 0 }) || lines.map(\.points) != self.lines.map(\.points)
                || isMoving != self.isMoving else { return }
        self.lines = lines
        self.isMoving = isMoving
        layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
        for line in lines where line.points.count >= 2 {
            let stroke = CAShapeLayer()
            stroke.path = path(through: line.points)
            stroke.fillColor = nil
            stroke.lineCap = .round
            stroke.lineJoin = .round
            guard line.watts > 0 else {
                stroke.strokeColor = NSColor(white: 1, alpha: 0.12).cgColor
                stroke.lineWidth = 1.5
                layer?.addSublayer(stroke)
                continue
            }
            stroke.strokeColor = color.cgColor
            stroke.lineWidth = 3
            stroke.lineDashPattern = [0.01, NSNumber(value: Double(Self.gap))]
            layer?.addSublayer(stroke)
            layer?.addSublayer(head(of: line, color: color))
            if isMoving {
                let run = CABasicAnimation(keyPath: "lineDashPhase")
                run.fromValue = 0
                run.toValue = -(Self.gap + 0.01)
                // A trickle crawls and a hundred watts runs.
                run.duration = max(0.22, 0.75 - line.watts / 100 * 0.5)
                run.repeatCount = .infinity
                stroke.add(run, forKey: "run")
            }
        }
    }

    private func path(through points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        path.move(to: points[0])
        for index in 1..<points.count - 1 {
            path.addArc(tangent1End: points[index], tangent2End: points[index + 1], radius: 8)
        }
        path.addLine(to: points[points.count - 1])
        return path
    }

    private func head(of line: FlowLines.Line, color: NSColor) -> CAShapeLayer {
        let end = line.points[line.points.count - 1]
        let before = line.points[line.points.count - 2]
        let angle = atan2(end.y - before.y, end.x - before.x)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: end.x + 6 * cos(angle), y: end.y + 6 * sin(angle)))
        for side in [-1.0, 1.0] {
            path.addLine(to: CGPoint(x: end.x + 4.5 * cos(angle + side * .pi / 2),
                                     y: end.y + 4.5 * sin(angle + side * .pi / 2)))
        }
        path.closeSubpath()
        let head = CAShapeLayer()
        head.path = path
        head.fillColor = color.cgColor
        return head
    }
}
