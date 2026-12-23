import AppKit
import SwiftUI
import CoreBluetooth
import ServiceManagement
import UserNotifications

enum Severity: Int, Comparable {
    case good, fair, poor
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    var color: Color {
        switch self {
        case .good: return .green
        case .fair: return .orange
        case .poor: return .red
        }
    }
    var label: String {
        switch self {
        case .good: return "Good"
        case .fair: return "Fair"
        case .poor: return "Poor"
        }
    }
}

enum AlertBand: String, Codable {
    case normal, lowFair, lowPoor, highFair, highPoor

    var severity: Severity {
        switch self {
        case .normal: return .good
        case .lowFair, .highFair: return .fair
        case .lowPoor, .highPoor: return .poor
        }
    }

    var label: String {
        switch self {
        case .normal: return "Normal"
        case .lowFair: return "Low fair"
        case .lowPoor: return "Low poor"
        case .highFair: return "High fair"
        case .highPoor: return "High poor"
        }
    }
}

struct AlertPreferences: Codable, Equatable {
    var soundEnabled = true
    var soundName = "Glass"
    var soundVolume = 1.0
    var notificationsEnabled = true
    var pulseEnabled = true
    var historyEnabled = true

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        soundEnabled = try container.decode(Bool.self, forKey: .soundEnabled)
        soundName = try container.decode(String.self, forKey: .soundName)
        soundVolume = min(1, max(0, try container.decodeIfPresent(Double.self, forKey: .soundVolume) ?? 1))
        notificationsEnabled = try container.decode(Bool.self, forKey: .notificationsEnabled)
        pulseEnabled = try container.decode(Bool.self, forKey: .pulseEnabled)
        historyEnabled = try container.decode(Bool.self, forKey: .historyEnabled)
    }

    static let soundDirectory = URL(fileURLWithPath: "/System/Library/Sounds")
    static var soundNames: [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: soundDirectory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "aiff" }.map { $0.deletingPathExtension().lastPathComponent }.sorted()
    }
}

struct AlertEvent: Codable {
    let sensor: Sensor
    let band: AlertBand
    let value: Double

    var description: String {
        "\(sensor.label): \(sensor.format(value)) \(sensor.unit) · \(band.label)"
    }
}

struct AlertBatch: Codable {
    let time: Date
    let events: [AlertEvent]
}

enum Sensor: String, CaseIterable, Codable, Identifiable {
    case radon, radonLong, co2, voc, humidity, temperature, pressure
    var id: Self { self }
    var label: String {
        switch self {
        case .radon: return "Radon · 24h"
        case .radonLong: return "Radon · long-term"
        case .co2: return "CO₂"
        case .voc: return "VOC"
        case .humidity: return "Humidity"
        case .temperature: return "Temperature"
        case .pressure: return "Air pressure"
        }
    }
    var short: String {
        switch self {
        case .radon: return "Rn"
        case .radonLong: return "Rn LT"
        case .humidity: return "RH"
        case .temperature: return "Temp"
        case .pressure: return "hPa"
        default: return label
        }
    }
    var unit: String {
        switch self {
        case .radon, .radonLong: return "Bq/m³"
        case .co2: return "ppm"
        case .voc: return "ppb"
        case .humidity: return "%"
        case .temperature: return "°C"
        case .pressure: return "hPa"
        }
    }
    var icon: String {
        switch self {
        case .radon, .radonLong: return "atom"
        case .co2: return "carbon.dioxide.cloud"
        case .voc: return "aqi.medium"
        case .humidity: return "humidity"
        case .temperature: return "thermometer.medium"
        case .pressure: return "gauge.with.dots.needle.50percent"
        }
    }
    func format(_ value: Double) -> String {
        switch self {
        case .humidity, .temperature, .pressure: return String(format: "%.1f", value)
        default: return String(format: "%.0f", value)
        }
    }
}

struct Limits: Codable, Equatable {
    var enabled: Bool
    var lowPoor: Double?
    var lowFair: Double?
    var highFair: Double?
    var highPoor: Double?

    func band(_ value: Double) -> AlertBand {
        guard enabled else { return .normal }
        if let lowPoor, value < lowPoor { return .lowPoor }
        if let highPoor, value > highPoor { return .highPoor }
        if let lowFair, value < lowFair { return .lowFair }
        if let highFair, value >= highFair { return .highFair }
        return .normal
    }
    func severity(_ value: Double) -> Severity { band(value).severity }
    var valid: Bool {
        let values = [lowPoor, lowFair, highFair, highPoor].compactMap { $0 }
        return values.allSatisfy { $0.isFinite } && zip(values, values.dropFirst()).allSatisfy { $0 <= $1 }
    }
    static func defaults(_ sensor: Sensor) -> Self {
        switch sensor {
        case .radon: return .init(enabled: true, highFair: 100, highPoor: 150)
        case .radonLong: return .init(enabled: false, highFair: 100, highPoor: 150)
        case .co2: return .init(enabled: true, highFair: 800, highPoor: 1000)
        case .voc: return .init(enabled: true, highFair: 250, highPoor: 2000)
        case .humidity: return .init(enabled: true, lowPoor: 25, lowFair: 30, highFair: 60, highPoor: 70)
        case .temperature: return .init(enabled: false, lowFair: 18, highFair: 25)
        case .pressure: return .init(enabled: false)
        }
    }
}

func changedAlerts(values: [Sensor: Double], limits: [Sensor: Limits], bands: inout [Sensor: AlertBand]) -> [AlertEvent] {
    var events: [AlertEvent] = []
    for sensor in Sensor.allCases {
        guard let limit = limits[sensor], limit.enabled else {
            bands.removeValue(forKey: sensor)
            continue
        }
        guard let value = values[sensor] else { continue }
        let band = limit.band(value)
        if band != .normal && bands[sensor] != band {
            events.append(AlertEvent(sensor: sensor, band: band, value: value))
        }
        bands[sensor] = band
    }
    return events
}

struct Reading: Codable {
    var time: Date
    var values: [Sensor: Double]
    init?(data: Data) {
        let bytes = Array(data)
        guard bytes.count >= 20, bytes[0] == 1 else { return nil }
        func word(_ offset: Int) -> UInt16 {
            UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
        }
        time = Date()
        values = [:]
        if bytes[1] <= 200 { values[.humidity] = Double(bytes[1]) / 2 }
        for (sensor, offset) in [(Sensor.radon, 4), (.radonLong, 6)] {
            let raw = word(offset)
            if raw <= 16383 { values[sensor] = Double(raw) }
        }
        if word(8) != UInt16.max { values[.temperature] = Double(Int16(bitPattern: word(8))) / 100 }
        if word(10) != UInt16.max { values[.pressure] = Double(word(10)) / 50 }
        if word(12) != UInt16.max { values[.co2] = Double(word(12)) }
        if word(14) != UInt16.max { values[.voc] = Double(word(14)) }
    }
}

final class Monitor: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    @Published private(set) var reading: Reading?
    @Published private(set) var status = "Starting Bluetooth…"
    @Published private(set) var refreshing = false
    @Published var limits: [Sensor: Limits]
    @Published private(set) var lastError: String?
    @Published private(set) var alertPreferences = AlertPreferences()
    @Published private(set) var lastAlert: AlertBatch?
    var onUpdate: (() -> Void)?
    var onAlert: ((AlertBatch) -> Void)?
    var onAlertPreferencesChanged: (() -> Void)?
    var onPreviewPulse: (() -> Void)?
    private var alertBands: [Sensor: AlertBand] = [:]
    private var playingSound: NSSound?
    private var sleeping = false
    private var screenLocked = false

    private var isScreenLocked: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return screenLocked || (session?["CGSSessionScreenIsLocked"] as? Bool == true)
    }
    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var timer: Timer?
    private var timeout: Timer?
    @Published private(set) var serial: UInt32?
    private var discoveredSerial: UInt32?
    private let service = CBUUID(string: "B42E1C08-ADE7-11E4-89D3-123B93F75CBA")
    private let characteristic = CBUUID(string: "B42E2A68-ADE7-11E4-89D3-123B93F75CBA")
    private let defaults = UserDefaults.standard

    override init() {
        limits = Dictionary(uniqueKeysWithValues: Sensor.allCases.map { ($0, Limits.defaults($0)) })
        super.init()
        serial = defaults.string(forKey: "deviceSerial").flatMap(UInt32.init)
        if let data = defaults.data(forKey: "limits"), let saved = try? JSONDecoder().decode([Sensor: Limits].self, from: data) {
            limits.merge(saved) { _, saved in saved }
        }
        if let data = defaults.data(forKey: "reading") {
            reading = try? JSONDecoder().decode(Reading.self, from: data)
        }
        if let data = defaults.data(forKey: "alertPreferences"), let saved = try? JSONDecoder().decode(AlertPreferences.self, from: data) {
            alertPreferences = saved
        }
        if let data = defaults.data(forKey: "alertBands"), let saved = try? JSONDecoder().decode([Sensor: AlertBand].self, from: data) {
            alertBands = saved
        }
        if let data = defaults.data(forKey: "lastAlert") {
            lastAlert = try? JSONDecoder().decode(AlertBatch.self, from: data)
        }
        central = CBCentralManager(delegate: self, queue: .main)
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in self?.refresh() }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(sleep), name: NSWorkspace.willSleepNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(wake), name: NSWorkspace.didWakeNotification, object: nil)
        let center = DistributedNotificationCenter.default()
        center.addObserver(self, selector: #selector(screenDidLock), name: Notification.Name("com.apple.screenIsLocked"), object: nil, suspensionBehavior: .deliverImmediately)
        center.addObserver(self, selector: #selector(screenDidUnlock), name: Notification.Name("com.apple.screenIsUnlocked"), object: nil, suspensionBehavior: .deliverImmediately)
    }
    @objc private func sleep() {
        sleeping = true
        playingSound?.stop()
        if refreshing { finish(error: "Mac sleeping") }
    }
    @objc private func wake() {
        sleeping = false
        refresh()
    }

    @objc private func screenDidLock() {
        screenLocked = true
        playingSound?.stop()
    }

    @objc private func screenDidUnlock() {
        screenLocked = false
    }

    private func playSound(_ name: String, volume: Double) {
        guard !sleeping, !isScreenLocked, volume > 0, AlertPreferences.soundNames.contains(name) else { return }
        playingSound?.stop()
        let url = AlertPreferences.soundDirectory.appendingPathComponent(name).appendingPathExtension("aiff")
        playingSound = NSSound(contentsOf: url, byReference: true)
        playingSound?.volume = Float(min(1, max(0, volume)))
        playingSound?.play()
    }

    func previewAlert(_ preferences: AlertPreferences) {
        if preferences.soundEnabled { playSound(preferences.soundName, volume: preferences.soundVolume) }
        if preferences.pulseEnabled { onPreviewPulse?() }
    }

    func saveAlertPreferences(_ preferences: AlertPreferences) {
        alertPreferences = preferences
        if let data = try? JSONEncoder().encode(preferences) { defaults.set(data, forKey: "alertPreferences") }
        if !preferences.soundEnabled || preferences.soundVolume == 0 { playingSound?.stop() }
        else { playingSound?.volume = Float(preferences.soundVolume) }
        onAlertPreferencesChanged?()
    }

    private func evaluateAlerts(_ sample: Reading) {
        guard !sleeping else { return }
        let events = changedAlerts(values: sample.values, limits: limits, bands: &alertBands)
        saveAlertBands()
        guard !events.isEmpty else { return }
        let batch = AlertBatch(time: sample.time, events: events)
        lastAlert = batch
        if let data = try? JSONEncoder().encode(batch) { defaults.set(data, forKey: "lastAlert") }
        if alertPreferences.soundEnabled { playSound(alertPreferences.soundName, volume: alertPreferences.soundVolume) }
        onAlert?(batch)
    }

    private func saveAlertBands() {
        if let data = try? JSONEncoder().encode(alertBands) { defaults.set(data, forKey: "alertBands") }
    }

    var stale: Bool { reading.map { Date().timeIntervalSince($0.time) > 600 } ?? true }
    var alerts: [(Sensor, Double, Severity)] {
        Sensor.allCases.compactMap { sensor in
            guard let value = reading?.values[sensor], let limit = limits[sensor], limit.enabled else { return nil }
            let severity = limit.severity(value)
            return severity == .good ? nil : (sensor, value, severity)
        }.sorted { $0.2 > $1.2 }
    }
    func saveLimits(_ values: [Sensor: Limits]) {
        limits = values
        for sensor in Sensor.allCases where values[sensor]?.enabled != true {
            alertBands.removeValue(forKey: sensor)
        }
        saveAlertBands()
        if let data = try? JSONEncoder().encode(values) { defaults.set(data, forKey: "limits") }
        onUpdate?()
    }
    func selectDevice(_ selected: UInt32?) {
        guard selected != serial else { return }
        if refreshing { finish(error: nil) }
        serial = selected
        if let selected { defaults.set(String(selected), forKey: "deviceSerial") }
        else { defaults.removeObject(forKey: "deviceSerial") }
        reading = nil
        lastAlert = nil
        alertBands = [:]
        defaults.removeObject(forKey: "reading")
        defaults.removeObject(forKey: "lastAlert")
        saveAlertBands()
        refresh()
    }
    func refresh() {
        guard !sleeping, !refreshing else { return }
        guard central.state == .poweredOn else {
            status = bluetoothStatus(central.state)
            lastError = status
            onUpdate?()
            return
        }
        refreshing = true
        status = "Searching for Wave Plus…"
        lastError = nil
        onUpdate?()
        central.scanForPeripherals(withServices: [service], options: nil)
        timeout = Timer.scheduledTimer(withTimeInterval: 35, repeats: false) { [weak self] _ in
            self?.finish(error: "Monitor unavailable. Retrying in 5 minutes.")
        }
    }
    private func bluetoothStatus(_ state: CBManagerState) -> String {
        switch state {
        case .poweredOff: return "Bluetooth is off"
        case .unauthorized: return "Allow Bluetooth in System Settings"
        case .unsupported: return "Bluetooth LE unavailable"
        default: return "Waiting for Bluetooth…"
        }
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn { refresh() }
        else if refreshing { finish(error: bluetoothStatus(central.state)) }
        else { status = bluetoothStatus(central.state); lastError = status; onUpdate?() }
    }
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard refreshing, self.peripheral == nil,
              let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data,
              data.count >= 6 else { return }
        let bytes = Array(data)
        guard bytes[0] == 0x34, bytes[1] == 0x03 else { return }
        let advertisedSerial = UInt32(bytes[2]) | UInt32(bytes[3]) << 8 | UInt32(bytes[4]) << 16 | UInt32(bytes[5]) << 24
        // Wave Plus model 2930. Keep using the selected monitor after discovery.
        guard advertisedSerial / 1_000_000 == 2930, serial == nil || advertisedSerial == serial else { return }
        discoveredSerial = advertisedSerial
        central.stopScan()
        self.peripheral = peripheral
        peripheral.delegate = self
        status = "Connecting…"
        central.connect(peripheral)
    }
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard refreshing, self.peripheral === peripheral else { central.cancelPeripheralConnection(peripheral); return }
        status = "Reading sensors…"
        peripheral.discoverServices([service])
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard self.peripheral === peripheral else { return }
        finish(error: error?.localizedDescription ?? "Connection failed")
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard self.peripheral === peripheral, refreshing else { return }
        finish(error: error?.localizedDescription ?? "Monitor disconnected")
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard refreshing, self.peripheral === peripheral else { return }
        guard let service = peripheral.services?.first(where: { $0.uuid == self.service }), error == nil else {
            finish(error: error?.localizedDescription ?? "Sensor service missing")
            return
        }
        peripheral.discoverCharacteristics([characteristic], for: service)
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard refreshing, self.peripheral === peripheral else { return }
        guard let characteristic = service.characteristics?.first(where: { $0.uuid == self.characteristic }), error == nil else {
            finish(error: error?.localizedDescription ?? "Sensor characteristic missing")
            return
        }
        peripheral.readValue(for: characteristic)
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard refreshing, self.peripheral === peripheral, characteristic.uuid == self.characteristic else { return }
        guard error == nil, let data = characteristic.value, let sample = Reading(data: data) else {
            finish(error: error?.localizedDescription ?? "Unreadable sensor packet")
            return
        }
        if serial == nil, let discoveredSerial {
            serial = discoveredSerial
            defaults.set(String(discoveredSerial), forKey: "deviceSerial")
        }
        reading = sample
        if let encoded = try? JSONEncoder().encode(sample) { defaults.set(encoded, forKey: "reading") }
        finish(error: nil)
        evaluateAlerts(sample)
    }
    private func finish(error: String?) {
        timeout?.invalidate()
        timeout = nil
        central.stopScan()
        let connected = peripheral
        peripheral = nil
        if let connected { central.cancelPeripheralConnection(connected) }
        refreshing = false
        lastError = error
        status = error ?? "Updated via Bluetooth"
        onUpdate?()
        NSLog("Airthings Bar: %@", status)
    }
}

struct Dashboard: View {
    @ObservedObject var monitor: Monitor
    let settings: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Airthings Wave Plus").font(.headline)
                    Text(monitor.serial.map { String($0) } ?? "Detecting monitor…").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: { monitor.refresh() }) {
                    Image(systemName: "arrow.clockwise")
                }.buttonStyle(.borderless).disabled(monitor.refreshing).help("Refresh now")
                Button(action: settings) {
                    Image(systemName: "gearshape")
                }.buttonStyle(.borderless).help("Settings")
            }
            statusCard
            if monitor.alertPreferences.historyEnabled, let alert = monitor.lastAlert {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Last alert · " + alert.time.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption.weight(.semibold))
                    ForEach(alert.events, id: \.sensor) { event in
                        Text(event.description).font(.caption).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(spacing: 0) {
                ForEach(Sensor.allCases) { sensor in
                    row(sensor)
                    if sensor != .pressure { Divider().padding(.leading, 32) }
                }
            }
            HStack {
                Text(monitor.reading.map { "Read " + $0.time.formatted(date: .omitted, time: .shortened) } ?? "No readings yet")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text("Every 5 min").font(.caption).foregroundStyle(.secondary)
                Button("Quit") { NSApp.terminate(nil) }.buttonStyle(.borderless).font(.caption)
            }
        }.padding(17).frame(width: 355)
    }
    var statusCard: some View {
        let worst = monitor.alerts.first?.2 ?? .good
        let color: Color = monitor.reading == nil || monitor.lastError != nil ? .secondary : worst.color
        let title = monitor.reading == nil ? "Awaiting readings" : monitor.alerts.isEmpty ? "All monitored limits normal" : "\(monitor.alerts.count) sensor\(monitor.alerts.count == 1 ? "" : "s") above or outside limits"
        return HStack(spacing: 10) {
            Image(systemName: monitor.reading == nil ? "antenna.radiowaves.left.and.right" : monitor.alerts.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.title2).foregroundStyle(color)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(monitor.status).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if monitor.refreshing { ProgressView().controlSize(.small) }
        }.padding(11).background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
    }
    func row(_ sensor: Sensor) -> some View {
        let value = monitor.reading?.values[sensor]
        let limit = monitor.limits[sensor] ?? Limits.defaults(sensor)
        let severity = value.map { limit.severity($0) }
        return HStack(spacing: 9) {
            Image(systemName: sensor.icon).font(.system(size: 14)).foregroundStyle(.secondary).frame(width: 23)
            Text(sensor.label).font(.system(size: 13))
            Spacer()
            if let value {
                Text(sensor.format(value)).font(.system(size: 15, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(sensor.unit).font(.caption).foregroundStyle(.secondary).frame(width: 46, alignment: .leading)
            } else {
                Text("—").foregroundStyle(.secondary)
            }
            Circle().fill(limit.enabled && value != nil ? (severity ?? .good).color : Color.secondary.opacity(0.25))
                .frame(width: 8, height: 8)
                .help(limit.enabled ? severity?.label ?? "Unavailable" : "Alerts disabled")
        }.padding(.vertical, 8)
    }
}

struct LimitEditor: View {
    let sensor: Sensor
    @Binding var limit: Limits
    var body: some View {
        HStack(spacing: 8) {
            Toggle("", isOn: $limit.enabled).labelsHidden().toggleStyle(.checkbox).frame(width: 23)
            VStack(alignment: .leading, spacing: 2) {
                Text(sensor.label).font(.subheadline)
                Text(sensor.unit).font(.caption).foregroundStyle(.secondary)
            }.frame(width: 116, alignment: .leading)
            field($limit.lowPoor)
            field($limit.lowFair)
            field($limit.highFair)
            field($limit.highPoor)
        }
    }
    private func field(_ value: Binding<Double?>) -> some View {
        TextField("—", value: value, format: .number).textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.trailing).frame(width: 73)
            .disabled(!limit.enabled)
    }
}

struct Preferences: View {
    @ObservedObject var monitor: Monitor
    @State private var draft: [Sensor: Limits]
    @State private var alertDraft: AlertPreferences
    @State private var serialDraft: String
    private var validSerial: Bool {
        serialDraft.isEmpty || (UInt32(serialDraft).map { $0 / 1_000_000 == 2930 } ?? false)
    }
    @State private var loginStatus = SMAppService.mainApp.status
    @State private var loginError: String?
    let close: () -> Void
    init(monitor: Monitor, close: @escaping () -> Void) {
        self.monitor = monitor
        self.close = close
        _draft = State(initialValue: monitor.limits)
        _alertDraft = State(initialValue: monitor.alertPreferences)
        _serialDraft = State(initialValue: monitor.serial.map { String($0) } ?? "")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Wave Plus serial number").font(.subheadline)
                TextField("Auto-detect", text: $serialDraft).textFieldStyle(.roundedBorder)
            }
            if !validSerial { Text("Enter a 10-digit Wave Plus serial starting with 2930, or leave blank to auto-detect.").font(.caption).foregroundStyle(.red) }
            Text("Alert thresholds").font(.title2.weight(.semibold))
            Text("An enabled sensor appears in the menu bar when it reaches a fair or poor range. Leave a field blank for no limit in that direction.")
                .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Text("On").frame(width: 23)
                Text("Sensor").frame(width: 116, alignment: .leading)
                ForEach(["Low poor", "Low fair", "High fair", "High poor"], id: \.self) { title in
                    Text(title).frame(width: 73)
                }
            }.font(.caption.weight(.medium)).foregroundStyle(.secondary)
            VStack(spacing: 9) {
                ForEach(Sensor.allCases) { sensor in
                    LimitEditor(sensor: sensor, limit: Binding(
                        get: { draft[sensor] ?? Limits.defaults(sensor) },
                        set: { draft[sensor] = $0 }
                    ))
                }
            }
            if !draft.values.allSatisfy(\.valid) {
                Text("Limits must be in ascending order.").foregroundStyle(.red).font(.caption)
            }
            Divider()
            Text("Alert delivery").font(.headline)
            Toggle("Play an alert sound", isOn: $alertDraft.soundEnabled)
            HStack {
                Picker("Sound", selection: $alertDraft.soundName) {
                    ForEach(AlertPreferences.soundNames, id: \.self) { name in Text(name).tag(name) }
                }.disabled(!alertDraft.soundEnabled)
                Button("Preview") { monitor.previewAlert(alertDraft) }
                    .disabled(!alertDraft.soundEnabled && !alertDraft.pulseEnabled)
            }
            HStack {
                Slider(value: $alertDraft.soundVolume, in: 0...1, step: 0.05) {
                    Text("Volume")
                }
                Text(alertDraft.soundVolume, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit().frame(width: 45, alignment: .trailing)
            }.disabled(!alertDraft.soundEnabled)
            HStack {
                Toggle("Show macOS notification", isOn: $alertDraft.notificationsEnabled)
                Spacer()
                Link("Notification settings", destination: URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                    .font(.caption)
            }
            Toggle("Pulse menu bar icon", isOn: $alertDraft.pulseEnabled)
            Toggle("Show last alert in dashboard", isOn: $alertDraft.historyEnabled)
            Text("Alerts fire once per sensor when its fair or poor range changes. A normal reading resets the alert.")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            Toggle("Open at login", isOn: Binding(get: { loginStatus == .enabled }, set: { enabled in
                do {
                    if enabled { try SMAppService.mainApp.register() }
                    else { try SMAppService.mainApp.unregister() }
                    loginError = nil
                } catch { loginError = error.localizedDescription }
                loginStatus = SMAppService.mainApp.status
            }))
            if loginStatus == .requiresApproval { Text("Enable Airthings Bar in System Settings → Login Items.").font(.caption).foregroundStyle(.secondary) }
            if let loginError { Text(loginError).font(.caption).foregroundStyle(.red) }
            HStack {
                Link("Airthings threshold guidance", destination: URL(string: "https://www.airthings.com/manuals/wave-plus")!)
                    .font(.caption)
                Spacer()
                Button("Reset defaults") {
                    draft = Dictionary(uniqueKeysWithValues: Sensor.allCases.map { ($0, Limits.defaults($0)) })
                    alertDraft = AlertPreferences()
                }
                Button("Cancel", action: close)
                Button("Save") { monitor.saveAlertPreferences(alertDraft); monitor.saveLimits(draft); monitor.selectDevice(UInt32(serialDraft)); close() }
                    .keyboardShortcut(.defaultAction).disabled(!draft.values.allSatisfy(\.valid) || !validSerial)
            }
        }.padding(22).frame(width: 525)
    }
}

struct MenuContent: View {
    @ObservedObject var monitor: Monitor
    @State private var showingSettings = false

    var body: some View {
        if showingSettings {
            Preferences(monitor: monitor, close: { showingSettings = false })
        } else {
            Dashboard(monitor: monitor, settings: { showingSettings = true })
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private var monitor: Monitor!
    private var item: NSStatusItem!
    private let popover = NSPopover()
    private var compactStatus = false
    private var layoutCheck: Timer?
    private var pulseTimer: Timer?
    private var pulseCount = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        monitor = Monitor()
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = "AirthingsBar"
        item.isVisible = true
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        item.button?.sendAction(on: [.leftMouseDown])
        popover.behavior = .transient
        UNUserNotificationCenter.current().delegate = self
        monitor.onUpdate = { [weak self] in self?.updateStatus() }
        monitor.onAlert = { [weak self] batch in self?.deliverAlert(batch) }
        monitor.onAlertPreferencesChanged = { [weak self] in self?.updateAlertDelivery() }
        monitor.onPreviewPulse = { [weak self] in self?.startPulse() }
        updateAlertDelivery()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(willSleep(_:)), name: NSWorkspace.willSleepNotification, object: nil)
        updateStatus()
        layoutCheck = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.checkStatusPlacement() }
    }
    private func updateAlertDelivery() {
        if monitor.alertPreferences.notificationsEnabled {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, error in
                if let error { NSLog("Airthings notification authorization: %@", error.localizedDescription) }
            }
        }
        if !monitor.alertPreferences.pulseEnabled { stopPulse() }
    }

    private func deliverAlert(_ batch: AlertBatch) {
        if monitor.alertPreferences.notificationsEnabled {
            let content = UNMutableNotificationContent()
            content.title = batch.events.count == 1 ? "Airthings · \(batch.events[0].sensor.label)" : "Airthings · \(batch.events.count) sensor alerts"
            content.body = batch.events.map(\.description).joined(separator: "\n") + "\nOpen Airthings in the menu bar for details."
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request) { error in
                if let error { NSLog("Airthings notification: %@", error.localizedDescription) }
            }
        }
        if monitor.alertPreferences.pulseEnabled { startPulse() }
    }

    private func startPulse() {
        stopPulse()
        pulseCount = 16
        item.button?.alphaValue = 0.4
        let timer = Timer(timeInterval: 0.35, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.pulseCount -= 1
            if self.pulseCount == 0 { self.stopPulse() }
            else { self.item.button?.alphaValue = self.pulseCount.isMultiple(of: 2) ? 0.4 : 1 }
        }
        pulseTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func willSleep(_ notification: Notification) { stopPulse() }

    private func stopPulse() {
        pulseTimer?.invalidate()
        pulseTimer = nil
        item.button?.alphaValue = 1
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        DispatchQueue.main.async { [weak self] in
            if response.actionIdentifier == UNNotificationDefaultActionIdentifier, let self, !self.popover.isShown {
                self.togglePopover()
            }
            completionHandler()
        }
    }

    private func checkStatusPlacement() {
        guard let button = item.button, let window = button.window else { return }
        let frame = window.frame
        let visible = item.isVisible && window.isVisible && !button.isHiddenOrHasHiddenAncestor && NSScreen.screens.contains { screen in
            frame.intersects(screen.frame) && frame.width > 0 && frame.height > 0
        }
        let placement = "visible=\(visible) compact=\(compactStatus) occlusion=\(window.occlusionState.rawValue) frame=\(NSStringFromRect(frame)) screens=\(NSScreen.screens.map { NSStringFromRect($0.frame) })"
        UserDefaults.standard.set(placement, forKey: "menuBarPlacement")
        if !visible && !compactStatus {
            compactStatus = true
            updateStatus()
        }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        false
    }
    private func updateStatus() {
        guard let button = item.button else { return }
        let alerts = monitor.alerts
        let failed = monitor.lastError != nil || monitor.stale
        let title: String
        let symbol: String
        if !alerts.isEmpty {
            symbol = "exclamationmark.triangle.fill"
            title = "Air " + alerts.map { "\($0.0.short) \($0.0.format($0.1))" }.joined(separator: " ") + (failed ? " ?" : "")
        } else if failed {
            symbol = "antenna.radiowaves.left.and.right.slash"
            title = "Air ?"
        } else {
            symbol = "checkmark.circle"
            title = "Air"
        }
        let color: NSColor = alerts.first?.2 == .poor ? .systemRed : .systemOrange
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Airthings air quality")
        if !alerts.isEmpty {
            let colored = image?.withSymbolConfiguration(.init(paletteColors: [color]))
            colored?.isTemplate = false
            button.image = colored ?? image
        } else {
            image?.isTemplate = true
            button.image = image
        }
        button.imageScaling = .scaleProportionallyDown
        button.imagePosition = .imageLeading
        let visibleTitle = compactStatus ? "" : title
        item.length = visibleTitle.isEmpty ? NSStatusItem.squareLength : NSStatusItem.variableLength
        button.title = visibleTitle
        button.contentTintColor = nil
        button.attributedTitle = NSAttributedString(string: visibleTitle, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)])
        button.toolTip = title.isEmpty ? monitor.status : title + " · " + monitor.status
        button.setAccessibilityLabel("Airthings " + title)
    }
    @objc private func togglePopover() {
        stopPulse()
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        guard let button = item.button else { return }
        let controller = NSHostingController(rootView: MenuContent(monitor: monitor))
        controller.sizingOptions = [.preferredContentSize]
        popover.contentViewController = controller
        popover.contentSize = controller.view.fittingSize
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

}
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
