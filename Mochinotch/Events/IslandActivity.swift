import SwiftUI

enum IslandPresentation: Equatable {
    case idle
    case compact
    case expanded
}

/// 파일을 끌고 노치 근처에 왔을 때. 다른 모양보다 먼저 그린다.
enum FileDragPhase: Equatable {
    /// 노치 가까이. 놓을 자리를 보여 준다.
    case near
    /// 놓을 자리 위. 왼쪽 반은 AirDrop, 오른쪽 반은 맡기기.
    case over(FileDropTarget)

    var target: FileDropTarget? {
        if case .over(let target) = self { return target }
        return nil
    }
}

enum FileDropTarget: Equatable, Hashable {
    case airDrop
    case shelf
}

/// 노치에 잠깐 맡겨 둔 파일. 앱을 끄면 비운다.
struct ShelfItem: Identifiable, Equatable {
    let id = UUID()
    var url: URL
    var thumbnail: NSImage?

    /// 아직 원본 스크린샷 파일이 도착하기 전 자리표시자 상태.
    var isPending: Bool { url.pathExtension == "pending" }
}

enum AgentTool: String, Equatable {
    case claude
    case cursor
    case codex
    case kiro
    case antigravity
    case custom

    /// 완료 연출을 하는 도구.
    static let agents: [AgentTool] = [.cursor, .claude, .codex, .kiro, .antigravity]

    var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .cursor: return "Cursor"
        case .codex: return "Codex"
        case .kiro: return "Kiro"
        case .antigravity: return "Antigravity"
        case .custom: return "작업"
        }
    }

    var iconBundleIDs: [String] {
        switch self {
        case .cursor:
            return ["com.todesktop.230313mzl4w4u92"]
        case .claude:
            return ["com.anthropic.claudefordesktop", "com.anthropic.claude"]
        case .codex:
            return ["com.openai.codex"]
        case .kiro:
            return ["dev.kiro.desktop", "dev.kiro.cli"]
        case .antigravity:
            return ["com.google.antigravity", "com.google.antigravity-ide"]
        case .custom:
            return []
        }
    }

    /// 펼친 목록 제목. 좁은 귀에는 `displayName`을 쓴다.
    var appTitle: String {
        self == .claude ? "Claude Code" : displayName
    }

    /// 번들 ID가 바뀌었을 때 `/Applications`에서 찾을 이름.
    var appNames: [String] {
        switch self {
        case .cursor: return ["Cursor"]
        case .claude: return ["Claude"]
        case .codex: return ["Codex"]
        case .kiro: return ["Kiro", "Kiro CLI"]
        case .antigravity: return ["Antigravity", "Antigravity IDE"]
        case .custom: return []
        }
    }

    var fallbackSymbol: String {
        switch self {
        case .claude: return "sparkle"
        case .cursor: return "cursorarrow.rays"
        case .codex: return "terminal.fill"
        case .kiro: return "moon.stars.fill"
        case .antigravity: return "arrow.up.circle.fill"
        case .custom: return "app.fill"
        }
    }

    var tint: Color {
        switch self {
        case .claude: return IslandColor.claude
        case .cursor: return IslandColor.cursor
        case .codex: return IslandColor.codex
        case .kiro: return IslandColor.kiro
        case .antigravity: return IslandColor.antigravity
        case .custom: return Color.white.opacity(0.85)
        }
    }

    /// 왼쪽 오라에 쓰는 색. 화면 가장자리 색도 Cursor 말고는 같다.
    var screenTintRGB: (CGFloat, CGFloat, CGFloat) {
        switch self {
        case .cursor: return (0.34, 0.35, 0.37)
        case .claude: return (0.95, 0.45, 0.27)
        case .codex: return (1, 1, 1)
        case .kiro: return (0.53, 0.30, 0.96)
        case .antigravity: return (0.26, 0.52, 0.96)
        case .custom: return (1, 1, 1)
        }
    }

    /// 화면 가장자리에 섞는 색. Cursor 회색은 밝은 화면에서도 어두운 화면에서도 묻혀서, 차가운 은빛으로 쓴다.
    var edgeTintRGB: (CGFloat, CGFloat, CGFloat) {
        switch self {
        case .cursor: return (0.74, 0.78, 0.86)
        default: return screenTintRGB
        }
    }

    /// 가장자리 색이 안쪽으로 줄어드는 가파르기. 1이면 넓게 번지고, 클수록 화면 끝에 붙는다.
    /// 밝은 은빛을 넓게 섞으면 어두운 화면이 안개처럼 뜬다.
    var edgeRim: Double {
        switch self {
        case .cursor: return 2.2
        default: return 1
        }
    }

    /// 쏟아지는 앞머리 빛을 프리즘처럼 무지개로 가르는 세기. 0이면 앱 색 한 가지다.
    var edgePrism: Double {
        self == .antigravity ? 1 : 0
    }

    /// 이 앱에서 온 시스템 알림은 일반 알림이 아니라 작업 완료로 본다.
    static let noticeBundleIDs: Set<String> = Set(agents.flatMap(\.iconBundleIDs))

    /// 화면 가장자리 왜곡은 AI 도구에만 쓴다.
    var playsDuo: Bool {
        self != .custom
    }
}

enum AgentOutcome: Equatable {
    case completed
    case failed
    case needsInput
    case cancelled

    func shortLabel(in language: AppLanguage) -> String {
        switch self {
        case .completed: return L10n.text(.outcomeDone, language)
        case .failed: return L10n.text(.outcomeFailed, language)
        case .needsInput: return L10n.text(.outcomeConfirm, language)
        case .cancelled: return L10n.text(.outcomeStopped, language)
        }
    }

    func detailLabel(in language: AppLanguage) -> String {
        switch self {
        case .completed: return L10n.text(.taskDone, language)
        case .failed: return L10n.text(.taskFailed, language)
        case .needsInput: return L10n.text(.taskConfirm, language)
        case .cancelled: return L10n.text(.taskStopped, language)
        }
    }

    var tint: Color {
        switch self {
        case .completed: return IslandColor.charge
        case .failed: return IslandColor.danger
        case .needsInput: return IslandColor.warning
        case .cancelled: return IslandColor.secondary
        }
    }
}

enum ActivityPayload: Equatable {
    case hint(title: String, detail: String)
    case power(phase: PowerPhase, percent: Int)
    case agent(tool: AgentTool, outcome: AgentOutcome, title: String, detail: String, openBundleIDs: [String])
    /// 노치 오른쪽의 작은 원. 자세한 내용은 펼친 목록에서 본다.
    case notice(appName: String, title: String, body: String, bundleID: String?)
    /// 아직 꺼진 권한이나 연결. 펼친 목록 맨 위에 Mochinotch가 보낸 알림처럼 둔다. 누르면 처음 설정이 열린다.
    case setup(missing: [String])
    /// 새 릴리즈를 처음 발견했을 때 한 번. 누르면 받아서 바꾸고 다시 켠다.
    case update(version: String)
    /// AirPods나 블루투스 기기가 붙거나 떨어졌을 때. 배터리는 붙고 조금 뒤에 채워진다.
    case device(address: String, name: String, kind: DeviceKind, connected: Bool, battery: DeviceBattery?)
}

enum PowerPhase: Equatable {
    case plugged
    case unplugged
    case full
}

struct IslandActivity: Identifiable, Equatable {
    let id: UUID
    var payload: ActivityPayload
    var createdAt: Date
    var keepsHistory: Bool
    /// 접힌 노치에는 더 보여 주지 않는다. 오른쪽은 알림센터에서 지웠을 때, 왼쪽은 그 앱을 포커스했을 때.
    var hidesPeek = false
    var pendingRequestID: String?

    /// 왼쪽 작업 완료. 시스템 알림이거나, Cursor·Claude·Codex 작업이 끝난 경우.
    var staysOnLeft: Bool {
        if isAgentNotice { return true }
        if case .agent(let tool, let outcome, _, _, _) = payload {
            return tool.playsDuo && outcome != .cancelled
        }
        return false
    }

    /// 왼쪽 작업 완료. 그 앱이나, CLI로 돌렸다면 그 터미널을 앞으로 가져오면 접힌다.
    func clearsWhenFocused(_ bundleID: String) -> Bool {
        guard staysOnLeft else { return false }
        if case .agent(let tool, _, _, _, let openIDs) = payload,
           tool.iconBundleIDs.contains(bundleID) || openIDs.contains(bundleID) { return true }
        if iconBundleIDs.contains(bundleID) { return true }
        guard let tool = AgentTool.agents.first(where: { $0.iconBundleIDs.contains(bundleID) }) else { return false }
        if tool.iconBundleIDs.contains(where: iconBundleIDs.contains) { return true }
        return tool.appNames.contains { $0.caseInsensitiveCompare(leadingText) == .orderedSame }
    }

    var isFailure: Bool {
        if case .agent(_, .failed, _, _, _) = payload { return true }
        return false
    }

    var isNotice: Bool {
        if case .notice = payload { return true }
        return false
    }

    var isSetupReminder: Bool {
        if case .setup = payload { return true }
        return false
    }

    var isUpdateNotice: Bool {
        if case .update = payload { return true }
        return false
    }

    var isDevice: Bool {
        if case .device = payload { return true }
        return false
    }

    /// 목록에서 눌러 무언가 열 수 있다.
    var isTappable: Bool {
        isSetupReminder || isUpdateNotice || !openBundleIDs.isEmpty
    }

    /// 켜질 때 노치가 한 번 깨어나는 인사. 아이콘과 이름을 가운데에 크게 둔다.
    var isIntro: Bool {
        if case .hint = payload { return true }
        return false
    }

    /// AI 도구 알림. 오른쪽 개수 배지 대신 노치 왼쪽에 아이콘만 둔다.
    var isAgentNotice: Bool {
        guard case .notice(let appName, _, _, let bundleID) = payload else { return false }
        if let bundleID, AgentTool.noticeBundleIDs.contains(bundleID) { return true }
        switch appName.lowercased() {
        case "cursor", "claude", "claude code", "codex", "kiro", "antigravity", "antigravity ide": return true
        default: return false
        }
    }

    /// 완료 연출의 왼쪽 아이콘. 접힌 왼쪽 대기 아이콘과는 따로다.
    var compactIconSize: CGFloat {
        if case .agent = payload { return 22 }
        if case .device = payload { return 20 }
        return 18
    }

    /// 묶음 키와 포커스 판별에 쓰는 이름. 언어가 바뀌어도 그대로다.
    var leadingText: String {
        switch payload {
        case .hint(let title, _):
            return title
        case .power(let phase, _):
            switch phase {
            case .plugged: return "충전"
            case .unplugged: return "분리"
            case .full: return "완충"
            }
        case .agent(let tool, _, _, _, _):
            return tool.displayName
        case .notice(let appName, _, _, _):
            return appName
        case .setup:
            return "Mochinotch"
        case .update:
            return "새 업데이트"
        case .device(_, let name, _, _, _):
            return name
        }
    }

    func leadingLabel(in language: AppLanguage) -> String {
        switch payload {
        case .hint(let title, _):
            return title
        case .power(let phase, _):
            switch phase {
            case .plugged: return L10n.text(.charge, language)
            case .unplugged: return L10n.text(.unplug, language)
            case .full: return L10n.text(.full, language)
            }
        case .agent(let tool, _, _, _, _):
            return tool == .custom ? L10n.text(.task, language) : tool.displayName
        case .notice(let appName, _, _, _):
            return appName
        case .setup:
            return "Mochinotch"
        case .update:
            return L10n.text(.newUpdate, language)
        case .device(_, let name, _, _, _):
            return Self.shortDeviceName(name)
        }
    }

    /// `sleeeppy의 AirPods Pro`처럼 주인 이름이 붙은 기기는 접힌 노치에서 기기 이름만 쓴다.
    static func shortDeviceName(_ name: String) -> String {
        for marker in ["’s ", "'s ", "의 ", "の", "的"] {
            if let range = name.range(of: marker, options: .backwards) {
                let rest = name[range.upperBound...].trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty { return rest }
            }
        }
        return name
    }

    func trailingLabel(in language: AppLanguage) -> String {
        switch payload {
        case .hint, .setup, .update:
            return ""
        case .power(_, let percent):
            return "\(percent)%"
        case .agent(_, let outcome, _, _, _):
            return outcome.shortLabel(in: language)
        case .notice:
            return L10n.text(.notice, language)
        case .device(_, _, _, let connected, _):
            return L10n.text(connected ? .deviceConnected : .deviceDisconnected, language)
        }
    }

    func expandedTitle(in language: AppLanguage) -> String {
        switch payload {
        case .hint(let title, _):
            return title
        case .power(let phase, let percent):
            switch phase {
            case .plugged: return L10n.text(.charging, language, percent)
            case .unplugged: return L10n.text(.unplugged, language, percent)
            case .full: return L10n.text(.chargedFull, language, percent)
            }
        case .agent(let tool, _, let title, _, _):
            // 알려진 도구는 앱 이름만. 결과는 아래 줄과 색으로 보인다.
            if tool != .custom || title.isEmpty { return tool.appTitle }
            return title
        case .notice(_, let title, _, _):
            return title
        case .setup(let missing):
            return L10n.text(.setupLeft, language, missing.count)
        case .update(let version):
            return L10n.text(.updateOut, language, version)
        case .device(_, let name, _, _, _):
            return name
        }
    }

    func expandedDetail(in language: AppLanguage) -> String {
        switch payload {
        case .hint(_, let detail):
            return isIntro ? L10n.text(.introHint, language) : detail
        case .power(let phase, _):
            switch phase {
            case .plugged: return L10n.text(.powerOn, language)
            case .unplugged: return L10n.text(.powerBattery, language)
            case .full: return L10n.text(.batteryFull, language)
            }
        case .agent(_, let outcome, _, let detail, _):
            let label = outcome.detailLabel(in: language)
            if detail.isEmpty { return label }
            if outcome == .completed { return detail }
            return "\(label) · \(detail)"
        case .notice(let appName, _, let body, _):
            return body.isEmpty ? appName : body
        case .setup(let missing):
            let names = missing.map { Self.setupName($0, language) }.joined(separator: " · ")
            return "\(names) · \(L10n.text(.setupTap, language))"
        case .update:
            return L10n.text(.tapUpdate, language)
        case .device(_, _, _, let connected, let battery):
            guard connected else { return L10n.text(.deviceGone, language) }
            guard let battery else { return L10n.text(.deviceReady, language) }
            return Self.batteryDetail(battery, language)
        }
    }

    /// `왼쪽 80% · 오른쪽 82% · 케이스 60%`. 한 덩어리 기기는 `배터리 80%`.
    static func batteryDetail(_ battery: DeviceBattery, _ language: AppLanguage) -> String {
        var parts: [String] = []
        if let left = battery.left { parts.append(L10n.text(.batteryLeft, language, left)) }
        if let right = battery.right { parts.append(L10n.text(.batteryRight, language, right)) }
        if parts.isEmpty, let single = battery.single { parts.append(L10n.text(.batterySingle, language, single)) }
        if let caseLevel = battery.caseLevel { parts.append(L10n.text(.batteryCase, language, caseLevel)) }
        return parts.isEmpty ? L10n.text(.deviceReady, language) : parts.joined(separator: " · ")
    }

    private static func setupName(_ key: String, _ language: AppLanguage) -> String {
        switch key {
        case "notifications": return L10n.text(.permNotifications, language)
        case "accessibility": return L10n.text(.permAccessibility, language)
        case "screen": return L10n.text(.permScreen, language)
        case "bluetooth": return L10n.text(.permBluetooth, language)
        case "agents": return L10n.text(.agentsTitle, language)
        default: return key
        }
    }

    /// 완료가 아닌 작업만. 성공은 기본값이라 매번 뱃지를 달지 않는다.
    func expandedBadge(in language: AppLanguage) -> (label: String, color: Color)? {
        if isSetupReminder { return (L10n.text(.setupBadge, language), IslandColor.warning) }
        if isUpdateNotice { return (L10n.text(.updateBadge, language), IslandColor.update) }
        guard case .agent(_, let outcome, _, _, _) = payload, outcome != .completed else { return nil }
        return (outcome.shortLabel(in: language), outcome.tint)
    }

    var symbol: String {
        switch payload {
        case .hint:
            return "sparkles"
        case .power(let phase, _):
            switch phase {
            case .plugged: return "bolt.fill"
            case .unplugged: return "bolt.slash.fill"
            case .full: return "battery.100percent"
            }
        case .agent(let tool, _, _, _, _):
            return tool.fallbackSymbol
        case .notice:
            return "bell.fill"
        case .setup:
            return "gearshape.fill"
        case .update:
            return "arrow.down.circle.fill"
        case .device(_, _, let kind, _, _):
            return kind.symbol
        }
    }

    var tint: Color {
        switch payload {
        case .hint:
            return Color.white
        case .power(let phase, _):
            switch phase {
            case .plugged, .full: return IslandColor.charge
            case .unplugged: return IslandColor.secondary
            }
        case .agent(let tool, let outcome, _, _, _):
            if outcome == .failed { return IslandColor.danger }
            if outcome == .needsInput { return IslandColor.warning }
            if tool == .cursor, outcome == .completed {
                return Color(red: 0.73, green: 0.74, blue: 0.76)
            }
            return tool.tint
        case .notice:
            return Color.white
        case .setup:
            return IslandColor.warning
        case .update:
            return IslandColor.update
        case .device(_, _, _, let connected, _):
            return connected ? IslandColor.primary : IslandColor.secondary
        }
    }

    var iconBundleIDs: [String] {
        switch payload {
        case .hint, .setup, .update:
            return [Bundle.main.bundleIdentifier].compactMap { $0 }
        case .agent(let tool, _, _, _, _):
            return tool.iconBundleIDs
        case .notice(_, _, _, let bundleID):
            return bundleID.map { [$0] } ?? []
        default:
            return []
        }
    }

    /// 왼쪽 오라. 그 앱의 화면 틴트와 같은 색이다.
    var peekAura: Color {
        let tool: AgentTool? = {
            if case .agent(let tool, _, _, _, _) = payload { return tool }
            if case .notice(let appName, _, _, let bundleID) = payload {
                if let bundleID, let match = Self.agentTool(bundleID: bundleID) { return match }
                return Self.agentTool(name: appName)
            }
            return nil
        }()
        guard let tool else { return Color.white.opacity(0.7) }
        let rgb = tool.screenTintRGB
        return Color(red: rgb.0, green: rgb.1, blue: rgb.2)
    }

    private static func agentTool(bundleID: String) -> AgentTool? {
        AgentTool.agents.first { $0.iconBundleIDs.contains(bundleID) }
    }

    private static func agentTool(name: String) -> AgentTool? {
        switch name.lowercased() {
        case "cursor": return .cursor
        case "claude", "claude code": return .claude
        case "codex": return .codex
        case "kiro": return .kiro
        case "antigravity", "antigravity ide": return .antigravity
        default: return nil
        }
    }

    var iconAppNames: [String] {
        if case .agent(let tool, _, _, _, _) = payload { return tool.appNames }
        return []
    }

    var openBundleIDs: [String] {
        switch payload {
        case .agent(let tool, _, _, _, let openIDs):
            var ids = openIDs
            ids.append(contentsOf: tool.iconBundleIDs)
            return unique(ids)
        case .notice(_, _, _, let bundleID):
            return bundleID.map { [$0] } ?? []
        default:
            return []
        }
    }

    var showsAppIcon: Bool {
        switch payload {
        case .hint, .agent, .notice, .setup, .update:
            return true
        default:
            return false
        }
    }

    var percent: Int? {
        if case .power(_, let percent) = payload { return percent }
        return nil
    }

    /// 옆으로 펼쳐질 때 아이콘이 노치 안에서 튀어나오고 글자가 한 자씩 따라 나온다. 작업 완료에만 쓴다.
    var popsIn: Bool {
        if case .agent = payload { return true }
        return false
    }

    /// 펼쳐질 때 노치가 아래로 한 번 말랑하게 늘어난다. 화면 연출이 같이 나오는 작업 완료에만 쓴다.
    var bouncesIsland: Bool {
        if case .agent(_, let outcome, _, _, _) = payload {
            return outcome != .cancelled && outcome != .failed && outcome != .needsInput
        }
        return false
    }
}

private func unique(_ values: [String]) -> [String] {
    var seen = Set<String>()
    return values.filter { !$0.isEmpty && seen.insert($0).inserted }
}
