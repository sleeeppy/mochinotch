import AppKit
import Darwin
import IOBluetooth

/// 노치에 그릴 기기 모양. 이름과 블루투스 기기 분류로 고른다.
enum DeviceKind: String, Equatable {
    case airpods
    case airpodsPro
    case airpodsMax
    case beatsHeadphones
    case beatsEarbuds
    case headphones
    case speaker
    case keyboard
    case mouse
    case trackpad
    case gameController
    case phone
    case tablet
    case watch
    case generic

    /// 앞에서부터 이 맥에 있는 기호를 쓴다. 새 기호는 옛 macOS에 없다.
    var symbol: String {
        let candidates: [String]
        switch self {
        case .airpods: candidates = ["airpods.gen3", "airpods", "earbuds"]
        case .airpodsPro: candidates = ["airpodspro", "airpods", "earbuds"]
        case .airpodsMax: candidates = ["airpodsmax", "headphones"]
        case .beatsHeadphones: candidates = ["beats.headphones", "headphones"]
        case .beatsEarbuds: candidates = ["beats.earphones", "earbuds", "headphones"]
        case .headphones: candidates = ["headphones"]
        case .speaker: candidates = ["hifispeaker.fill"]
        case .keyboard: candidates = ["keyboard.fill"]
        case .mouse: candidates = ["magicmouse.fill", "computermouse.fill"]
        case .trackpad: candidates = ["rectangle.and.hand.point.up.left.fill", "hand.point.up.left.fill"]
        case .gameController: candidates = ["gamecontroller.fill"]
        case .phone: candidates = ["iphone"]
        case .tablet: candidates = ["ipad"]
        case .watch: candidates = ["applewatch"]
        case .generic: candidates = ["dot.radiowaves.left.and.right"]
        }
        return candidates.first { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil }
            ?? "dot.radiowaves.left.and.right"
    }

    /// iPhone·iPad는 핫스팟, Handoff, 연속성 기능 때문에 수시로 붙었다 떨어진다. 알릴 만한 연결이 아니다.
    var announces: Bool { self != .phone && self != .tablet }

    /// 귀에 꽂는 오디오. 좌우 배터리를 따로 보여 준다.
    var isAudio: Bool {
        switch self {
        case .airpods, .airpodsPro, .airpodsMax, .beatsHeadphones, .beatsEarbuds, .headphones, .speaker: return true
        default: return false
        }
    }

    static func classify(name: String, major: UInt32, minor: UInt32) -> DeviceKind {
        let lower = name.lowercased()
        if lower.contains("airpods max") { return .airpodsMax }
        if lower.contains("airpods pro") { return .airpodsPro }
        if lower.contains("airpods") { return .airpods }
        if lower.contains("beats") || lower.contains("powerbeats") {
            return lower.contains("studio") || lower.contains("solo") ? .beatsHeadphones : .beatsEarbuds
        }
        if lower.contains("trackpad") { return .trackpad }
        if lower.contains("mouse") || lower.contains("마우스") { return .mouse }
        if lower.contains("keyboard") || lower.contains("키보드") { return .keyboard }
        if lower.contains("controller") || lower.contains("dualsense") || lower.contains("dualshock") { return .gameController }
        if lower.contains("watch") { return .watch }
        if lower.contains("iphone") { return .phone }
        if lower.contains("ipad") { return .tablet }
        switch major {
        case 0x04:
            // 오디오. 5는 스피커, 그 밖에는 머리에 쓰는 것으로 본다.
            return minor == 0x05 ? .speaker : .headphones
        case 0x05:
            if minor & 0x0F == 0x01 || minor & 0x0F == 0x02 { return .gameController }
            if minor & 0x30 == 0x20 { return .mouse }
            if minor & 0x10 != 0 { return .keyboard }
            return .generic
        case 0x02:
            return .phone
        case 0x07:
            return .watch
        default:
            return .generic
        }
    }
}

/// AirPods가 알려 주는 배터리. 0이나 `nil`은 모르는 값이다.
struct DeviceBattery: Equatable {
    var left: Int?
    var right: Int?
    var caseLevel: Int?
    var single: Int?

    var isEmpty: Bool { left == nil && right == nil && single == nil && caseLevel == nil }

    /// 접힌 노치 한 칸에 쓰는 값. 좌우 중 낮은 쪽이다.
    var headline: Int? {
        let buds = [left, right].compactMap { $0 }
        if let lowest = buds.min() { return lowest }
        return single ?? caseLevel
    }
}

struct DeviceInfo: Equatable {
    let address: String
    let name: String
    let kind: DeviceKind
    var battery: DeviceBattery?
}

enum DeviceEvent: Equatable {
    case connected(DeviceInfo)
    case disconnected(DeviceInfo)
    /// 연결 직후에는 배터리를 모른다. 조금 뒤에 다시 읽는다.
    case battery(address: String, DeviceBattery)
}

/// IOBluetooth 큐에서 받은 기기를 메인 스레드로 넘길 때 쓴다. 메인에서만 읽는다.
private struct DeviceBox: @unchecked Sendable {
    let device: IOBluetoothDevice
}

/// 블루투스 기기 연결과 끊김을 알린다. 켤 때 이미 붙어 있던 기기와, 잠자기에서 깨어나며 다시 붙는 기기는 조용히 넘긴다.
/// 페어링되지 않았거나 이름·주소가 없는 익명 연결은 통과시키지 않는다.
@MainActor
final class DeviceMonitor: NSObject {
    var onEvent: ((DeviceEvent) -> Void)?

    private var connectNote: IOBluetoothUserNotification?
    private var disconnectNotes: [String: IOBluetoothUserNotification] = [:]
    /// 연결 때 통과한 기기 정보. 끊기는 순간 macOS가 이름을 비워 넘겨도 원래 이름으로 알린다.
    private var knownDevices: [String: DeviceInfo] = [:]
    private var quietUntil = Date.distantPast
    private var lastEvent: [String: (connected: Bool, at: Date)] = [:]
    private var wakeObserver: NSObjectProtocol?
    private var batteryTasks: [String: Task<Void, Never>] = [:]

    var isRunning: Bool { connectNote != nil }

    func start() {
        guard connectNote == nil else { return }
        // 등록하자마자 지금 붙어 있는 기기마다 연결 알림이 한 번씩 온다.
        quietUntil = Date().addingTimeInterval(2.5)
        connectNote = IOBluetoothDevice.register(
            forConnectNotifications: self,
            selector: #selector(deviceConnected(_:device:))
        )
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                // 깨어나면 키보드·마우스가 줄줄이 다시 붙는다. 그건 새 연결이 아니다.
                self?.quietUntil = Date().addingTimeInterval(10)
            }
        }
    }

    func stop() {
        connectNote?.unregister()
        connectNote = nil
        disconnectNotes.values.forEach { $0.unregister() }
        disconnectNotes = [:]
        knownDevices = [:]
        batteryTasks.values.forEach { $0.cancel() }
        batteryTasks = [:]
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        wakeObserver = nil
    }

    /// IOBluetooth는 연결 알림을 자기 큐(`coordinatorQueue`)에서 보낸다. 그대로 창을 건드리면 macOS가 앱을 끈다.
    /// 그래서 알림은 메인 스레드로 넘겨서 처리한다.
    @objc nonisolated private func deviceConnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        let box = DeviceBox(device: device)
        Self.onMain { [weak self] in self?.connected(box.device) }
    }

    @objc nonisolated private func deviceDisconnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        let box = DeviceBox(device: device)
        Self.onMain { [weak self] in self?.disconnected(box.device) }
    }

    nonisolated private static func onMain(_ work: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { work() }
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
        }
    }

    private func connected(_ device: IOBluetoothDevice) {
        let rawName = device.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawAddress = device.addressString?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let major = UInt32(device.deviceClassMajor)
        let minor = UInt32(device.deviceClassMinor)
        let paired = device.isPaired()

        // 페어링되지 않았거나 이름·주소가 없는 익명 연결(BLE, 연속성 등)은 통과시키지 않는다.
        guard paired, !rawName.isEmpty, !rawAddress.isEmpty else {
            let reason = !paired ? "unpaired" : "anonymous"
            Self.logEvent("connect", name: rawName, address: rawAddress, major: major, minor: minor, paired: paired, kind: nil, decision: "skip:\(reason)")
            return
        }

        let info = Self.info(device, name: rawName, address: rawAddress, major: major, minor: minor)
        guard info.kind.announces else {
            Self.logEvent("connect", name: info.name, address: info.address, major: major, minor: minor, paired: paired, kind: info.kind, decision: "skip:kind")
            return
        }

        knownDevices[info.address] = info
        if disconnectNotes[info.address] == nil {
            disconnectNotes[info.address] = device.register(
                forDisconnectNotification: self,
                selector: #selector(deviceDisconnected(_:device:))
            )
        }
        guard shouldAnnounce(info.address, connected: true) else {
            Self.logEvent("connect", name: info.name, address: info.address, major: major, minor: minor, paired: paired, kind: info.kind, decision: "skip:quiet")
            return
        }
        Self.logEvent("connect", name: info.name, address: info.address, major: major, minor: minor, paired: paired, kind: info.kind, decision: "show")
        onEvent?(.connected(info))
        watchBattery(device, address: info.address, known: info.battery)
    }

    private func disconnected(_ device: IOBluetoothDevice) {
        let rawName = device.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawAddress = device.addressString?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let major = UInt32(device.deviceClassMajor)
        let minor = UInt32(device.deviceClassMinor)
        let paired = device.isPaired()

        guard !rawAddress.isEmpty else {
            Self.logEvent("disconnect", name: rawName, address: rawAddress, major: major, minor: minor, paired: paired, kind: nil, decision: "skip:anonymous")
            return
        }
        disconnectNotes.removeValue(forKey: rawAddress)?.unregister()
        batteryTasks.removeValue(forKey: rawAddress)?.cancel()
        let cached = knownDevices.removeValue(forKey: rawAddress)
        let resolvedName = rawName.isEmpty ? (cached?.name ?? "") : rawName
        guard !resolvedName.isEmpty, paired || cached != nil else {
            Self.logEvent("disconnect", name: resolvedName, address: rawAddress, major: major, minor: minor, paired: paired, kind: cached?.kind, decision: "skip:anonymous")
            return
        }
        let kind = cached?.kind ?? DeviceKind.classify(name: resolvedName, major: major, minor: minor)
        guard kind.announces else {
            Self.logEvent("disconnect", name: resolvedName, address: rawAddress, major: major, minor: minor, paired: paired, kind: kind, decision: "skip:kind")
            return
        }
        guard shouldAnnounce(rawAddress, connected: false) else {
            Self.logEvent("disconnect", name: resolvedName, address: rawAddress, major: major, minor: minor, paired: paired, kind: kind, decision: "skip:quiet")
            return
        }
        Self.logEvent("disconnect", name: resolvedName, address: rawAddress, major: major, minor: minor, paired: paired, kind: kind, decision: "show")
        onEvent?(.disconnected(DeviceInfo(address: rawAddress, name: resolvedName, kind: kind, battery: nil)))
    }

    /// 같은 기기가 몇 초 사이에 붙었다 떨어졌다 하면 한 번만 알린다.
    private func shouldAnnounce(_ address: String, connected: Bool) -> Bool {
        let now = Date()
        defer { lastEvent[address] = (connected, now) }
        guard now >= quietUntil else { return false }
        if let last = lastEvent[address], last.connected == connected, now.timeIntervalSince(last.at) < 20 {
            return false
        }
        return true
    }

    /// AirPods는 붙고 1~3초 뒤에야 배터리를 알려 준다.
    private func watchBattery(_ device: IOBluetoothDevice, address: String, known: DeviceBattery?) {
        batteryTasks[address]?.cancel()
        batteryTasks[address] = Task { [weak self] in
            var last = known
            for delay in [1.2, 2.5, 5.0] {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self else { return }
                guard device.isConnected() else { return }
                let battery = Self.battery(device)
                if let battery, battery != last {
                    last = battery
                    self.onEvent?(.battery(address: address, battery))
                }
            }
            self?.batteryTasks[address] = nil
        }
    }

    private static func info(
        _ device: IOBluetoothDevice,
        name: String,
        address: String,
        major: UInt32,
        minor: UInt32
    ) -> DeviceInfo {
        let kind = DeviceKind.classify(name: name, major: major, minor: minor)
        return DeviceInfo(
            address: address,
            name: name,
            kind: kind,
            battery: battery(device)
        )
    }

    /// 공개 API가 없어 Apple 기기가 내보내는 값을 조심스럽게 읽는다. 없는 키를 읽으면 앱이 죽으므로 먼저 확인한다.
    private static func battery(_ device: IOBluetoothDevice) -> DeviceBattery? {
        func level(_ key: String) -> Int? {
            guard device.responds(to: NSSelectorFromString(key)),
                  let number = device.value(forKey: key) as? NSNumber else { return nil }
            let value = number.intValue
            return (1...100).contains(value) ? value : nil
        }
        let battery = DeviceBattery(
            left: level("batteryPercentLeft"),
            right: level("batteryPercentRight"),
            caseLevel: level("batteryPercentCase"),
            single: level("batteryPercentSingle")
        )
        return battery.isEmpty ? nil : battery
    }

    private static func logEvent(
        _ event: String,
        name: String,
        address: String,
        major: UInt32,
        minor: UInt32,
        paired: Bool,
        kind: DeviceKind?,
        decision: String
    ) {
        let shownName = name.isEmpty ? "-" : name
        let shownAddress = address.isEmpty ? "-" : address
        let shownKind = kind?.rawValue ?? "-"
        let majorHex = String(major, radix: 16)
        let minorHex = String(minor, radix: 16)
        log("\(event) name=\"\(shownName)\" addr=\(shownAddress) major=0x\(majorHex) minor=0x\(minorHex) paired=\(paired) kind=\(shownKind) -> \(decision)")
    }

    private static func log(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Mochinotch/bluetooth.log")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = url.path.withCString { Darwin.open($0, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW, 0o600) }
        guard fd >= 0 else { return }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return }
        _ = fchmod(fd, 0o600)
        if info.st_size > 200_000 {
            _ = ftruncate(fd, 0)
        }
        data.withUnsafeBytes { buffer in
            _ = Darwin.write(fd, buffer.baseAddress, buffer.count)
        }
    }
}
