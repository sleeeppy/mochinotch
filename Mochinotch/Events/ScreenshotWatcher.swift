import AppKit
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

/// 방금 찍은 스크린샷. 우측 하단 썸네일이 등장한 뒤 1초 후 임시 폴더에 저장해 전달한다.
struct CapturedScreenshot: Equatable {
    let url: URL
    /// 썸네일이 떠 있던 화면의 전체 프레임 (Cocoa 좌표).
    let screenFrame: CGRect
    /// 해당 화면 내 썸네일 위치 (왼쪽 위가 원점).
    let thumbnailRect: CGRect
    /// 미리 읽어 둔 썸네일 이미지.
    let preview: NSImage?
}

/// macOS `screencaptureui`가 화면 전체 투명 오버레이(`layer == 24`)의 우측 하단에 띄우는
/// 플로팅 썸네일 레이어를 감지한다.
/// 썸네일이 등장하자마자 1초 뒤에 그 영역만 캡처해 앱 임시 폴더에 저장하고 노치로 보낸다.
/// 스크린샷 저장 폴더(`~/Desktop` 등)는 감시하지 않으며, 노치 맡기기도 임시 폴더 파일만 들고 있는다.
@MainActor
final class ScreenshotWatcher {
    var onCapture: ((CapturedScreenshot) -> Void)?
    /// 화면 기록 권한이 꺼져 있어 썸네일을 캡처할 수 없으면 `true`.
    var onAccessChange: ((Bool) -> Void)?

    private var launchObserver: NSObjectProtocol?
    private var terminateObserver: NSObjectProtocol?
    /// `screencaptureui`는 `LSUIElement`라 실행 알림이 누락될 수 있어 가볍게 주기 확인한다.
    private var watchTimer: Timer?
    private var pollTask: Task<Void, Never>?
    private var captureTasks: [CGWindowID: Task<Void, Never>] = [:]
    /// 창별로 지금 화면에 떠 있는 썸네일을 이미 처리했는지(및 간단한 이미지 지문).
    private var handledFingerprint: [CGWindowID: [UInt8]] = [:]
    private(set) var accessDenied = false
    private(set) var isRunning = false

    /// 우측 하단에 썸네일이 등장한 뒤 모션을 시작하기까지의 대기 시간.
    private static let launchDelay: Duration = .seconds(1.0)
    nonisolated private static let uiBundleID = "com.apple.screencaptureui"

    /// 앱이 임시로 스크린샷을 보관하는 폴더.
    static var tempFolder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("mochinotch-shelf", isDirectory: true)
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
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
        watchTimer?.invalidate()
        watchTimer = nil
        let center = NSWorkspace.shared.notificationCenter
        if let launchObserver { center.removeObserver(launchObserver) }
        if let terminateObserver { center.removeObserver(terminateObserver) }
        launchObserver = nil
        terminateObserver = nil
        endPolling()
        setDenied(false)
    }

    func refreshAccess() {
        setDenied(!CGPreflightScreenCaptureAccess())
    }

    private func setDenied(_ denied: Bool) {
        guard accessDenied != denied else { return }
        accessDenied = denied
        onAccessChange?(denied)
    }

    private static func isCaptureUIRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: uiBundleID).isEmpty
    }

    private func beginPolling() {
        guard isRunning, pollTask == nil else { return }
        pollTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, self.isRunning {
                if !Self.isCaptureUIRunning() {
                    self.endPolling()
                    return
                }
                await self.probeOnce()
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
    }

    private func endPolling() {
        pollTask?.cancel()
        pollTask = nil
        captureTasks.values.forEach { $0.cancel() }
        captureTasks.removeAll()
        handledFingerprint.removeAll()
    }

    /// `screencaptureui`의 전체 화면 오버레이 창 우측 하단에 썸네일이 등장했는지 확인한다.
    private func probeOnce() async {
        guard CGPreflightScreenCaptureAccess() else {
            setDenied(true)
            return
        }
        setDenied(false)

        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else {
            return
        }
        let overlayWindows = content.windows.filter {
            $0.owningApplication?.bundleIdentifier == Self.uiBundleID
                && $0.isOnScreen
                && $0.frame.width >= 400
                && $0.frame.height >= 300
        }
        let activeIDs = Set(overlayWindows.map(\.windowID))
        handledFingerprint = handledFingerprint.filter { activeIDs.contains($0.key) }

        for window in overlayWindows {
            let wid = window.windowID
            guard captureTasks[wid] == nil else { continue }
            guard let probe = await Self.captureThumbnailROI(window: window, scale: 1) else {
                handledFingerprint.removeValue(forKey: wid)
                continue
            }
            if let prev = handledFingerprint[wid], Self.isSimilar(prev, probe.fingerprint) {
                continue
            }
            // 우측 하단에 새 썸네일이 막 등장했다. 이 시점부터 정확히 1초 뒤에 본 캡처 후 모션을 시작한다.
            handledFingerprint[wid] = probe.fingerprint
            scheduleFinalCapture(windowID: wid)
        }
    }

    private func scheduleFinalCapture(windowID: CGWindowID) {
        captureTasks[windowID]?.cancel()
        captureTasks[windowID] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.launchDelay)
            guard let self, !Task.isCancelled, self.isRunning else { return }
            defer { self.captureTasks.removeValue(forKey: windowID) }
            guard CGPreflightScreenCaptureAccess(),
                  let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
                  let window = content.windows.first(where: { $0.windowID == windowID && $0.isOnScreen }) else {
                return
            }
            let screen = Self.screen(matching: window.frame)
            let scale = max(1, screen?.backingScaleFactor ?? 2)
            guard let captured = await Self.captureThumbnailROI(window: window, scale: scale) else {
                return
            }
            // 1초 사이에 썸네일 내용이 완전히 정착된 뒤의 지문으로 갱신해 중복 발동을 막는다.
            self.handledFingerprint[windowID] = captured.fingerprint

            let croppedImage = captured.image
            let saved: URL? = await Task.detached(priority: .userInitiated) {
                Self.saveToTempFolder(croppedImage)
            }.value
            guard let url = saved, self.isRunning else { return }

            let preview = NSImage(
                cgImage: croppedImage,
                size: NSSize(
                    width: CGFloat(croppedImage.width) / scale,
                    height: CGFloat(croppedImage.height) / scale
                )
            )
            let screenFrame = screen?.frame ?? CGRect(origin: .zero, size: window.frame.size)
            let canDismiss = !content.windows.contains {
                $0.owningApplication?.bundleIdentifier == Self.uiBundleID
                    && $0.windowID != windowID
                    && $0.isOnScreen
                    && $0.frame.width > 340
                    && $0.frame.height > 200
            }
            self.onCapture?(CapturedScreenshot(
                url: url,
                screenFrame: screenFrame,
                thumbnailRect: captured.localRect,
                preview: preview
            ))
            if canDismiss {
                // 날아가는 카드가 같은 자리에 그려진 직후(1~2프레임 뒤) 뒤의 시스템 썸네일을 걷는다.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(30))
                    Self.dismissThumbnailUI()
                }
            }
        }
    }

    /// 우측 하단 시스템 썸네일 UI를 닫는다. 마크업 창 등이 없을 때만 부른다.
    private static func dismissThumbnailUI() {
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: uiBundleID) {
            app.terminate()
        }
    }

    private struct ROICapture {
        let image: CGImage
        /// 화면 왼쪽 위가 원점인 썸네일 위치 (pt).
        let localRect: CGRect
        /// 8x8 밝기 지문. 같은 썸네일을 두 번 잡지 않기 위해 비교한다.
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
        out.reserveCapacity(64)
        for gy in 0..<8 {
            let y = Int(rect.minY + (CGFloat(gy) + 0.5) / 8 * rect.height)
            let row = y * stride
            for gx in 0..<8 {
                let x = Int(rect.minX + (CGFloat(gx) + 0.5) / 8 * rect.width)
                let i = row + x * 4
                let luma = (Int(pixels[i]) * 77 + Int(pixels[i + 1]) * 150 + Int(pixels[i + 2]) * 29) >> 8
                out.append(UInt8(min(255, max(0, luma))))
            }
        }
        return out
    }

    private static func isSimilar(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count, !a.isEmpty else { return false }
        var diff = 0
        for i in a.indices {
            diff += abs(Int(a[i]) - Int(b[i]))
        }
        return Double(diff) / Double(a.count) < 12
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

    private nonisolated static func saveToTempFolder(_ image: CGImage) -> URL? {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mochinotch-shelf", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let base = "스크린샷 \(formatter.string(from: Date()))"
        var url = dir.appendingPathComponent("\(base).png")
        var suffix = 1
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(base)-\(suffix).png")
            suffix += 1
        }
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return url
    }

    /// 지난 실행에서 남은 오래된 임시 스크린샷(24시간 이상)을 정리한다.
    private func cleanupStaleTempFiles() {
        let dir = Self.tempFolder
        Task.detached(priority: .utility) {
            let manager = FileManager.default
            guard let items = try? manager.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.creationDateKey],
                options: [.skipsHiddenFiles]
            ) else { return }
            let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
            for item in items {
                let created = (try? item.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
                if created < cutoff {
                    try? manager.removeItem(at: item)
                }
            }
        }
    }
}
