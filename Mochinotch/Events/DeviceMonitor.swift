import AppKit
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
        case .watch: candidates = ["applewatch"]
        case .generic: candidates = ["dot.radiowaves.left.and.right"]
        }
        return candidates.first { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil }
            ?? "dot.radiowaves.left.and.right"
    }

    /// iPhone은 핫스팟, Handoff, 연속성 기능 때문에 수시로 붙었다 떨어진다. 알릴 만한 연결이 아니다.
    var announces: Bool { self != .phone }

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
@MainActor
final class DeviceMonitor: NSObject {
    var onEvent: ((DeviceEvent) -> Void)?

    private var connectNote: IOBluetoothUserNotification?
    private var disconnectNotes: [String: IOBluetoothUserNotification] = [:]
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
        let info = Self.info(device)
        if disconnectNotes[info.address] == nil {
            disconnectNotes[info.address] = device.register(
                forDisconnectNotification: self,
                selector: #selector(deviceDisconnected(_:device:))
            )
        }
        guard info.kind.announces, shouldAnnounce(info.address, connected: true) else { return }
        onEvent?(.connected(info))
        watchBattery(device, address: info.address, known: info.battery)
    }

    private func disconnected(_ device: IOBluetoothDevice) {
        let info = Self.info(device)
        disconnectNotes.removeValue(forKey: info.address)?.unregister()
        batteryTasks.removeValue(forKey: info.address)?.cancel()
        guard info.kind.announces, shouldAnnounce(info.address, connected: false) else { return }
        onEvent?(.disconnected(DeviceInfo(address: info.address, name: info.name, kind: info.kind, battery: nil)))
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

    private static func info(_ device: IOBluetoothDevice) -> DeviceInfo {
        let name = device.name ?? device.nameOrAddress ?? "Bluetooth"
        let kind = DeviceKind.classify(
            name: name,
            major: UInt32(device.deviceClassMajor),
            minor: UInt32(device.deviceClassMinor)
        )
        return DeviceInfo(
            address: device.addressString ?? name,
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
}
