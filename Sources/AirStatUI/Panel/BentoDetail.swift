import SwiftUI
import AppKit
import AirStatKit

/// What clicking a bento card opens beside the panel: what there is to know about that
/// part of the Mac, and what can be done about it.
///
/// The card answers "how is it now". The detail does not say that again: it says what
/// the card has no room for and someone who uses a Mac, but does not build them, can
/// act on. How hot the part is, which apps are responsible, with a way to quit them,
/// and how it has gone over the last hour or day. A figure that needs explaining is
/// explained or left out.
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
    /// For a picture: the apps to list as using the network, in place of reading them
    /// from this Mac, as the engine's fixture stands in for its readings.
    var networkApps: [NetworkAppMonitor.Usage]? = nil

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
            if let note {
                Text(note)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Design.Palette.secondaryText)
            }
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

    /// The one fact about the part that belongs beside its name.
    private var note: String? {
        guard module == .gpu,
              let cores = engine.gpu.value?.primary?.coreCount ?? engine.system.value?.gpuCoreCount else { return nil }
        return String(localized: "\(cores) cores")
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
    }

    /// How hot it is running, what is keeping it busy, and how busy it has been. Not
    /// the load itself, which the card is already showing core by core.
    @ViewBuilder
    private func cpu(_ cpu: CPUSnapshot) -> some View {
        stats(cpuTemperatures())
        processList(top(.cpu, 6))
        history(String(localized: "CPU usage"))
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

    /// How much is in use, whether that is a problem and how much has spilled to the
    /// disk, one under the other, then which apps hold the most, which is the part that
    /// can be acted on: quitting one gives its memory back.
    @ViewBuilder
    private func memory(_ memory: MemorySnapshot) -> some View {
        tile {
            VStack(spacing: Design.Space.s) {
                meter(String(localized: "Memory"),
                      String(localized: "\(formatter.memory(memory.usedBytes)) of \(BentoGrid.marketingCapacity(memory.totalBytes))"),
                      fraction: memory.usedFraction, colors: palette)
                meter(String(localized: "Pressure"), memory.memoryPressure.label,
                      fraction: memory.pressureFraction, colors: BentoGrid.pressureColors(memory.memoryPressure))
                meter(String(localized: "Swap"), formatter.memory(memory.swapUsedBytes),
                      fraction: memory.swapTotalBytes > 0 ? Double(memory.swapUsedBytes) / Double(memory.swapTotalBytes) : 0,
                      colors: palette)
            }
        }
        processList(top(.memory, 6))
        history(String(localized: "Memory used"))
    }

    /// The GPU's memory and what that figure is a share of, how hot it runs, and what
    /// is using it. Its load is on the card.
    @ViewBuilder
    private func gpu(_ gpu: GPUSnapshot) -> some View {
        let device = gpu.primary
        stats(gpuReadings(device))
        if let device, device.hasUnifiedMemory, let budget = device.vramTotalBytes, budget > 0,
           let installed = engine.system.value?.totalMemoryBytes, installed > 0 {
            footnote(String(localized: "The GPU shares the Mac's \(BentoGrid.marketingCapacity(installed)) of memory and can use up to \(formatter.memory(budget)) of it."))
        }
        processList(top(.gpu, 6))
        history(String(localized: "GPU usage"), available: device?.utilization != nil)
    }

    private func gpuReadings(_ device: GPUDevice?) -> [Stat] {
        var items: [Stat] = []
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

    /// How full the drive is, how hot, which apps have been reading and writing it over
    /// the last hour, any other drive attached, and how busy it has been.
    @ViewBuilder
    private func disk(_ disk: DiskSnapshot) -> some View {
        if let root = disk.rootVolume, root.totalBytes > 0 {
            tile { space(root) }
        }
        HStack(spacing: Self.gap) {
            if let thermal = engine.thermal.value, let celsius = Self.hottest(thermal, .storage) {
                statTile(temperature(celsius, String(localized: "Temperature")))
            }
            rates(disk)
        }
        let usage = engine.diskUsage
        if usage.span >= 60, !usage.apps.isEmpty {
            tile(title: usage.span >= DiskUsageReport.window - 30
                 ? String(localized: "Most disk use in the last hour")
                 : String(localized: "Most disk use in the last \(Int(usage.span / 60)) min")) {
                VStack(spacing: 3) {
                    ForEach(usage.apps.prefix(5)) { app in
                        DetailProcessRow(process: ProcessRow(pid: 0, name: app.name, executablePath: app.path)) {
                            amount("arrow.down", app.readBytes, BentoGrid.downColors[0])
                            amount("arrow.up", app.writtenBytes, BentoGrid.upColors[0])
                        }
                    }
                }
            }
        }
        let others = disk.volumes.filter { !$0.isRoot }
        if !others.isEmpty {
            tile(title: others.count == 1 ? String(localized: "Other volume") : String(localized: "Other volumes")) {
                VStack(spacing: Design.Space.m) {
                    ForEach(others) { volumeRow($0) }
                }
            }
        }
        history(String(localized: "Reading and writing"))
    }

    /// Used and free as the two ends of one bar, counted the way the card counts them:
    /// what is available is free.
    private func space(_ root: VolumeInfo) -> some View {
        let used = root.totalBytes > root.availableBytes ? root.totalBytes - root.availableBytes : 0
        return VStack(spacing: Design.Space.s) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(formatter.storage(used)) used")
                    .font(.system(size: 17, weight: .bold).monospacedDigit())
                    .foregroundStyle(gradient(palette))
                Spacer(minLength: Design.Space.s)
                Text("\(formatter.storage(root.availableBytes)) free")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Design.Palette.secondaryText)
            }
            .lineLimit(1)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Design.Palette.track)
                    Capsule().fill(gradient(palette))
                        .frame(width: geometry.size.width * Double(used) / Double(root.totalBytes))
                }
            }
            .frame(height: 6)
        }
        .accessibilityElement(children: .combine)
    }

    /// What is being read and written this moment, small: it matters less than who has
    /// been doing it. Blue read, red written, as on the card.
    private func rates(_ disk: DiskSnapshot) -> some View {
        VStack(alignment: .leading, spacing: Design.Space.s) {
            rate("arrow.down", String(localized: "Read"), disk.readBytesPerSecond, BentoGrid.downColors)
            rate("arrow.up", String(localized: "Write"), disk.writeBytesPerSecond, BentoGrid.upColors)
        }
        .padding(.horizontal, Design.Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 68)
        .background(surface)
    }

    private func rate(_ symbol: String, _ name: String, _ bytesPerSecond: Double, _ colors: [Color]) -> some View {
        HStack(spacing: Design.Space.s) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(gradient(colors))
            Text(name)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Design.Palette.secondaryText)
            Spacer(minLength: Design.Space.s)
            Text(formatter.diskRate(bytesPerSecond))
                .font(.system(size: 12, weight: .bold).monospacedDigit())
                .foregroundStyle(gradient(colors))
                .contentTransition(.numericText())
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    private func amount(_ symbol: String, _ bytes: UInt64, _ color: Color) -> some View {
        HStack(spacing: 2) {
            Image(systemName: symbol).font(.system(size: 8, weight: .bold))
            Text(formatter.storage(bytes))
                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                .lineLimit(1)
        }
        .foregroundStyle(color)
        .frame(width: 66, alignment: .trailing)
        .opacity(bytes > 0 ? 1 : 0.35)
    }

    /// The charge and how long it will last, the battery's condition, where the power
    /// is going this moment, the other devices' batteries, and how the charge has gone.
    @ViewBuilder
    private func battery(_ power: PowerSnapshot) -> some View {
        stats(charge(power))
        stats(wear(power))
        if power.hasBattery {
            tile(title: String(localized: "Power right now")) {
                PowerFlow(power: power, formatter: formatter, colors: palette)
            }
        }
        if !power.accessories.isEmpty {
            tile(title: String(localized: "Devices")) {
                VStack(spacing: Design.Space.s) {
                    ForEach(power.accessories) { accessoryRow($0) }
                }
            }
        }
        history(String(localized: "Charge"), available: power.hasBattery && power.percentage != nil)
        details(powerDetails(power))
    }

    private func charge(_ power: PowerSnapshot) -> [Stat] {
        guard power.hasBattery else { return [] }
        var items: [Stat] = []
        if let percentage = power.percentage {
            items.append(Stat(formatter.percentValue(percentage), String(localized: "Charge"),
                              graphic: .battery(fraction: percentage / 100, isCharging: power.isCharging)))
        }
        if power.isCharging, let time = power.timeToFull {
            items.append(Stat(formatter.duration(time), String(localized: "Until full")))
        } else if !power.isPluggedIn, let time = power.timeToEmpty {
            items.append(Stat(formatter.duration(time), String(localized: "Remaining")))
        }
        if let health = power.healthPercent {
            items.append(Stat(formatter.percentValue(health), String(localized: "Health"), fraction: health / 100))
        }
        return items
    }

    private func wear(_ power: PowerSnapshot) -> [Stat] {
        guard power.hasBattery else { return [] }
        var items: [Stat] = []
        if let cycles = power.cycleCount {
            items.append(Stat(formatter.count(cycles), String(localized: "Cycles")))
        }
        if let celsius = power.temperatureCelsius
            ?? engine.thermal.value.flatMap({ Self.hottest($0, .battery) }) {
            items.append(temperature(celsius, String(localized: "Temperature")))
        }
        return items
    }

    /// Only what is out of the ordinary: a battery that wants service, a mode that
    /// changes how the Mac behaves.
    private func powerDetails(_ power: PowerSnapshot) -> [Detail] {
        var rows: [Detail] = []
        if power.hasBattery, let condition = power.condition {
            rows.append(Detail(String(localized: "Condition"), condition))
        }
        if !power.hasBattery, let watts = power.adapterWatts {
            rows.append(Detail(String(localized: "Adapter"), "\(formatter.count(watts)) W"))
        }
        if power.isLowPowerMode {
            rows.append(Detail(String(localized: "Low Power Mode"), String(localized: "On")))
        }
        if power.isOptimizedChargingPaused {
            rows.append(Detail(String(localized: "Optimized charging"), String(localized: "On hold")))
        }
        return rows
    }

    /// The rates now, how good the connection to the router is, which apps are using it,
    /// how it has gone, and the names and addresses, which are the rows people come
    /// here to copy.
    @ViewBuilder
    private func network(_ network: NetworkSnapshot) -> some View {
        // In the card's colours for the two directions: blue coming in, red going out.
        stats([Stat(formatter.networkRate(network.downloadBytesPerSecond), String(localized: "Download"),
                    colors: BentoGrid.downColors),
               Stat(formatter.networkRate(network.uploadBytesPerSecond), String(localized: "Upload"),
                    colors: BentoGrid.upColors)])
        stats(link(network.wifi))
        if !Capabilities.isSandboxed {
            tile(title: String(localized: "Using the network now")) {
                if let networkApps {
                    NetworkAppRows(apps: networkApps, formatter: formatter)
                } else {
                    NetworkApps(formatter: formatter)
                }
            }
        }
        history(String(localized: "Download and upload"))
        details(addresses(network))
    }

    /// The connection to the router in terms that say whether it is any good: the
    /// signal as a word and a fan of arcs, the speed the two have agreed, and the band.
    private func link(_ wifi: WiFiInfo?) -> [Stat] {
        guard let wifi else { return [] }
        var link: [Stat] = []
        if let rssi = wifi.rssi, let quality = wifi.signalQuality {
            link.append(Stat(SignalArcs.word(rssi: rssi), String(localized: "Signal · \(rssi) dBm"),
                             size: 14, graphic: .signal(quality: quality)))
        }
        if let rate = wifi.transmitRateMbps {
            link.append(Stat("\(formatter.fixed(rate, decimals: 0)) Mbps", String(localized: "Speed to router")))
        }
        if let band = wifi.band {
            link.append(Stat(band, Self.bandCaption(band)))
        }
        return link
    }

    /// What the band means for the connection: the higher ones are faster and reach
    /// less far.
    private static func bandCaption(_ band: String) -> String {
        if band.hasPrefix("2") { return String(localized: "Slower, reaches far") }
        if band.hasPrefix("6") { return String(localized: "Fastest band") }
        return String(localized: "Fast band")
    }

    private func addresses(_ network: NetworkSnapshot) -> [Detail] {
        var rows: [Detail] = []
        if let name = network.wifi?.ssid, !name.isEmpty {
            rows.append(Detail(String(localized: "Network"), name))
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
        // Each fan as the panel reads it, a share of its top speed, over what that
        // speed is.
        stats(thermal.fans.map { fan in
            Stat(fan.currentRPM < 1 ? String(localized: "Off") : formatter.percent(fan.speedFraction),
                 formatter.rpm(fan.currentRPM), colors: BentoGrid.fanColors)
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
        history(String(localized: "CPU temperature"), available: thermal.cpuCelsius != nil)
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
        var graphic: Graphic?

        init(_ value: String, _ caption: String, fraction: Double? = nil,
             colors: [Color]? = nil, size: CGFloat = 20, graphic: Graphic? = nil) {
            self.value = value
            self.caption = caption
            self.fraction = fraction
            self.colors = colors
            self.size = size
            self.graphic = graphic
        }
    }

    /// The drawing a reading comes with, where a drawing says it better than a bar: a
    /// temperature beside its thermometer, the Wi-Fi signal under its arcs, the charge
    /// over a battery.
    private enum Graphic {
        case thermometer(celsius: Double)
        case signal(quality: Double)
        case battery(fraction: Double, isCharging: Bool)
    }

    /// A temperature as a thermometer and its reading, red as the card's thermometer is.
    private func temperature(_ celsius: Double, _ caption: String) -> Stat {
        Stat(formatter.temperature(celsius), caption, colors: Self.heat, graphic: .thermometer(celsius: celsius))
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
            if case .thermometer(let celsius) = stat.graphic {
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
            if case .signal(let quality) = stat.graphic {
                SignalArcs(quality: quality, colors: colors).frame(width: 36, height: 22)
            }
            Text(stat.value)
                .font(.system(size: stat.size, weight: .bold).monospacedDigit())
                .foregroundStyle(gradient(colors))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .contentTransition(.numericText())
            if case .battery(let fraction, let isCharging) = stat.graphic {
                BatteryGraphic(fraction: fraction, isCharging: isCharging, charge: colors[0], scale: 0.32)
                    .frame(width: 28, height: 13)
            } else if let fraction = stat.fraction {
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

    /// The module's history in its own colour, under what it is a history of. Where it
    /// has two directions, in theirs, as on the card: blue for what comes in, red for
    /// what goes out.
    @ViewBuilder
    private func history(_ title: String, available: Bool = true) -> some View {
        if available, let series = module.historySeries {
            let tint = series.secondary == nil ? palette[0] : BentoGrid.downColors[0]
            tile(title: title) {
                HistoryChart(series,
                             history: engine.history,
                             day: engine.dayHistory,
                             tint: tint,
                             band: tint.opacity(0.14),
                             secondaryTint: BentoGrid.upColors[0],
                             range: $historyRange)
            }
        }
    }

    /// One line of a stacked reading: what it is, how far along its bar, and the figure.
    private func meter(_ name: String, _ value: String, fraction: Double, colors: [Color]) -> some View {
        HStack(spacing: Design.Space.m) {
            Text(name)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Design.Palette.secondaryText)
                .frame(width: 62, alignment: .leading)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Design.Palette.track)
                    Capsule().fill(gradient(colors))
                        .frame(width: geometry.size.width * min(max(fraction, 0), 1))
                }
            }
            .frame(height: 5)
            Text(value)
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(Design.Palette.primaryText)
                .frame(width: 102, alignment: .trailing)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(height: 18)
        .accessibilityElement(children: .combine)
    }

    /// A sentence under a tile, for the figure that needs one.
    private func footnote(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(Design.Palette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Design.Space.xs)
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

    private func processRows(_ rows: [(ProcessRow, String)]) -> some View {
        VStack(spacing: 3) {
            ForEach(rows, id: \.0.pid) { process, value in
                DetailProcessRow(process: process) {
                    Text(value)
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Design.Palette.secondaryText)
                        .frame(minWidth: 48, alignment: .trailing)
                }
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

    private static let heat = BentoGrid.heat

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
