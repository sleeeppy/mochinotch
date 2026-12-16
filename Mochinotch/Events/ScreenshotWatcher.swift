import AppKit
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

/// 스크린샷 맡기기에 모자란 권한.
enum ScreenshotAccessNeed: Equatable {
    /// 우측 하단 썸네일을 알아보는 데 쓴다.
    case screenRecording
    /// 스크린샷 저장 폴더를 읽지 못한다. 전체 디스크 접근 권한이면 어느 폴더든 읽는다.
    case fullDiskAccess
}

/// 방금 찍은 스크린샷의 우측 하단 썸네일.
struct CapturedScreenshot {
    /// 맡기기 카드가 들고 있을 자리. 원본이 옮겨지면 `onOriginal`로 실제 파일을 알려 준다.
    let url: URL
    /// 썸네일이 떠 있던 화면의 전체 프레임 (Cocoa 좌표).
    let screenFrame: CGRect
    /// 해당 화면 내 썸네일 위치 (왼쪽 위가 원점).
    let thumbnailRect: CGRect
    /// 날아가는 동안 보일 썸네일 이미지.
    let preview: NSImage
}

/// macOS `screencaptureui`가 화면 전체 투명 오버레이(`layer == 24`)의 우측 하단에 띄우는
/// 플로팅 썸네일 레이어를 감지해, 그 자리에서 노치로 날아가는 카드를 띄운다.
/// macOS는 썸네일이 떠 있는 동안 원본을 메모리에만 두고, 썸네일이 닫힐 때 저장 폴더에 쓴다.
/// 그래서 기능이 켜져 있는 동안 썸네일이 1초 만에 닫히게 해 두고(`ThumbnailTiming`),
/// 저장 폴더에 원본이 생기면 바로 앱 임시 폴더로 옮긴다. 맡긴 스크린샷은 저장 폴더에 남지 않는다.
/// 무엇을 맡길지는 저장된 파일이 정한다. 원본은 먼저 날아간 카드부터 채우고, 카드가 없으면 빈자리가 있을 때만
/// 새 카드로 넣는다. 자리가 없으면 macOS가 저장한 그대로 둔다. 썸네일 감지는 날아가는 모습에만 쓴다.
@MainActor
final class ScreenshotWatcher {
    var availableSlots: (() -> Int)?
    var onCapture: ((CapturedScreenshot) -> Bool)?
    /// 날아간 카드의 원본을 앱 임시 폴더로 옮겼다. `nil`이면 원본을 받지 못했다.
    /// 카드를 찾아 반영했으면 `true`, 이미 없어진 카드면 `false`를 돌려줘 원본이 유실되지 않게 한다.
    var onOriginal: ((_ placeholder: URL, _ original: URL?) -> Bool)?
    /// 날아갈 카드 없이 원본만 들어왔다. 노치에 바로 넣는다.
    var onDirect: ((URL) -> Bool)?
    /// 썸네일을 알아보거나 저장 폴더를 읽는 데 필요한 권한이 바뀌었다.
    var onAccessChange: ((ScreenshotAccessNeed?) -> Void)?

    private var launchObserver: NSObjectProtocol?
    private var terminateObserver: NSObjectProtocol?
    private var quitObserver: NSObjectProtocol?
    /// `screencaptureui`는 `LSUIElement`라 실행 알림이 누락될 수 있어 가볍게 주기 확인한다.
    private var watchTimer: Timer?
    private var pollTask: Task<Void, Never>?
    private var deliveryTask: Task<Void, Never>?
    private var folderTask: Task<Void, Never>?
    /// 곧 날아갈 카드.
    private var pending: [PendingCapture] = []
    /// 원본을 기다리는 카드. 썸네일이 뜬 순서이고, macOS도 같은 순서로 저장한다.
    private var waiting: [WaitingCard] = []
    /// 날아가기 전에 원본이 먼저 들어온 카드.
    private var earlyOriginals: [URL: URL] = [:]
    /// 이번에 본 저장 폴더 파일 중 macOS에 둔 것.
    private var leftFiles: Set<String> = []
    /// 이 시각 뒤에 생긴 스크린샷만 본다.
    private var sessionStart = Date.distantFuture
    /// `screencaptureui`가 꺼진 시각. 꺼지기 직전에 쓴 파일까지 본다.
    private var captureUIEndedAt: Date?
    private var observed: [CGWindowID: SeenThumbnail] = [:]
    private(set) var accessNeed: ScreenshotAccessNeed?
    private(set) var isRunning = false

    /// 썸네일 감지 지연(~0.12s)을 감안해 macOS 1초 만료 시점과 맞춰 공백 없이 출발한다.
    private static let launchDelay: Duration = .milliseconds(880)
    /// 원본을 기다리는 시간. 썸네일을 눌러 마크업 창이 떠 있는 동안은 닫힐 때까지 기다린다.
    private static let originalTimeout: TimeInterval = 30
    private static let markupTimeout: TimeInterval = 30 * 60
    nonisolated private static let uiBundleID = "com.apple.screencaptureui"

    /// 앱이 임시로 스크린샷을 보관하는 폴더.
    nonisolated static var tempFolder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("mochinotch-shelf", isDirectory: true)
    }

    /// 이 URL이 앱 임시 폴더 안에 보관 중인 스크린샷 파일인지 확인한다.
    nonisolated static func isTempFile(_ url: URL) -> Bool {
        let dir = tempFolder.standardizedFileURL.path
        let target = url.standardizedFileURL.path
        return target.hasPrefix(dir + "/")
    }

    /// 맡기기에서 빠진 임시 스크린샷 파일을 정리한다. 사용자가 직접 맡긴 원본 파일은 건드리지 않는다.
    nonisolated static func removeTempFile(_ url: URL) {
        guard isTempFile(url) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// 앱 종료 시 임시 폴더에 남은 스크린샷 임시 파일을 모두 지운다.
    nonisolated static func clearTempFolder() {
        let manager = FileManager.default
        guard let items = try? manager.contentsOfDirectory(at: tempFolder, includingPropertiesForKeys: nil) else { return }
        for item in items {
            try? manager.removeItem(at: item)
        }
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        ThumbnailTiming.shorten()
        refreshAccess()
        cleanupStaleTempFiles()

        let center = NSWorkspace.shared.notificationCenter
        launchObserver = center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == Self.uiBundleID else { return }
            MainActor.assumeIsolated {
                self?.beginPolling()
            }
        }
        terminateObserver = center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == Self.uiBundleID else { return }
            MainActor.assumeIsolated {
                self?.endPolling()
            }
        }
        // 앱이 꺼지면 macOS 썸네일은 원래 시간대로 돌아가고, 임시 폴더도 비운다.
        quitObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { _ in
            ThumbnailTiming.restore()
            Self.clearTempFolder()
        }

        if Self.isCaptureUIRunning() {
            beginPolling()
        }
        let watcher = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isRunning, self.pollTask == nil else { return }
                if Self.isCaptureUIRunning() {
                    self.beginPolling()
                }
            }
        }
        watcher.tolerance = 0.08
        RunLoop.main.add(watcher, forMode: .common)
        watchTimer = watcher
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        ThumbnailTiming.restore()
        watchTimer?.invalidate()
        watchTimer = nil
        let center = NSWorkspace.shared.notificationCenter
        if let launchObserver { center.removeObserver(launchObserver) }
        if let terminateObserver { center.removeObserver(terminateObserver) }
        if let quitObserver { NotificationCenter.default.removeObserver(quitObserver) }
        launchObserver = nil
        terminateObserver = nil
        quitObserver = nil
        endPolling()
        deliveryTask?.cancel()
        deliveryTask = nil
        folderTask?.cancel()
        folderTask = nil
        // 노치로 못 간 원본은 저장 폴더로 되돌린다.
        let folder = Self.saveFolder()
        for original in earlyOriginals.values { _ = Self.moveOriginal(original, into: folder) }
        earlyOriginals.removeAll()
        pending.removeAll()
        let flown = waiting.map(\.placeholder)
        waiting.removeAll()
        leftFiles.removeAll()
        sessionStart = .distantFuture
        flown.forEach { _ = onOriginal?($0, nil) }
        setNeed(nil)
    }

    func refreshAccess() {
        if !CGPreflightScreenCaptureAccess() {
            setNeed(.screenRecording)
        } else if accessNeed == .screenRecording {
            setNeed(nil)
        }
    }

    private func setNeed(_ need: ScreenshotAccessNeed?) {
        guard accessNeed != need else { return }
        accessNeed = need
        onAccessChange?(need)
    }

    private static func isCaptureUIRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: uiBundleID).isEmpty
    }

    /// ⌘⇧5 저장 대상이 클립보드·메일·미리보기 등이면 파일이 생기지 않으므로 썸네일 비행을 띄우지 않는다.
    private nonisolated static func savesToFile() -> Bool {
        let domain = "com.apple.screencapture" as CFString
        let raw = (CFPreferencesCopyAppValue("target-screenshot" as CFString, domain) as? String)
            ?? (CFPreferencesCopyAppValue("target" as CFString, domain) as? String)
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else {
            return true
        }
        return raw == "file"
    }

    /// 사용자가 썸네일을 눌러 마크업 편집 창을 열었는지 확인한다.
    private static func hasMarkupWindow() -> Bool {
        let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: uiBundleID).map(\.processIdentifier))
        guard !pids.isEmpty,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        for info in list {
            guard let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  pids.contains(pid),
                  let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  layer == 0,
                  let raw = info[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: raw as CFDictionary),
                  bounds.width > 300, bounds.height > 200 else { continue }
            return true
        }
        return false
    }

    private func beginPolling() {
        guard isRunning, pollTask == nil else { return }
        captureUIEndedAt = nil
        if folderTask == nil {
            // 이번에 찍는 스크린샷부터 본다. 썸네일보다 파일이 먼저 생길 일은 없지만 여유를 둔다.
            sessionStart = Date().addingTimeInterval(-2)
        }
        watchFolder()
        pollTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, self.isRunning {
                if !Self.isCaptureUIRunning() {
                    self.endPolling()
                    return
                }
                await self.probeOnce()
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }

    private func endPolling() {
        pollTask?.cancel()
        pollTask = nil
        observed.removeAll()
        captureUIEndedAt = Date()
    }

    /// `screencaptureui`의 전체 화면 오버레이 창 우측 하단에 썸네일이 등장했는지 확인한다.
    private func probeOnce() async {
        guard Self.savesToFile() else { return }
        guard CGPreflightScreenCaptureAccess() else {
            setNeed(.screenRecording)
            return
        }
        if accessNeed == .screenRecording { setNeed(nil) }

        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
              !Task.isCancelled else {
            return
        }
        let overlayWindows = content.windows.filter {
            $0.owningApplication?.bundleIdentifier == Self.uiBundleID
                && $0.isOnScreen
                && $0.frame.width >= 400
                && $0.frame.height >= 300
        }
        let activeIDs = Set(overlayWindows.map(\.windowID))
        observed = observed.filter { activeIDs.contains($0.key) }

        for window in overlayWindows {
            let wid = window.windowID
            let screen = Self.screen(matching: window.frame)
            let scale = max(1, screen?.backingScaleFactor ?? 2)
            let probe = await Self.captureThumbnailROI(window: window, scale: scale)
            guard !Task.isCancelled else { return }
            guard let probe else { continue }
            let screenFrame = screen?.frame ?? CGRect(origin: .zero, size: window.frame.size)
            recordThumbnail(probe, windowID: wid, screenFrame: screenFrame, windowWidth: window.frame.width, scale: scale)
        }
    }

    /// 새 썸네일이면 곧 날아갈 카드를 잡는다. 자리가 없으면 카드를 만들지 않는다.
    private func recordThumbnail(_ probe: ROICapture, windowID: CGWindowID, screenFrame: CGRect, windowWidth: CGFloat, scale: CGFloat) {
        // 닫히며 오른쪽으로 밀려 나가는 썸네일은 화면 끝에 붙는다. 새 썸네일이 아니다.
        guard probe.localRect.maxX < windowWidth - 4 else { return }
        let now = Date()
        if let previous = observed[windowID] {
            let sameRow = abs(previous.rect.minY - probe.localRect.minY) < 1 && abs(previous.rect.height - probe.localRect.height) < 1
            // 밀려 나가기 시작한 첫 모습은 아직 화면 끝에 닿지 않는다. 자리 잡았던 위치보다 오른쪽이면 같은 썸네일이다.
            if sameRow, probe.localRect.minX > previous.rect.minX + 1 { return }
            let sameSpot = sameRow && abs(previous.rect.minX - probe.localRect.minX) < 1
            let similar = Self.isSimilar(previous.fingerprint, probe.fingerprint)
            // 나타나며 흐려지던 첫 모습이 자리를 잡은 것이다. 다른 화면을 바로 연달아 찍으면 지문이 달라 새 썸네일로 본다.
            if sameSpot, similar || now.timeIntervalSince(previous.seenAt) < 0.18 {
                observed[windowID] = SeenThumbnail(rect: probe.localRect, fingerprint: probe.fingerprint, seenAt: previous.seenAt)
                return
            }
        }
        observed[windowID] = SeenThumbnail(rect: probe.localRect, fingerprint: probe.fingerprint, seenAt: now)
        // 자리가 나더라도 이미 지나친 썸네일을 다시 맡기지 않는다.
        guard pending.count < (availableSlots?() ?? 0) else { return }
        let placeholder = Self.tempFolder.appendingPathComponent("\(UUID().uuidString).pending")
        waiting.append(WaitingCard(placeholder: placeholder, seenAt: now))
        pending.append(PendingCapture(
            placeholder: placeholder,
            thumbnail: probe,
            screenFrame: screenFrame,
            scale: scale,
            readyAt: ContinuousClock.now.advanced(by: Self.launchDelay)
        ))
        if deliveryTask == nil {
            deliveryTask = Task { [weak self] in await self?.deliverCaptures() }
        }
    }

    private func deliverCaptures() async {
        let clock = ContinuousClock()
        while let capture = pending.first {
            do { try await clock.sleep(until: capture.readyAt) } catch { return }
            guard !Task.isCancelled else { return }
            pending.removeFirst()

            let original = earlyOriginals.removeValue(forKey: capture.placeholder)
            // 사용자가 1초 안에 썸네일을 눌러 마크업 편집 창을 열었으면 유령 카드를 날리지 않고 편집 완료 시 맡긴다.
            if original == nil, Self.hasMarkupWindow() {
                waiting.removeAll { $0.placeholder == capture.placeholder }
                continue
            }

            let croppedImage = capture.thumbnail.image
            let preview = NSImage(
                cgImage: croppedImage,
                size: NSSize(
                    width: CGFloat(croppedImage.width) / capture.scale,
                    height: CGFloat(croppedImage.height) / capture.scale
                )
            )
            let accepted = (availableSlots?() ?? 0) > 0 && (onCapture?(CapturedScreenshot(
                url: original ?? capture.placeholder,
                screenFrame: capture.screenFrame,
                thumbnailRect: capture.thumbnail.localRect,
                preview: preview
            )) ?? false)
            guard !accepted else { continue }
            if let original {
                // 노치가 받지 않았으면 원본은 저장 폴더로 되돌린다.
                _ = Self.moveOriginal(original, into: Self.saveFolder())
            } else {
                waiting.removeAll { $0.placeholder == capture.placeholder }
            }
        }
        deliveryTask = nil
    }

    /// `screencaptureui`가 떠 있거나 막 꺼졌을 때, 또는 원본을 기다리는 카드가 있을 때 저장 폴더를 본다.
    private func watchFolder() {
        guard folderTask == nil else { return }
        folderTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, self.isRunning, self.needsFolderWatch {
                await self.takeOriginals()
                try? await Task.sleep(for: .milliseconds(120))
            }
            self?.folderTask = nil
            self?.leftFiles.removeAll()
        }
    }

    private var needsFolderWatch: Bool {
        if pollTask != nil || !waiting.isEmpty { return true }
        guard let ended = captureUIEndedAt else { return false }
        return Date().timeIntervalSince(ended) < 3
    }

    private func takeOriginals() async {
        let now = Date()
        // macOS 화면이 떠 있으면(마크업 등) 닫힐 때 저장되니 더 기다린다.
        let limit = pollTask != nil ? Self.markupTimeout : Self.originalTimeout
        while let first = waiting.first, now.timeIntervalSince(first.seenAt) > limit {
            waiting.removeFirst()
            if pending.contains(where: { $0.placeholder == first.placeholder }) {
                pending.removeAll { $0.placeholder == first.placeholder }
            } else {
                _ = onOriginal?(first.placeholder, nil)
            }
        }
        let folder = Self.saveFolder()
        let left = leftFiles
        let since = sessionStart
        let found = await Task.detached(priority: .userInitiated) {
            Self.newCaptures(in: folder, since: since, excluding: left)
        }.value
        guard !Task.isCancelled, isRunning else { return }
        guard let files = found else {
            setNeed(.fullDiskAccess)
            return
        }
        if accessNeed == .fullDiskAccess { setNeed(nil) }
        for (file, _) in files {
            if let card = waiting.first {
                waiting.removeFirst()
                let moved = await Task.detached(priority: .userInitiated) {
                    Self.moveOriginal(file, into: Self.tempFolder)
                }.value
                if moved == nil {
                    leftFiles.insert(file.path)
                }
                if pending.contains(where: { $0.placeholder == card.placeholder }) {
                    if let moved {
                        earlyOriginals[card.placeholder] = moved
                    } else {
                        pending.removeAll { $0.placeholder == card.placeholder }
                    }
                } else {
                    let attached = onOriginal?(card.placeholder, moved) ?? false
                    // 이동 도중 카드가 거절·삭제됐으면 원본을 저장 폴더로 즉시 되돌려 유실을 막는다.
                    if !attached, let moved {
                        if let restored = Self.moveOriginal(moved, into: folder) {
                            leftFiles.insert(restored.path)
                        }
                    }
                }
            } else if (availableSlots?() ?? 0) - pending.count > 0 {
                // 썸네일을 놓쳤거나 마크업 뒤 저장됐다. 빈자리가 있으면 날지 않고 바로 넣는다.
                let moved = await Task.detached(priority: .userInitiated) {
                    Self.moveOriginal(file, into: Self.tempFolder)
                }.value
                if let moved {
                    let accepted = onDirect?(moved) ?? false
                    if !accepted, let restored = Self.moveOriginal(moved, into: folder) {
                        leftFiles.insert(restored.path)
                    }
                } else {
                    leftFiles.insert(file.path)
                }
            } else {
                leftFiles.insert(file.path)
            }
        }
        // macOS는 썸네일이 닫힐 때 저장하고, 마크업 창도 `screencaptureui` 안에 뜬다.
        // 꺼지고 3초가 지나도 원본이 없으면 더는 오지 않는다. 빈 카드를 30초나 두지 않는다.
        if pollTask == nil, let ended = captureUIEndedAt, Date().timeIntervalSince(ended) >= 3 {
            let flown = waiting.filter { card in !pending.contains { $0.placeholder == card.placeholder } }
            waiting.removeAll { card in flown.contains { $0.placeholder == card.placeholder } }
            flown.forEach { _ = onOriginal?($0.placeholder, nil) }
        }
    }

    private struct SeenThumbnail {
        let rect: CGRect
        let fingerprint: [UInt8]
        let seenAt: Date
    }

    private struct PendingCapture {
        let placeholder: URL
        let thumbnail: ROICapture
        let screenFrame: CGRect
        let scale: CGFloat
        let readyAt: ContinuousClock.Instant
    }

    private struct WaitingCard {
        let placeholder: URL
        let seenAt: Date
    }

    private struct ROICapture {
        let image: CGImage
        /// 화면 왼쪽 위가 원점인 썸네일 위치 (pt).
        let localRect: CGRect
        /// 16x16 RGB 지문. 전체적으로 비슷해도 일부가 바뀐 썸네일을 구분한다.
        let fingerprint: [UInt8]
    }

    /// 전체 화면 오버레이 창에서 우측 하단 35%x35% 영역만 캡처해, 불투명한 썸네일 직사각형을 찾아 잘라낸다.
    private static func captureThumbnailROI(window: SCWindow, scale: CGFloat) async -> ROICapture? {
        let frame = window.frame
        let roi = CGRect(
            x: (frame.width * 0.65).rounded(.down),
            y: (frame.height * 0.65).rounded(.down),
            width: (frame.width * 0.35).rounded(.up),
            height: (frame.height * 0.35).rounded(.up)
        )
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        config.sourceRect = roi
        config.width = max(1, Int((roi.width * scale).rounded()))
        config.height = max(1, Int((roi.height * scale).rounded()))
        config.showsCursor = false
        config.scalesToFit = true
        config.ignoreShadowsSingleWindow = true

        guard let roiImage = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else {
            return nil
        }
        return await Task.detached(priority: .userInitiated) {
            Self.extractThumbnail(from: roiImage, roi: roi, scale: scale)
        }.value
    }

    /// 우측 하단 ROI 이미지에서 완전 불투명한 썸네일 직사각형 영역만 찾아 크롭한다.
    /// 반투명 드래그 선택 박스나 얇은 크로스헤어 선은 알파·채움률 조건으로 걸러진다.
    private nonisolated static func extractThumbnail(from image: CGImage, roi: CGRect, scale: CGFloat) -> ROICapture? {
        let width = image.width
        let height = image.height
        guard width > 16, height > 16 else { return nil }

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: space,
            bitmapInfo: bitmapInfo
        ) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        var minX = width
        var minY = height
        var maxX = 0
        var maxY = 0
        var opaqueCount = 0

        for y in 0..<height {
            let row = y * width * 4
            for x in 0..<width {
                if pixels[row + x * 4 + 3] > 230 {
                    opaqueCount += 1
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }

        let boxW = maxX - minX + 1
        let boxH = maxY - minY + 1
        guard maxX > minX, maxY > minY else { return nil }

        let ptW = CGFloat(boxW) / scale
        let ptH = CGFloat(boxH) / scale
        // macOS 플로팅 썸네일 크기 범위 및 직사각형 채움률(드래그 선택 테두리 제외).
        guard ptW >= 55, ptW <= 290, ptH >= 45, ptH <= 230 else { return nil }
        let fillRatio = Double(opaqueCount) / Double(boxW * boxH)
        guard fillRatio >= 0.72 else { return nil }

        // 썸네일 외곽의 얇은 흰 테두리(약 1.5pt)를 안쪽으로 살짝 정리한다.
        let inset = min(Int((1.5 * scale).rounded()), boxW / 20, boxH / 20)
        let cropRect = CGRect(
            x: minX + inset,
            y: minY + inset,
            width: boxW - inset * 2,
            height: boxH - inset * 2
        )
        guard cropRect.width >= 20, cropRect.height >= 20,
              let cropped = image.cropping(to: cropRect) else { return nil }

        let localRect = CGRect(
            x: roi.minX + CGFloat(minX) / scale,
            y: roi.minY + CGFloat(minY) / scale,
            width: ptW,
            height: ptH
        )
        let fingerprint = makeFingerprint(pixels: pixels, stride: width * 4, rect: cropRect)
        return ROICapture(image: cropped, localRect: localRect, fingerprint: fingerprint)
    }

    private nonisolated static func makeFingerprint(pixels: [UInt8], stride: Int, rect: CGRect) -> [UInt8] {
        var out: [UInt8] = []
        let samples = 16
        out.reserveCapacity(samples * samples * 3)
        for gy in 0..<samples {
            let y = Int(rect.minY + (CGFloat(gy) + 0.5) / CGFloat(samples) * rect.height)
            let row = y * stride
            for gx in 0..<samples {
                let x = Int(rect.minX + (CGFloat(gx) + 0.5) / CGFloat(samples) * rect.width)
                let i = row + x * 4
                out.append(contentsOf: pixels[i..<(i + 3)])
            }
        }
        return out
    }

    private static func isSimilar(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count, !a.isEmpty else { return false }
        var different = 0
        for i in a.indices where abs(Int(a[i]) - Int(b[i])) > 12 {
            different += 1
            if different >= 6 { return false }
        }
        return true
    }

    /// `SCWindow.frame`(주 화면 왼쪽 위 원점)에 대응하는 `NSScreen`을 찾는다.
    private static func screen(matching windowFrame: CGRect) -> NSScreen? {
        let screens = NSScreen.screens
        let primaryHeight = screens.first?.frame.height ?? 0
        let mid = CGPoint(x: windowFrame.midX, y: windowFrame.midY)
        return screens.first { screen in
            let topLeft = CGRect(
                x: screen.frame.minX,
                y: primaryHeight - screen.frame.maxY,
                width: screen.frame.width,
                height: screen.frame.height
            )
            return topLeft.contains(mid)
        } ?? NSScreen.main ?? screens.first
    }

    /// macOS 스크린샷 저장 폴더. `location-screenshot`을 우선 읽고, 없으면 `location`, 기본은 데스크탑이다.
    nonisolated static func saveFolder() -> URL {
        let manager = FileManager.default
        let domain = "com.apple.screencapture" as CFString
        for key in ["location-screenshot", "location"] {
            guard let raw = CFPreferencesCopyAppValue(key as CFString, domain) as? String,
                  !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let path = (raw as NSString).expandingTildeInPath
            var isDirectory: ObjCBool = false
            if manager.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        return manager.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
    }

    /// `since` 뒤에 생긴, 다 써진 스크린샷 이미지 파일을 생긴 순서대로 준다. 폴더를 못 읽으면 `nil`이다.
    /// 아직 쓰는 중인 파일을 만나면 거기서 멈춘다. 순서가 어긋나면 짝이 틀린다.
    nonisolated static func newCaptures(in folder: URL, since: Date, excluding matched: Set<String>) -> [(url: URL, created: Date)]? {
        let keys: [URLResourceKey] = [.creationDateKey, .contentModificationDateKey, .isRegularFileKey, .contentTypeKey]
        let items: [URL]
        do {
            items = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        } catch CocoaError.fileReadNoSuchFile {
            return []
        } catch {
            return nil
        }
        let candidates = items.compactMap { url -> (url: URL, created: Date, values: URLResourceValues)? in
            guard !matched.contains(url.path),
                  let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true,
                  values.contentType?.conforms(to: .image) == true,
                  let created = values.creationDate, created >= since,
                  isScreenCapture(url) else { return nil }
            return (url, created, values)
        }.sorted { $0.created < $1.created }
        var ready: [(url: URL, created: Date)] = []
        for candidate in candidates {
            guard isCompleteImage(candidate.url) else { break }
            ready.append((candidate.url, candidate.created))
        }
        return ready
    }

    private nonisolated static func isScreenCapture(_ url: URL) -> Bool {
        url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            return getxattr(path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, 0) >= 0
        }
    }

    private nonisolated static func isCompleteImage(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > 0 else { return false }
        return CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
    }

    /// 원본을 이름 그대로 대상 폴더로 옮긴다. 다른 볼륨(외장 드라이브·iCloud 등)이면 복사 뒤 원본을 지운다.
    nonisolated static func moveOriginal(_ file: URL, into destination: URL) -> URL? {
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        let base = file.deletingPathExtension().lastPathComponent
        let ext = file.pathExtension
        var suffix = 0
        while suffix < 1000 {
            let name = suffix == 0 ? base : "\(base)-\(suffix)"
            let target = ext.isEmpty
                ? destination.appendingPathComponent(name)
                : destination.appendingPathComponent(name).appendingPathExtension(ext)
            do {
                try manager.moveItem(at: file, to: target)
                return target
            } catch CocoaError.fileWriteFileExists {
                suffix += 1
            } catch {
                // 다른 볼륨 간 moveItem 실패 시 복사 후 원본 삭제로 폴백한다.
                do {
                    try manager.copyItem(at: file, to: target)
                    do {
                        try manager.removeItem(at: file)
                        return target
                    } catch {
                        try? manager.removeItem(at: target)
                        return nil
                    }
                } catch CocoaError.fileWriteFileExists {
                    suffix += 1
                } catch {
                    return nil
                }
            }
        }
        return nil
    }

    /// 지난 실행에서 남은 임시 스크린샷 파일을 정리한다.
    private func cleanupStaleTempFiles() {
        let dir = Self.tempFolder
        Task.detached(priority: .utility) {
            let manager = FileManager.default
            guard let items = try? manager.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.creationDateKey],
                options: [.skipsHiddenFiles]
            ) else { return }
            let cutoff = Date().addingTimeInterval(-5 * 60)
            for item in items {
                let created = (try? item.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
                if created < cutoff {
                    try? manager.removeItem(at: item)
                }
            }
        }
    }
}

/// 기능이 켜져 있는 동안만 macOS 썸네일이 1초 뒤, 옆으로 밀려 나가는 모습 없이 닫히게 한다.
/// 닫힐 때 원본이 저장되기 때문이다. `screencaptureui`는 켜질 때 값을 읽는다.
/// 원래 값은 따로 적어 두었다가 끄거나 앱을 닫을 때 되돌린다.
enum ThumbnailTiming {
    private static let domain = "com.apple.screencaptureui" as CFString
    /// (macOS 설정 키, 원래 값을 적어 둘 키, 켜 둘 값)
    private static let settings: [(key: String, backup: String, value: Double)] = [
        ("thumbnailExpiration", "screenshotThumbnailExpirationBackup", 1),
        ("thumbnailDismissDuration", "screenshotThumbnailDismissBackup", 0),
    ]
    /// 원래 값이 없었다는 표시.
    private static let absent = -1.0

    static func shorten() {
        let defaults = UserDefaults.standard
        for setting in settings {
            let key = setting.key as CFString
            if defaults.object(forKey: setting.backup) == nil {
                let current = (CFPreferencesCopyAppValue(key, domain) as? NSNumber)?.doubleValue
                defaults.set(current ?? absent, forKey: setting.backup)
            }
            CFPreferencesSetAppValue(key, setting.value as CFNumber, domain)
        }
        CFPreferencesAppSynchronize(domain)
    }

    static func restore() {
        let defaults = UserDefaults.standard
        for setting in settings {
            guard let saved = defaults.object(forKey: setting.backup) as? Double else { continue }
            CFPreferencesSetAppValue(setting.key as CFString, saved < 0 ? nil : saved as CFNumber, domain)
            defaults.removeObject(forKey: setting.backup)
        }
        CFPreferencesAppSynchronize(domain)
    }
}
