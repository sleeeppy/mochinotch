import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 방금 찍은 스크린샷. 우측 하단 썸네일이 등장하고 1초 뒤에 바로 온다.
struct CapturedScreenshot: Equatable {
    let url: URL
    /// 찍은 영역. 화면 왼쪽 위가 원점인 전역 좌표다. 없을 수 있다.
    let globalRect: CGRect?
}

/// 스크린샷 저장 폴더와 macOS 썸네일 임시 폴더(`TemporaryItems/NSIRD_screencaptureui_*`)를 함께 지켜본다.
/// 썸네일이 뜨는 순간 임시 폴더에 이미지가 먼저 쓰이므로, 썸네일이 사라질 때까지 기다리지 않고
/// 1초 뒤에 바로 노치로 보낸다. 나중에 최종 폴더로 옮겨지면 중복 없이 주소만 이어 준다.
/// 콜백은 메인 스레드에서 온다.
final class ScreenshotWatcher {
    var onCapture: ((CapturedScreenshot) -> Void)?
    /// 임시 스크린샷이 최종 폴더의 파일로 확정되었을 때 (`oldURL`, `newURL`).
    var onFinalize: ((URL, URL) -> Void)?
    /// 사용자가 썸네일에서 삭제해 최종 파일이 생기지 않았을 때 (`oldURL`).
    var onDiscard: ((URL) -> Void)?
    /// 저장 폴더를 읽지 못하면 `true`. 데스크탑·문서 폴더는 처음 한 번 허락을 받아야 읽힌다.
    var onAccessChange: ((Bool) -> Void)?

    private var source: DispatchSourceFileSystemObject?
    private var tempSource: DispatchSourceFileSystemObject?
    private var folder: URL?
    private var tempRoot: URL?
    private var known: Set<String> = []
    private var knownTempDirs: Set<String> = []
    /// 임시 위치에서 먼저 잡아 날린 항목. `최종 파일명 -> 임시 URL`.
    private var pendingTemp: [String: URL] = [:]
    /// 쓰기 완료를 기다리거나 1초 출발 대기 중인 파일 경로.
    private var inFlight: Set<String> = []
    /// 새 `NSIRD_screencaptureui_*` 폴더 안에서 파일 생성을 지켜보는 중.
    private var watchingTempDirs: Set<String> = []
    private var rebindTimer: Timer?
    private var scanWork: DispatchWorkItem?
    private var tempScanWork: DispatchWorkItem?
    private(set) var accessDenied = false

    /// 우측 하단에 썸네일이 등장한 뒤 모션을 시작하기까지의 간격.
    private static let launchDelay: TimeInterval = 1.0
    private static let tempDirPrefix = "NSIRD_screencapture"
    private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "tif", "webp", "gif"]

    var isRunning: Bool { rebindTimer != nil }

    func start() {
        guard rebindTimer == nil else { return }
        bind(Self.currentFolder())
        bindTempItems()
        // 저장 위치는 ⌘⇧5에서 언제든 바뀐다. 알림이 따로 없어 가끔 다시 읽는다.
        let timer = Timer(timeInterval: 8, repeats: true) { [weak self] _ in
            guard let self else { return }
            let current = Self.currentFolder()
            if current != self.folder || self.source == nil {
                self.bind(current)
            }
            if self.tempSource == nil {
                self.bindTempItems()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        rebindTimer = timer
    }

    func stop() {
        rebindTimer?.invalidate()
        rebindTimer = nil
        scanWork?.cancel()
        scanWork = nil
        tempScanWork?.cancel()
        tempScanWork = nil
        source?.cancel()
        source = nil
        tempSource?.cancel()
        tempSource = nil
        folder = nil
        tempRoot = nil
        known = []
        knownTempDirs = []
        pendingTemp = [:]
        inFlight = []
        watchingTempDirs = []
    }

    /// `com.apple.screencapture`의 저장 위치. 비어 있거나 없는 폴더면 데스크탑이다.
    static func currentFolder() -> URL {
        let defaults = UserDefaults(suiteName: "com.apple.screencapture")
        let raw = defaults?.string(forKey: "location-screenshot") ?? defaults?.string(forKey: "location")
        if let raw, !raw.isEmpty {
            let path = (raw as NSString).expandingTildeInPath
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
    }

    /// macOS `screencaptureui`가 썸네일을 띄우는 동안 임시 파일을 두는 `TemporaryItems` 폴더.
    static func temporaryItemsFolder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("TemporaryItems", isDirectory: true)
    }

    private func bind(_ url: URL) {
        source?.cancel()
        source = nil
        folder = url
        guard let names = listing(url) else {
            setDenied(true)
            return
        }
        setDenied(false)
        known = names
        let descriptor = open(url.path, O_EVTONLY)
        guard descriptor >= 0 else {
            setDenied(true)
            return
        }
        let watch = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .rename, .link],
            queue: .main
        )
        watch.setEventHandler { [weak self] in
            self?.scheduleScan()
        }
        watch.setCancelHandler {
            close(descriptor)
        }
        watch.resume()
        source = watch
    }

    private func bindTempItems() {
        tempSource?.cancel()
        tempSource = nil
        let root = Self.temporaryItemsFolder()
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        tempRoot = root
        knownTempDirs = tempDirListing(root)
        let descriptor = open(root.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let watch = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .rename, .link],
            queue: .main
        )
        watch.setEventHandler { [weak self] in
            self?.scheduleTempScan()
        }
        watch.setCancelHandler {
            close(descriptor)
        }
        watch.resume()
        tempSource = watch
    }

    private func setDenied(_ denied: Bool) {
        guard accessDenied != denied else { return }
        accessDenied = denied
        onAccessChange?(denied)
    }

    /// 파일 시스템 이벤트가 연달아 들어오므로 짧게 모아 한 번 훑는다.
    private func scheduleScan() {
        scanWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.scan() }
        scanWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
    }

    private func scheduleTempScan() {
        tempScanWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.scanTempItems() }
        tempScanWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04, execute: work)
    }

    /// `TemporaryItems`에 새 `NSIRD_screencaptureui_*` 폴더가 생기면 그 안의 스크린샷을 즉시 잡는다.
    private func scanTempItems() {
        guard let tempRoot else { return }
        let current = tempDirListing(tempRoot)
        let added = current.subtracting(knownTempDirs).sorted()
        let removed = knownTempDirs.subtracting(current)
        knownTempDirs = current

        for dirName in added {
            guard !watchingTempDirs.contains(dirName) else { continue }
            watchingTempDirs.insert(dirName)
            let dirURL = tempRoot.appendingPathComponent(dirName, isDirectory: true)
            pollTempDirectory(dirURL, dirName: dirName, attempt: 0)
        }

        // 임시 폴더가 사라졌는데 대응하는 최종 파일이 아직 안 생겼으면, 삭제 취소인지 잠깐 확인한다.
        for dirName in removed {
            let dirPath = tempRoot.appendingPathComponent(dirName, isDirectory: true).path
            let matches = pendingTemp.filter { $0.value.deletingLastPathComponent().path == dirPath }
            for (finalName, tempURL) in matches {
                checkTempResolution(finalName: finalName, tempURL: tempURL)
            }
        }
    }

    private func pollTempDirectory(_ dirURL: URL, dirName: String, attempt: Int) {
        guard isRunning else {
            watchingTempDirs.remove(dirName)
            return
        }
        if let files = try? FileManager.default.contentsOfDirectory(atPath: dirURL.path) {
            let candidates = files.filter(Self.isImageCandidate).sorted()
            if let fileName = candidates.first {
                let fileURL = dirURL.appendingPathComponent(fileName)
                let key = fileURL.path
                if !inFlight.contains(key) {
                    inFlight.insert(key)
                    watchingTempDirs.remove(dirName)
                    let finalName = fileName.hasPrefix(".") ? String(fileName.dropFirst()) : fileName
                    waitUntilReady(url: fileURL, finalName: finalName, fromTemp: true, attempt: 0)
                    return
                }
            }
        }
        guard attempt < 25, FileManager.default.fileExists(atPath: dirURL.path) else {
            watchingTempDirs.remove(dirName)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
            self?.pollTempDirectory(dirURL, dirName: dirName, attempt: attempt + 1)
        }
    }

    private func scan() {
        guard let folder, let names = listing(folder) else { return }
        let added = names.subtracting(known).sorted()
        let removed = known.subtracting(names)
        known = names

        // 1. 새로 생긴 일반 파일 중, 먼저 임시 위치에서 잡았던 것이 확정된 경우를 먼저 이어 준다.
        for name in added where !name.hasPrefix(".") {
            let finalURL = folder.appendingPathComponent(name)
            if let tempURL = pendingTemp.removeValue(forKey: name) {
                onFinalize?(tempURL, finalURL)
                continue
            }
            let key = finalURL.path
            guard !inFlight.contains(key) else { continue }
            inFlight.insert(key)
            waitUntilReady(url: finalURL, finalName: name, fromTemp: false, attempt: 0)
        }

        // 2. 구버전 macOS처럼 저장 폴더에 숨김 임시 파일(`.스크린샷 ...png`)이 직접 생기는 경우도 같이 지원한다.
        for name in added where name.hasPrefix(".") {
            let finalName = String(name.dropFirst())
            let hiddenURL = folder.appendingPathComponent(name)
            let key = hiddenURL.path
            guard !finalName.isEmpty,
                  pendingTemp[finalName] == nil,
                  !inFlight.contains(key) else { continue }
            inFlight.insert(key)
            waitUntilReady(url: hiddenURL, finalName: finalName, fromTemp: true, attempt: 0)
        }

        // 3. 저장 폴더의 숨김 파일이 사라졌을 때 삭제 취소인지 확인한다.
        for name in removed where name.hasPrefix(".") {
            let finalName = String(name.dropFirst())
            guard let tempURL = pendingTemp[finalName],
                  tempURL.deletingLastPathComponent() == folder else { continue }
            checkTempResolution(finalName: finalName, tempURL: tempURL)
        }
    }

    private func checkTempResolution(finalName: String, tempURL: URL) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self, self.pendingTemp[finalName] == tempURL else { return }
            self.pendingTemp.removeValue(forKey: finalName)
            if let folder = self.folder {
                let finalURL = folder.appendingPathComponent(finalName)
                if FileManager.default.fileExists(atPath: finalURL.path) {
                    self.onFinalize?(tempURL, finalURL)
                    return
                }
            }
            self.onDiscard?(tempURL)
        }
    }

    /// 파일이 완전히 쓰이고 이미지로 읽힐 때까지 확인한 뒤, 1초 후 바로 모션을 시작한다.
    private func waitUntilReady(url: URL, finalName: String, fromTemp: Bool, attempt: Int) {
        let key = url.path
        guard isRunning else {
            inFlight.remove(key)
            return
        }
        let now = Date()
        if Self.isReadableScreenshot(url, now: now, requireXattr: !fromTemp) {
            if fromTemp {
                pendingTemp[finalName] = url
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.launchDelay) { [weak self] in
                guard let self, self.isRunning else { return }
                self.inFlight.remove(key)
                if fromTemp {
                    if let folder = self.folder {
                        let finalURL = folder.appendingPathComponent(finalName)
                        if FileManager.default.fileExists(atPath: finalURL.path) {
                            // 1초 기다리는 사이에 이미 최종 폴더로 옮겨졌으면 최종 주소로 바로 보낸다.
                            self.pendingTemp.removeValue(forKey: finalName)
                            self.onCapture?(CapturedScreenshot(url: finalURL, globalRect: Self.captureRect(finalURL)))
                            return
                        }
                    }
                    guard FileManager.default.fileExists(atPath: url.path) else {
                        self.pendingTemp.removeValue(forKey: finalName)
                        return
                    }
                } else {
                    guard FileManager.default.fileExists(atPath: url.path) else { return }
                }
                self.onCapture?(CapturedScreenshot(url: url, globalRect: Self.captureRect(url)))
            }
            return
        }
        // 아직 디스크에 쓰는 중이면 짧게 다시 확인한다. 최대 약 1초.
        guard attempt < 20, FileManager.default.fileExists(atPath: url.path) else {
            inFlight.remove(key)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.waitUntilReady(url: url, finalName: finalName, fromTemp: fromTemp, attempt: attempt + 1)
        }
    }

    private func listing(_ url: URL) -> Set<String>? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { return nil }
        return Set(names.filter(Self.isImageCandidate))
    }

    private func tempDirListing(_ root: URL) -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return Set(names.filter { $0.hasPrefix(Self.tempDirPrefix) })
    }

    private static func isImageCandidate(_ name: String) -> Bool {
        let base = name.hasPrefix(".") ? String(name.dropFirst()) : name
        guard !base.isEmpty, !base.hasPrefix(".") else { return false }
        let ext = (base as NSString).pathExtension.lowercased()
        return imageExtensions.contains(ext)
    }

    private static func isReadableScreenshot(_ url: URL, now: Date, requireXattr: Bool) -> Bool {
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentTypeKey, .isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true,
              (values?.fileSize ?? 0) > 0,
              let type = values?.contentType, type.conforms(to: .image) else { return false }
        // 다른 곳에서 옮겨 온 옛 스크린샷은 붙이지 않는다.
        if let created = values?.creationDate, now.timeIntervalSince(created) > 90 { return false }
        if requireXattr, getxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, 0) < 0 {
            return false
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = props[kCGImagePropertyPixelHeight] as? Int, height > 0 else { return false }
        return true
    }

    private static func captureRect(_ url: URL) -> CGRect? {
        let name = "com.apple.metadata:kMDItemScreenCaptureGlobalRect"
        let length = getxattr(url.path, name, nil, 0, 0, 0)
        guard length > 0 else { return nil }
        var data = Data(count: length)
        let read = data.withUnsafeMutableBytes { buffer in
            getxattr(url.path, name, buffer.baseAddress, length, 0, 0)
        }
        guard read == length,
              let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [NSNumber],
              values.count == 4 else { return nil }
        return CGRect(
            x: values[0].doubleValue,
            y: values[1].doubleValue,
            width: values[2].doubleValue,
            height: values[3].doubleValue
        )
    }
}
