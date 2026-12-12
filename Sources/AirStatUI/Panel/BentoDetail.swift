import SwiftUI
import AppKit
import AirStatKit

/// What clicking a bento card opens beside the panel: the whole of that part of the Mac.
///
/// The card answers "how is it now" at whatever size its design has room for. The detail
/// answers everything else, in the same order every time: the figures that matter most
/// as tiles, what is responsible for them, how they have been over the day, and last
/// the small print, as rows that copy what they say when clicked. It repeats what some
/// card designs show, because others show one figure and no more, and the detail has to
/// be whole beside any of them.
///
/// It stays open until its card is clicked again, another card is clicked or it is
/// closed, so what is in it can be pointed at and used.
///
/// Drawn the way the panel is: tiles on the panel's backdrop, each a big reading in the
/// card's colour over a short caption. Temperatures are thermometers wherever they
/// appear, red as the card's is, and a part's temperature sits with the part: the GPU's
/// with the GPU, the battery's with the battery, the SSD's with the SSD.
struct BentoDetail: View {
    let module: PanelModule
    let engine: MetricsEngine
    let settings: SettingsStore
    /// Closes the detail. Absent where it is only drawn.
    var close: (() -> Void)? = nil
    /// Closes the panel, once something the detail opened has taken over.
    var dismiss: (() -> Void)? = nil

    static let inset: CGFloat = 12
    private static let gap: CGFloat = 10
    /// Three of the panel's cells across, so the tiles keep the cards' rhythm.
    static let width: CGFloat = inset * 2 + 110 * 3 + gap * 2

    /// Which window the history shows, once the user has picked one.
    @State private var historyRange: HistoryRange?
    /// What the Top Processes detail ranks by.
    @State private var ranking: PanelModule = .cpu

    private var formatter: MetricFormatter {
        MetricFormatter(settings: settings.settings.general)
    }

    private var palette: [Color] {
        BentoGrid.palette(module)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Self.gap) {
            header
            content
        }
        .padding(Self.inset)
        .frame(width: Self.width, alignment: .topLeading)
        .environment(\.metricFormatter, formatter)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: Design.Space.s) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(gradient(palette))
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Design.Palette.primaryText)
            if module == .network, engine.network.value?.isVPNActive == true {
                Text("VPN")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Design.Palette.secondaryText)
                    .padding(.horizontal, Design.Space.s)
                    .padding(.vertical, Design.Space.xxs)
                    .background(Capsule().fill(Design.Palette.track))
            }
            Spacer(minLength: 0)
            if let shortcut {
                HeaderButton(title: shortcut.title, symbol: "arrow.up.forward") {
                    NSWorkspace.shared.open(shortcut.url)
                    dismiss?()
                }
            }
            if let close {
                HeaderButton(title: nil, symbol: "xmark", action: close)
                    .accessibilityLabel("Close")
            }
        }
        .padding(.leading, Design.Space.xs)
    }

    /// Where the rest of this part of the Mac is looked after: Activity Monitor for what
    /// processes are doing, System Settings for the rest. Nothing for temperatures,
    /// which macOS shows nowhere.
    private struct Shortcut {
        let title: String
        let url: URL
    }

    private var shortcut: Shortcut? {
        func pane(_ id: String, _ title: String = String(localized: "Settings…")) -> Shortcut? {
            URL(string: "x-apple.systempreferences:\(id)").map { Shortcut(title: title, url: $0) }
        }
        switch module {
        case .cpu, .memory, .gpu, .processes: return Self.activityMonitor
        case .disk: return pane("com.apple.settings.Storage")
        case .battery: return engine.power.value?.hasBattery == true ? pane("com.apple.Battery-Settings.extension") : nil
        case .network:
            return pane(engine.network.value?.wifi != nil ? "com.apple.wifi-settings-extension"
                                                          : "com.apple.Network-Settings.extension")
        case .system: return pane("com.apple.SystemProfiler.AboutExtension", String(localized: "About This Mac"))
        case .thermal: return nil
        }
    }

    /// Under the name macOS gives it in the user's language.
    private static let activityMonitor: Shortcut? = {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor")
        else { return nil }
        let name = FileManager.default.displayName(atPath: url.path)
        return Shortcut(title: name.hasSuffix(".app") ? String(name.dropLast(4)) : name, url: url)
    }()

    /// The card's own name for the thing, where the card shows one.
    private var title: String {
        switch module {
        case .disk: return String(localized: "SSD")
        case .network:
            guard let network = engine.network.value else { return module.label }
            return network.wifi != nil ? String(localized: "Wi-Fi") : network.connectionType.label
        case .battery: return engine.power.value?.hasBattery == false ? String(localized: "Power") : module.label
        default: return module.label
        }
    }

    private var symbol: String {
        guard module == .network, let network = engine.network.value else { return module.symbolName }
        return network.wifi != nil ? "wifi" : "network"
    }

    // MARK: Modules

    @ViewBuilder
    private var content: some View {
        switch module {
        case .cpu: section(engine.cpu) { cpu($0) }
        case .memory: section(engine.memory) { memory($0) }
        case .gpu: section(engine.gpu) { gpu($0) }
        case .disk: section(engine.disk) { disk($0) }
        case .battery: section(engine.power) { battery($0) }
        case .network: section(engine.network) { network($0) }
        case .thermal: section(engine.thermal) { thermal($0) }
        case .system: section(engine.system) { system($0) }
        case .processes: section(engine.processes) { processes($0) }
        }
    }

    /// Every process list at full length, one at a time: the cards show three short ones.
    @ViewBuilder
    private func processes(_ processes: ProcessSnapshot) -> some View {
        Picker("Top Processes", selection: $ranking) {
            Text("CPU").tag(PanelModule.cpu)
            Text("Memory").tag(PanelModule.memory)
            Text("GPU").tag(PanelModule.gpu)
            Text("SSD").tag(PanelModule.disk)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        let rows = top(ranking, 10)
        tile {
            if rows.isEmpty {
                placeholder(ranking == .disk ? String(localized: "Nothing is using the disk") : MetricFormatter.unavailable)
            } else {
                processRows(rows)
            }
        }
        details([Detail(String(localized: "Processes"), formatter.count(processes.totalProcessCount)),
                 Detail(String(localized: "Threads"), formatter.count(processes.totalThreadCount))])
    }

    /// The load overall and per cluster, how hot it is running, and what is keeping it busy.
    @ViewBuilder
    private func cpu(_ cpu: CPUSnapshot) -> some View {
        stats(clusters(cpu))
        // The queue behind the load, over the last minute: above the number of cores,
        // work is waiting.
        stats(cpuTemperatures() + [Stat(formatter.fixed(cpu.loadAverage.one, decimals: 2), String(localized: "Load average"))])
        processList(top(.cpu, 5))
        history()
        details([Detail(String(localized: "Processes"), formatter.count(cpu.processCount)),
                 Detail(String(localized: "Threads"), formatter.count(cpu.threadCount))])
    }

    private func clusters(_ cpu: CPUSnapshot) -> [Stat] {
        let performance = cpu.coreKinds.filter { $0 == .performance }.count
        let efficiency = cpu.coreKinds.filter { $0 == .efficiency }.count
        var clusters = [Stat(formatter.percent(cpu.total.busy), String(localized: "Usage"), fraction: cpu.total.busy)]
        if let busy = cpu.performanceBusy, performance > 0 {
            clusters.append(Stat(formatter.percent(busy), String(localized: "\(performance) P-cores"), fraction: busy))
        }
        if let busy = cpu.efficiencyBusy, efficiency > 0 {
            // Green, as the chip draws its efficiency cores.
            clusters.append(Stat(formatter.percent(busy), String(localized: "\(efficiency) E-cores"), fraction: busy,
                                 colors: [Color(nsColor: .systemGreen), Color(nsColor: .systemMint)]))
        }
        return clusters
    }

    private func cpuTemperatures() -> [Stat] {
        guard let thermal = engine.thermal.value, let celsius = thermal.cpuCelsius else { return [] }
        var items = [temperature(celsius, String(localized: "Temperature"))]
        // Only where it says something the average does not.
        if let hottest = Self.hottest(thermal, .cpu, ifMoreThanOne: true), hottest.rounded() > celsius.rounded() {
            items.append(temperature(hottest, String(localized: "Hotspot")))
        }
        return items
    }

    /// How much is in use and whether that is a problem, what the used part is made of,
    /// and what is using the most.
    @ViewBuilder
    private func memory(_ memory: MemorySnapshot) -> some View {
        let swap = memory.swapTotalBytes > 0 ? String(localized: "Swap of \(formatter.memory(memory.swapTotalBytes))") : String(localized: "Swap used")
        stats([Stat(formatter.memory(memory.usedBytes), String(localized: "Used"), fraction: memory.usedFraction),
               Stat(memory.memoryPressure.label,
                    String(localized: "Pressure · \(formatter.percent(memory.pressureFraction))"),
                    fraction: memory.pressureFraction,
                    colors: BentoGrid.pressureColors(memory.memoryPressure)),
               Stat(formatter.memory(memory.swapUsedBytes), swap)])
        tile(title: String(localized: "What's in memory")) { composition(memory) }
        processList(top(.memory, 5))
        history()
    }

    /// The load, the GPU's memory, its two engines where it reports them, how hot it
    /// runs and what is using it.
    @ViewBuilder
    private func gpu(_ gpu: GPUSnapshot) -> some View {
        let device = gpu.primary
        stats(gpuReadings(device))
        if let device, let renderer = device.rendererUtilization, let tiler = device.tilerUtilization {
            stats([Stat(formatter.percent(renderer), String(localized: "Renderer"), fraction: renderer),
                   Stat(formatter.percent(tiler), String(localized: "Tiler"), fraction: tiler)])
        }
        processList(top(.gpu, 5))
        history(available: device?.utilization != nil)
        if let device {
            let cores = device.coreCount ?? engine.system.value?.gpuCoreCount
            details([Detail(String(localized: "GPU"),
                            ([device.name] + (cores.map { [String(localized: "\($0) cores")] } ?? []))
                                .joined(separator: " · "))])
        }
    }

    private func gpuReadings(_ device: GPUDevice?) -> [Stat] {
        var items: [Stat] = []
        if let usage = device?.utilization {
            items.append(Stat(formatter.percent(usage), String(localized: "Usage"), fraction: usage))
        }
        if let device, let used = device.vramUsedBytes {
            let total = device.vramTotalBytes.flatMap { $0 > 0 ? $0 : nil }
            items.append(Stat(formatter.memory(used),
                              total.map { String(localized: "\(device.memoryLabel) of \(formatter.memory($0))") } ?? device.memoryLabel,
                              fraction: total.map { Double(used) / Double($0) }))
        }
        if let celsius = engine.thermal.value?.gpuCelsius {
            items.append(temperature(celsius, String(localized: "Temperature")))
        }
        return items
    }

    /// How full the drive is, what is moving on and off it and who is moving it, any
    /// other drive attached, and the totals since boot.
    @ViewBuilder
    private func disk(_ disk: DiskSnapshot) -> some View {
        stats(space(disk))
        // In the card's colours for the two directions: blue read, red written.
        stats([Stat(formatter.diskRate(disk.readBytesPerSecond), String(localized: "Read"),
                    colors: [Color(nsColor: .systemBlue), Color(nsColor: .systemCyan)]),
               Stat(formatter.diskRate(disk.writeBytesPerSecond), String(localized: "Write"),
                    colors: [Color(nsColor: .systemRed), Color(nsColor: .systemOrange)])])
        processList(top(.disk, 4), title: String(localized: "Reading and writing now"))
        let others = disk.volumes.filter { !$0.isRoot }
        if !others.isEmpty {
            tile(title: others.count == 1 ? String(localized: "Other volume") : String(localized: "Other volumes")) {
                VStack(spacing: Design.Space.m) {
                    ForEach(others) { volumeRow($0) }
                }
            }
        }
        history()
        details([Detail(String(localized: "Read since boot"), formatter.storage(disk.totalReadBytes)),
                 Detail(String(localized: "Written since boot"), formatter.storage(disk.totalWriteBytes))])
    }

    /// Used and free the way the card counts them: what is available is free.
    private func space(_ disk: DiskSnapshot) -> [Stat] {
        var items: [Stat] = []
        if let root = disk.rootVolume, root.totalBytes > 0 {
            let used = root.totalBytes > root.availableBytes ? root.totalBytes - root.availableBytes : 0
            items.append(Stat(formatter.storage(used), String(localized: "Used"),
                              fraction: Double(used) / Double(root.totalBytes)))
            items.append(Stat(formatter.storage(root.availableBytes), String(localized: "Free")))
        }
        if let thermal = engine.thermal.value, let celsius = Self.hottest(thermal, .storage) {
            items.append(temperature(celsius, String(localized: "Temperature")))
        }
        return items
    }

    /// The charge and how long it will last, the battery's condition, what it is
    /// drawing, the other devices' batteries, and the small print about the pack.
    @ViewBuilder
    private func battery(_ power: PowerSnapshot) -> some View {
        stats(charge(power))
        stats(powerStats(power))
        if !power.accessories.isEmpty {
            tile(title: String(localized: "Devices")) {
                VStack(spacing: Design.Space.s) {
                    ForEach(power.accessories) { accessoryRow($0) }
                }
            }
        }
        history(available: power.hasBattery && power.percentage != nil)
        details(powerDetails(power))
    }

    private func charge(_ power: PowerSnapshot) -> [Stat] {
        guard power.hasBattery else { return [] }
        var items: [Stat] = []
        if let percentage = power.percentage {
            items.append(Stat(formatter.percentValue(percentage), String(localized: "Charge"), fraction: percentage / 100))
        }
        if power.isCharging, let time = power.timeToFull {
            items.append(Stat(formatter.duration(time), String(localized: "Until full")))
        } else if !power.isPluggedIn, let time = power.timeToEmpty {
            items.append(Stat(formatter.duration(time), String(localized: "Remaining")))
        } else if power.isFullyCharged {
            items.append(Stat(String(localized: "Charged"), String(localized: "Power"), size: 17))
        }
        if let health = power.healthPercent {
            items.append(Stat(formatter.percentValue(health), String(localized: "Health"), fraction: health / 100))
        }
        return items
    }

    private func powerStats(_ power: PowerSnapshot) -> [Stat] {
        guard power.hasBattery else { return [] }
        var items: [Stat] = []
        if let cycles = power.cycleCount {
            items.append(Stat(formatter.count(cycles), String(localized: "Cycles")))
        }
        if let watts = power.batteryWatts, abs(watts) >= 0.1 {
            items.append(Stat(formatter.watts(abs(watts)), power.isCharging ? String(localized: "Charging at") : String(localized: "Drawing")))
        }
        if let celsius = power.temperatureCelsius
            ?? engine.thermal.value.flatMap({ Self.hottest($0, .battery) }) {
            items.append(temperature(celsius, String(localized: "Temperature")))
        }
        return items
    }

    private func powerDetails(_ power: PowerSnapshot) -> [Detail] {
        var rows: [Detail] = []
        if power.hasBattery, let condition = power.condition {
            rows.append(Detail(String(localized: "Condition"), condition))
        }
        if power.hasBattery, let full = power.maxCapacitymAh, let design = power.designCapacitymAh, design > 0 {
            rows.append(Detail(String(localized: "Capacity"),
                               String(localized: "\("\(formatter.count(full)) mAh") of \("\(formatter.count(design)) mAh")")))
        }
        if let watts = power.adapterWatts {
            rows.append(Detail(String(localized: "Adapter"), "\(formatter.count(watts)) W"))
        } else if power.isPluggedIn, let name = power.adapterName {
            rows.append(Detail(String(localized: "Adapter"), name))
        }
        if power.isLowPowerMode {
            rows.append(Detail(String(localized: "Low Power Mode"), String(localized: "On")))
        }
        if power.isOptimizedChargingPaused {
            rows.append(Detail(String(localized: "Optimized charging"), String(localized: "On hold")))
        }
        return rows
    }

    /// The rates now, the link itself, how the day has gone, and the names and
    /// addresses, which are the rows people come here to copy.
    @ViewBuilder
    private func network(_ network: NetworkSnapshot) -> some View {
        // In the card's colours for the two directions: blue coming in, red going out.
        stats([Stat(formatter.networkRate(network.downloadBytesPerSecond), String(localized: "Download"),
                    colors: [Color(nsColor: .systemBlue), Color(nsColor: .systemCyan)]),
               Stat(formatter.networkRate(network.uploadBytesPerSecond), String(localized: "Upload"),
                    colors: [Color(nsColor: .systemRed), Color(nsColor: .systemOrange)])])
        stats(link(network.wifi))
        history()
        details(addresses(network))
    }

    private func link(_ wifi: WiFiInfo?) -> [Stat] {
        guard let wifi else { return [] }
        var link: [Stat] = []
        if let rssi = wifi.rssi {
            link.append(Stat("\(rssi) dBm", String(localized: "Signal"), fraction: wifi.signalQuality))
        }
        if let rate = wifi.transmitRateMbps {
            link.append(Stat("\(formatter.fixed(rate, decimals: 0)) Mbps", String(localized: "Link rate")))
        }
        if let channel = wifi.channel {
            link.append(Stat("\(channel)", wifi.band.map { String(localized: "Channel · \($0)") } ?? String(localized: "Channel")))
        }
        return link
    }

    private func addresses(_ network: NetworkSnapshot) -> [Detail] {
        var rows: [Detail] = []
        if let name = network.wifi?.ssid, !name.isEmpty {
            rows.append(Detail(String(localized: "Network"), name))
        }
        if let security = network.wifi?.security, !security.isEmpty {
            rows.append(Detail(String(localized: "Security"), security))
        }
        if let local = network.localIPv4 {
            rows.append(Detail(String(localized: "Local IP"), local))
        }
        if let publicIP = publicIP(network.publicIP) {
            rows.append(Detail(String(localized: "Public IP"), publicIP))
        }
        rows.append(Detail(String(localized: "Downloaded since boot"), formatter.storage(network.totalDownloadBytes)))
        rows.append(Detail(String(localized: "Uploaded since boot"), formatter.storage(network.totalUploadBytes)))
        return rows
    }

    /// What macOS makes of the heat, the fans that answer it, and the hottest sensor of
    /// every kind the Mac has.
    @ViewBuilder
    private func thermal(_ thermal: ThermalSnapshot) -> some View {
        tile {
            VStack(spacing: Design.Space.xs) {
                Text(BentoGrid.stateWord(thermal.pressure))
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(gradient(BentoGrid.stateColors(thermal.pressure)))
                Text(BentoGrid.stateLine(thermal.pressure))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Design.Palette.secondaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
        }
        // Fans are read out with where they sit between idle and flat out: a stopped fan
        // is normal on a Mac that is not working hard, and "0 RPM" says so.
        stats(thermal.fans.map {
            Stat(formatter.rpm($0.currentRPM), $0.name, fraction: $0.loadFraction,
                 colors: [Color(nsColor: .systemCyan), Color(nsColor: .systemBlue)])
        })
        let sensors = sensors(thermal)
        if !sensors.isEmpty {
            tile(title: String(localized: "All Sensors")) {
                VStack(spacing: Design.Space.s) {
                    ForEach(sensors, id: \.name) { sensorRow($0.name, $0.celsius) }
                }
            }
        }
        if let reason = thermal.sensorsUnavailableReason {
            tile { UnavailableNote(.unsupported(reason)).frame(maxWidth: .infinity, alignment: .leading) }
        }
        history(available: thermal.cpuCelsius != nil)
    }

    /// The hottest sensor of each kind, in the order the parts are met in the panel.
    private func sensors(_ thermal: ThermalSnapshot) -> [(name: String, celsius: Double)] {
        let kinds: [(SensorCategory, String)] = [
            (.cpu, String(localized: "CPU")), (.gpu, String(localized: "GPU")),
            (.memory, String(localized: "Memory")), (.storage, String(localized: "SSD")),
            (.battery, String(localized: "Battery")), (.ambient, String(localized: "Enclosure")),
            (.power, String(localized: "Power")),
        ]
        return kinds.compactMap { kind, name in
            Self.hottest(thermal, kind).map { (name, $0) }
        }
    }

    private func sensorRow(_ name: String, _ celsius: Double) -> some View {
        HStack(spacing: Design.Space.m) {
            Text(name)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Design.Palette.primaryText)
                .frame(width: 70, alignment: .leading)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Design.Palette.track)
                    // The card's scale: 30°C empty, 100°C full.
                    Capsule().fill(gradient(Self.heat))
                        .frame(width: geometry.size.width * min(max((celsius - 30) / 70, 0.02), 1))
                }
            }
            .frame(height: 5)
            Text(formatter.temperature(celsius))
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(gradient(Self.heat))
                .frame(width: 46, alignment: .trailing)
        }
        .frame(height: 16)
        .accessibilityElement(children: .combine)
    }

    /// Exactly which Mac this is, and everything that identifies it.
    @ViewBuilder
    private func system(_ system: SystemInfoSnapshot) -> some View {
        let model = BentoGrid.model(system)
        tile {
            VStack(spacing: Design.Space.xs) {
                Text(model.name)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(Design.Palette.primaryText)
                if !model.detail.isEmpty {
                    Text(model.detail)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Design.Palette.secondaryText)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity)
        }
        details(identity(system))
    }

    private func identity(_ system: SystemInfoSnapshot) -> [Detail] {
        var cores = [String(localized: "\(system.physicalCores) cores")]
        if system.performanceCores > 0, system.efficiencyCores > 0 {
            cores += [String(localized: "\(system.performanceCores) P-cores"), String(localized: "\(system.efficiencyCores) E-cores")]
        }
        var rows = [Detail(String(localized: "Chip"), system.chipName),
                    Detail(String(localized: "CPU"), cores.joined(separator: " · "))]
        if let gpu = system.gpuCoreCount, gpu > 0 {
            rows.append(Detail(String(localized: "GPU"), String(localized: "\(gpu) cores")))
        }
        rows.append(Detail(String(localized: "Memory"), BentoGrid.marketingCapacity(system.totalMemoryBytes)))
        rows.append(Detail(system.osName, "\(system.osVersion) (\(system.osBuild))"))
        if !system.computerName.isEmpty {
            rows.append(Detail(String(localized: "Computer name"), system.computerName))
        }
        rows.append(Detail(String(localized: "Host name"), system.hostName))
        rows.append(Detail(String(localized: "Uptime"), formatter.uptime(system.uptime)))
        return rows.filter { !$0.value.isEmpty }
    }

    // MARK: Processes

    /// The heaviest users of one resource, heaviest first, each with the figure it is
    /// ranked by. What rounds to nothing is left out, so a quiet GPU or drive lists
    /// fewer, or none.
    private func top(_ resource: PanelModule, _ count: Int) -> [(ProcessRow, String)] {
        guard let list = engine.processes.value ?? engine.lastKnown.processes.value else { return [] }
        switch resource {
        case .cpu:
            return list.processes.sorted { $0.cpuPercent > $1.cpuPercent }.prefix(count)
                .map { ($0, formatter.unclampedPercent($0.cpuPercent, decimals: 0)) }
        case .memory:
            return list.processes.sorted { $0.memoryBytes > $1.memoryBytes }.prefix(count)
                .map { ($0, formatter.memory($0.memoryBytes)) }
        case .gpu:
            return list.gpuProcesses.filter { ($0.gpuPercent ?? 0) >= 0.5 }.prefix(count)
                .map { ($0, formatter.percentValue($0.gpuPercent ?? 0)) }
        case .disk:
            let rated = list.processes.map { process -> (ProcessRow, Double) in
                (process, (process.diskReadBytesPerSecond ?? 0) + (process.diskWriteBytesPerSecond ?? 0))
            }
            return rated.filter { $0.1 >= 1 }.sorted { $0.1 > $1.1 }.prefix(count)
                .map { ($0.0, formatter.diskRate($0.1)) }
        default:
            return []
        }
    }

    /// A list of processes under its heading, and nothing at all where there are none:
    /// an empty box saying so told the reader less than its absence.
    @ViewBuilder
    private func processList(_ rows: [(ProcessRow, String)],
                             title: String = String(localized: "Top Processes")) -> some View {
        if !rows.isEmpty {
            tile(title: title) { processRows(rows) }
        }
    }

    // MARK: Pieces

    /// One reading for a tile: a big value over a caption, with a slim bar under the
    /// value when it has a range to sit in.
    private struct Stat {
        var value: String
        var caption: String
        var fraction: Double?
        var colors: [Color]?
        var size: CGFloat
        /// A temperature, drawn with a thermometer beside the value.
        var celsius: Double?

        init(_ value: String, _ caption: String, fraction: Double? = nil,
             colors: [Color]? = nil, size: CGFloat = 20, celsius: Double? = nil) {
            self.value = value
            self.caption = caption
            self.fraction = fraction
            self.colors = colors
            self.size = size
            self.celsius = celsius
        }
    }

    /// A temperature as a thermometer and its reading, red as the card's thermometer is.
    private func temperature(_ celsius: Double, _ caption: String) -> Stat {
        Stat(formatter.temperature(celsius), caption, colors: Self.heat, celsius: celsius)
    }

    /// Readings as tiles, three across, or two across for two or four of them.
    @ViewBuilder
    private func stats(_ items: [Stat]) -> some View {
        let columns = items.count == 2 || items.count == 4 ? 2 : 3
        let rows = stride(from: 0, to: items.count, by: columns).map {
            Array(items[$0..<min($0 + columns, items.count)])
        }
        ForEach(rows.indices, id: \.self) { row in
            HStack(spacing: Self.gap) {
                ForEach(rows[row].indices, id: \.self) { index in
                    statTile(rows[row][index])
                }
            }
        }
    }

    private func statTile(_ stat: Stat) -> some View {
        let colors = stat.colors ?? palette
        return HStack(spacing: Design.Space.m) {
            if let celsius = stat.celsius {
                // The card's scale: 30°C empty, 100°C full.
                ThermometerGraphic(fraction: min(max((celsius - 30) / 70, 0), 1),
                                   colors: colors, scale: 0.5)
                    .frame(width: 14, height: 50)
                    .padding(.trailing, Design.Space.xxs)
            }
            reading(stat, colors: colors)
        }
        .padding(.horizontal, Design.Space.m)
        .frame(maxWidth: .infinity)
        .frame(height: 68)
        .background(surface)
        .accessibilityElement(children: .combine)
    }

    private func reading(_ stat: Stat, colors: [Color]) -> some View {
        VStack(spacing: Design.Space.xs) {
            Text(stat.value)
                .font(.system(size: stat.size, weight: .bold).monospacedDigit())
                .foregroundStyle(gradient(colors))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .contentTransition(.numericText())
            if let fraction = stat.fraction {
                ZStack(alignment: .leading) {
                    Capsule().fill(Design.Palette.track)
                    Capsule().fill(gradient(colors))
                        .frame(width: 56 * min(max(fraction, 0), 1))
                }
                .frame(width: 56, height: 4)
            }
            Text(stat.caption)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Design.Palette.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    /// A tile for anything that is not one reading, under its heading where it has one.
    private func tile<Content: View>(title: String? = nil,
                                     @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Design.Space.m) {
            if let title {
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Design.Palette.secondaryText)
                    .lineLimit(1)
            }
            content()
        }
        .padding(Design.Space.l)
        .frame(maxWidth: .infinity)
        .background(surface)
    }

    /// The small print: a name and what it is, row after row. Clicking a row copies
    /// what it says, which is what an address or a build number is usually wanted for.
    private struct Detail {
        var label: String
        var value: String

        init(_ label: String, _ value: String) {
            self.label = label
            self.value = value
        }
    }

    @ViewBuilder
    private func details(_ rows: [Detail]) -> some View {
        if !rows.isEmpty {
            VStack(spacing: 0) {
                ForEach(rows.indices, id: \.self) { index in
                    DetailRow(label: rows[index].label, value: rows[index].value)
                }
            }
            .padding(.vertical, Design.Space.s)
            .frame(maxWidth: .infinity)
            .background(surface)
        }
    }

    private var surface: some View {
        RoundedRectangle(cornerRadius: Design.Radius.tile, style: .continuous).fill(BentoGrid.surface)
    }

    /// The module's history in its own colour, where it has one.
    @ViewBuilder
    private func history(available: Bool = true) -> some View {
        if available, let series = module.historySeries {
            tile {
                HistoryChart(series,
                             history: engine.history,
                             day: engine.dayHistory,
                             tint: palette[0],
                             band: palette[0].opacity(0.14),
                             range: $historyRange)
            }
        }
    }

    /// A spinner while the module waits for its first reading, the reason when it has none.
    @ViewBuilder
    private func section<Value: Sendable & Equatable, Content: View>(
        _ state: MetricState<Value>,
        @ViewBuilder _ content: (Value) -> Content
    ) -> some View {
        switch state {
        case .value(let value):
            content(value)
        case .failure(.pending):
            tile { ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 44) }
        case .failure(let failure):
            tile { UnavailableNote(failure).frame(maxWidth: .infinity, alignment: .leading) }
        }
    }

    /// "App 13 GB, Wired 4.0 GB…" as one bar across all of memory, the way Activity
    /// Monitor splits it, in steps of the card's colour. Cached files are the palest:
    /// macOS hands them back the moment anything asks, which is why the card counts them
    /// as free.
    private func composition(_ memory: MemorySnapshot) -> some View {
        let color = palette[0]
        let parts: [(name: String, bytes: UInt64, shade: Double)] = [
            (String(localized: "App"), memory.appBytes, 1), (String(localized: "Wired"), memory.wiredBytes, 0.7),
            (String(localized: "Compressed"), memory.compressedBytes, 0.45), (String(localized: "Cached"), memory.cachedBytes, 0.22),
        ]
        let total = Double(max(memory.totalBytes, 1))
        return VStack(spacing: Design.Space.m) {
            GeometryReader { geometry in
                HStack(spacing: 2) {
                    ForEach(parts, id: \.name) { part in
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(color.opacity(part.shade))
                            .frame(width: max(0, geometry.size.width * Double(part.bytes) / total - 2))
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(height: 14)
            .background(RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Design.Palette.track))
            Grid(horizontalSpacing: Design.Space.xl, verticalSpacing: Design.Space.xs) {
                ForEach([0, 2], id: \.self) { start in
                    GridRow {
                        ForEach(parts[start..<start + 2], id: \.name) { part in
                            HStack(spacing: Design.Space.s) {
                                Circle().fill(color.opacity(part.shade)).frame(width: 7, height: 7)
                                Text(part.name)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(Design.Palette.secondaryText)
                                Spacer(minLength: Design.Space.s)
                                Text(formatter.memory(part.bytes))
                                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(Design.Palette.primaryText)
                            }
                        }
                    }
                }
            }
        }
    }

    private func processRows(_ rows: [(ProcessRow, String)]) -> some View {
        VStack(spacing: 3) {
            ForEach(rows, id: \.0.pid) { process, value in
                HStack(spacing: Design.Space.s) {
                    ProcessIcon(process: process, size: 14)
                    Text(process.name)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Design.Palette.primaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: Design.Space.s)
                    Text(value)
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Design.Palette.secondaryText)
                }
                .frame(height: 16)
            }
        }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Design.Palette.tertiaryText)
            .frame(maxWidth: .infinity, minHeight: 16)
    }

    /// Another drive: its name, how full it is, and what is left of what.
    private func volumeRow(_ volume: VolumeInfo) -> some View {
        let used = volume.totalBytes > 0 ? 1 - Double(volume.availableBytes) / Double(volume.totalBytes) : 0
        return VStack(spacing: Design.Space.xs) {
            HStack(spacing: Design.Space.xs) {
                Text(volume.name)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Design.Palette.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if volume.isEjectable {
                    Image(systemName: "eject.fill")
                        .font(.system(size: 8))
                        .foregroundStyle(Design.Palette.tertiaryText)
                }
                Spacer(minLength: Design.Space.s)
                Text("\(formatter.storage(volume.availableBytes)) free of \(formatter.storage(volume.totalBytes))")
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Design.Palette.secondaryText)
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Design.Palette.track)
                    Capsule().fill(gradient(palette)).frame(width: geometry.size.width * used)
                }
            }
            .frame(height: 5)
        }
        .accessibilityElement(children: .combine)
    }

    private func accessoryRow(_ accessory: AccessoryBattery) -> some View {
        HStack(spacing: Design.Space.m) {
            BatteryGraphic(fraction: accessory.percent / 100, isCharging: accessory.isCharging,
                           charge: palette[0], scale: 0.32)
                .frame(width: 28, height: 13)
            Text(accessory.name)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Design.Palette.primaryText)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: Design.Space.s)
            Text(accessoryValue(accessory))
                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(Design.Palette.secondaryText)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    /// "64%", or for earbuds each part in turn, "L 64%  R 71%  Case 90%": one flat bud
    /// is the one that gets swapped into the case.
    private func accessoryValue(_ accessory: AccessoryBattery) -> String {
        guard !accessory.parts.isEmpty else { return formatter.percentValue(accessory.percent) }
        return accessory.parts.map { part in
            let label = switch part.name.lowercased() {
            case "left": "L"
            case "right": "R"
            default: part.name
            }
            return "\(label) \(formatter.percentValue(part.percent))"
        }.joined(separator: "  ")
    }

    /// The address, a lookup in flight, or nothing at all while the lookup is switched off.
    private func publicIP(_ state: MetricState<String>) -> String? {
        switch state {
        case .value(let address): return address
        case .failure(.unsupported): return nil
        case .failure(.pending): return String(localized: "Looking up…")
        case .failure: return MetricFormatter.unavailable
        }
    }

    /// The hottest sensor of a kind, or nil when there is none. With `ifMoreThanOne`, nil
    /// as well when there is only one: then the hottest is the average already shown.
    private static func hottest(_ thermal: ThermalSnapshot, _ category: SensorCategory,
                                ifMoreThanOne: Bool = false) -> Double? {
        let readings = thermal.sensors.filter { $0.category == category }.map(\.celsius)
        guard readings.count > (ifMoreThanOne ? 1 : 0) else { return nil }
        return readings.max()
    }

    private static let heat = [Color(nsColor: .systemRed), Color(nsColor: .systemOrange)]

    private func gradient(_ colors: [Color]) -> LinearGradient {
        LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// A control in the detail's header: a word with a mark after it, or a mark alone, on a
/// pill that lightens under the pointer.
private struct HeaderButton: View {
    let title: String?
    let symbol: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Design.Space.xs) {
                if let title {
                    Text(title)
                        .font(.system(size: 10.5, weight: .semibold))
                        .lineLimit(1)
                }
                Image(systemName: symbol)
                    .font(.system(size: 8.5, weight: .bold))
            }
            .foregroundStyle(isHovering ? Design.Palette.primaryText : Design.Palette.secondaryText)
            .padding(.horizontal, title == nil ? 0 : Design.Space.m)
            .frame(minWidth: 20, minHeight: 20)
            .background(Capsule().fill(Color.white.opacity(isHovering ? 0.16 : 0.09)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(Design.Motion.respectingAccessibility(Design.Motion.hover)) { isHovering = hovering }
        }
    }
}

/// One row of the small print. Clicking it copies what it says, and says so for a moment.
private struct DetailRow: View {
    let label: String
    let value: String

    @State private var isHovering = false
    @State private var copied = false

    var body: some View {
        Button(action: copy) {
            HStack(spacing: Design.Space.m) {
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Design.Palette.secondaryText)
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: Design.Space.s)
                if copied {
                    Label("Copied", systemImage: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Design.Palette.secondaryText)
                } else {
                    Text(value)
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Design.Palette.primaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(.horizontal, Design.Space.l)
            .frame(height: 24)
            .background(Color.white.opacity(isHovering ? 0.06 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(value)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(label): \(value)"))
        .accessibilityHint("Copies it")
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        copied = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.2))
            copied = false
        }
    }
}
