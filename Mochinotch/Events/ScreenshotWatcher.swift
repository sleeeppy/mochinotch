import AppKit
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

/// 방금 찍은 스크린샷의 임시 파일과 우측 하단 썸네일.
struct CapturedScreenshot {
    let url: URL
    /// 썸네일이 떠 있던 화면의 전체 프레임 (Cocoa 좌표).
    let screenFrame: CGRect
    /// 해당 화면 내 썸네일 위치 (왼쪽 위가 원점).
    let thumbnailRect: CGRect
    /// 미리 읽어 둔 썸네일 이미지.
    let preview: NSImage
}

/// macOS `screencaptureui`가 화면 전체 투명 오버레이(`layer == 24`)의 우측 하단에 띄우는
/// 플로팅 썸네일 레이어를 감지한다.
/// 화면에 등장한 썸네일을 즉시 복사해, 새 썸네일이 같은 창에 떠도 하나씩 노치로 보낸다.
/// 스크린샷 저장 폴더(`~/Desktop` 등)는 감시하지 않으며, 노치 맡기기도 임시 폴더 파일만 들고 있는다.
@MainActor
final class ScreenshotWatcher {
    var availableSlots: (() -> Int)?
    var onCapture: ((CapturedScreenshot) -> Bool)?
    /// 화면 기록 권한이 꺼져 있어 썸네일을 캡처할 수 없으면 `true`.
    var onAccessChange: ((Bool) -> Void)?

    private var launchObserver: NSObjectProtocol?
    private var terminateObserver: NSObjectProtocol?
    /// `screencaptureui`는 `LSUIElement`라 실행 알림이 누락될 수 있어 가볍게 주기 확인한다.
    private var watchTimer: Timer?
    private var pollTask: Task<Void, Never>?
    private var deliveryTask: Task<Void, Never>?
    private var pending: [PendingCapture] = []
    private var observed: [CGWindowID: ObservedThumbnail] = [:]
    private var dismissible: [CGWindowID: UUID] = [:]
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
        deliveryTask?.cancel()
        deliveryTask = nil
        pending.removeAll()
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
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }

    private func endPolling() {
        pollTask?.cancel()
        pollTask = nil
        observed.removeAll()
        dismissible.removeAll()
    }

    /// `screencaptureui`의 전체 화면 오버레이 창 우측 하단에 썸네일이 등장했는지 확인한다.
    private func probeOnce() async {
        guard CGPreflightScreenCaptureAccess() else {
            setDenied(true)
            return
        }
        setDenied(false)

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
        dismissible = dismissible.filter { activeIDs.contains($0.key) }

        for window in overlayWindows {
            let wid = window.windowID
            let screen = Self.screen(matching: window.frame)
            let scale = max(1, screen?.backingScaleFactor ?? 2)
            let probe = await Self.captureThumbnailROI(window: window, scale: scale)
            guard !Task.isCancelled else { return }
            guard let probe else {
                observed.removeValue(forKey: wid)
                dismissible.removeValue(forKey: wid)
                continue
            }
            let screenFrame = screen?.frame ?? CGRect(origin: .zero, size: window.frame.size)
            if recordThumbnail(probe, windowID: wid, screenFrame: screenFrame, scale: scale) {
                dismissThumbnail(window, in: content.windows)
            }
        }
    }

    /// 새 썸네일은 대기열에 넣는다. 이미 노치에서 받은 경우에만 시스템 썸네일을 닫아도 된다.
    private func recordThumbnail(_ probe: ROICapture, windowID: CGWindowID, screenFrame: CGRect, scale: CGFloat) -> Bool {
        if let previous = observed[windowID], Self.isSimilar(previous.fingerprint, probe.fingerprint) {
            return dismissible.removeValue(forKey: windowID) == previous.id && pending.isEmpty
                && previous.fingerprint == probe.fingerprint
        }
        let thumbnail = ObservedThumbnail(id: UUID(), fingerprint: probe.fingerprint)
        observed[windowID] = thumbnail
        dismissible.removeValue(forKey: windowID)
        // 자리가 나더라도 이미 지나친 썸네일을 다시 맡기지 않는다.
        guard pending.count < (availableSlots?() ?? 0) else { return false }
        pending.append(PendingCapture(
            id: thumbnail.id,
            windowID: windowID,
            thumbnail: probe,
            screenFrame: screenFrame,
            scale: scale,
            readyAt: ContinuousClock.now.advanced(by: Self.launchDelay)
        ))
        if deliveryTask == nil {
            deliveryTask = Task { [weak self] in await self?.deliverCaptures() }
        }
        return false
    }

    private func deliverCaptures() async {
        let clock = ContinuousClock()
        while let capture = pending.first {
            do { try await clock.sleep(until: capture.readyAt) } catch { return }
            guard !Task.isCancelled else { return }
            guard (availableSlots?() ?? 0) > 0 else {
                pending.removeFirst()
                continue
            }
            let croppedImage = capture.thumbnail.image
            let saved: URL? = await Task.detached(priority: .userInitiated) {
                Self.saveToTempFolder(croppedImage)
            }.value
            guard !Task.isCancelled else {
                if let saved { try? FileManager.default.removeItem(at: saved) }
                return
            }
            pending.removeFirst()
            guard let url = saved else { continue }

            let preview = NSImage(
                cgImage: croppedImage,
                size: NSSize(
                    width: CGFloat(croppedImage.width) / capture.scale,
                    height: CGFloat(croppedImage.height) / capture.scale
                )
            )
            let accepted = onCapture?(CapturedScreenshot(
                url: url,
                screenFrame: capture.screenFrame,
                thumbnailRect: capture.thumbnail.localRect,
                preview: preview
            )) ?? false
            if !accepted {
                try? FileManager.default.removeItem(at: url)
            } else if observed[capture.windowID]?.id == capture.id {
                // 다음 화면에서 여전히 같은 썸네일일 때만 시스템 UI를 닫는다.
                dismissible[capture.windowID] = capture.id
            }
        }
        deliveryTask = nil
    }

    /// 다른 썸네일이나 마크업 창이 있으면 캡처 UI를 그대로 둔다.
    private func dismissThumbnail(_ window: SCWindow, in windows: [SCWindow]) {
        guard let processID = window.owningApplication?.processID,
              !windows.contains(where: {
                  $0.owningApplication?.processID == processID && $0.windowID != window.windowID
                      && $0.isOnScreen && $0.frame.width > 340 && $0.frame.height > 200
              }) else { return }
        NSRunningApplication(processIdentifier: processID)?.terminate()
    }

    private struct ObservedThumbnail {
        let id: UUID
        let fingerprint: [UInt8]
    }

    private struct PendingCapture {
        let id: UUID
        let windowID: CGWindowID
        let thumbnail: ROICapture
        let screenFrame: CGRect
        let scale: CGFloat
        let readyAt: ContinuousClock.Instant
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

    private nonisolated static func saveToTempFolder(_ image: CGImage) -> URL? {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mochinotch-shelf", isDirectory: true)
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let base = "스크린샷 \(formatter.string(from: Date()))"
        var suffix = 0
        while true {
            let name = suffix == 0 ? base : "\(base)-\(suffix)"
            let url = dir.appendingPathComponent("\(name).png")
            do {
                try (data as Data).write(to: url, options: .withoutOverwriting)
                return url
            } catch CocoaError.fileWriteFileExists {
                suffix += 1
            } catch {
                return nil
            }
        }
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
