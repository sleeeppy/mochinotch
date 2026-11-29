import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 방금 찍은 스크린샷. 썸네일이 뜨며 숨김 파일이 쓰인 직후(0.2초 뒤) 바로 온다.
struct CapturedScreenshot: Equatable {
    let url: URL
    /// 찍은 영역. 화면 왼쪽 위가 원점인 전역 좌표다. 없을 수 있다.
    let globalRect: CGRect?
}

/// 스크린샷 저장 폴더를 지켜본다.
/// macOS가 오른쪽 아래 썸네일을 띄우며 만드는 숨김 임시 파일(`.스크린샷 ...png`)이 다 쓰이면
/// 0.2초 뒤에 바로 노치로 보내고, 나중에 썸네일이 사라지며 최종 이름으로 바뀔 때 주소를 이어 준다.
/// 파일에 붙는 `kMDItemIsScreenCapture` 표시로 그냥 저장한 이미지와 구분한다. 콜백은 메인 스레드에서 온다.
final class ScreenshotWatcher {
    var onCapture: ((CapturedScreenshot) -> Void)?
    /// 숨김 임시 파일이 최종 이름으로 확정되었을 때 (`oldURL`, `newURL`).
    var onFinalize: ((URL, URL) -> Void)?
    /// 사용자가 썸네일에서 삭제해 최종 파일이 생기지 않았을 때 (`oldURL`).
    var onDiscard: ((URL) -> Void)?
    /// 폴더를 읽지 못하면 `true`. 데스크탑·문서 폴더는 처음 한 번 허락을 받아야 읽힌다.
    var onAccessChange: ((Bool) -> Void)?

    private var source: DispatchSourceFileSystemObject?
    private var folder: URL?
    private var known: Set<String> = []
    /// 숨김 파일로 먼저 잡아 날린 항목. `최종 파일명 -> 숨김 파일 URL`.
    private var pendingHidden: [String: URL] = [:]
    /// 쓰기 완료를 기다리거나 0.2초 출발 대기 중인 파일명.
    private var inFlight: Set<String> = []
    private var rebindTimer: Timer?
    private var scanWork: DispatchWorkItem?
    private(set) var accessDenied = false

    /// 썸네일이 다 나온 뒤 모션을 시작하기까지의 짧은 간격.
    private static let launchDelay: TimeInterval = 0.2
    private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "tif", "webp", "gif"]

    var isRunning: Bool { rebindTimer != nil }

    func start() {
        guard rebindTimer == nil else { return }
        bind(Self.currentFolder())
        // 저장 위치는 ⌘⇧5에서 언제든 바뀐다. 알림이 따로 없어 가끔 다시 읽는다.
        let timer = Timer(timeInterval: 8, repeats: true) { [weak self] _ in
            guard let self else { return }
            let current = Self.currentFolder()
            if current != self.folder || self.source == nil {
                self.bind(current)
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
        source?.cancel()
        source = nil
        folder = nil
        known = []
        pendingHidden = [:]
        inFlight = []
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

    private func bind(_ url: URL) {
        source?.cancel()
        source = nil
        folder = url
        pendingHidden = [:]
        inFlight = []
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

    private func scan() {
        guard let folder, let names = listing(folder) else { return }
        let added = names.subtracting(known).sorted()
        let removed = known.subtracting(names)
        known = names

        // 1. 새로 생긴 일반 파일 중, 먼저 숨김 파일로 잡았던 것이 확정된 경우를 먼저 이어 준다.
        for name in added where !name.hasPrefix(".") {
            let finalURL = folder.appendingPathComponent(name)
            if let hiddenURL = pendingHidden.removeValue(forKey: name) {
                onFinalize?(hiddenURL, finalURL)
                continue
            }
            guard !inFlight.contains(name) else { continue }
            inFlight.insert(name)
            waitUntilReady(url: finalURL, name: name, hidden: false, attempt: 0)
        }

        // 2. 새로 생긴 숨김 임시 스크린샷(`.스크린샷 ...png`). 썸네일이 뜨자마자 여기서 잡힌다.
        for name in added where name.hasPrefix(".") {
            let finalName = String(name.dropFirst())
            guard !finalName.isEmpty,
                  pendingHidden[finalName] == nil,
                  !inFlight.contains(name) else { continue }
            inFlight.insert(name)
            let hiddenURL = folder.appendingPathComponent(name)
            waitUntilReady(url: hiddenURL, name: name, hidden: true, attempt: 0)
        }

        // 3. 먼저 잡아 둔 숨김 파일이 사라졌는데 최종 파일이 아직 없으면, 삭제 취소인지 잠깐 확인한다.
        for name in removed where name.hasPrefix(".") {
            let finalName = String(name.dropFirst())
            guard let hiddenURL = pendingHidden[finalName] else { continue }
            let finalURL = folder.appendingPathComponent(finalName)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self, self.pendingHidden[finalName] == hiddenURL else { return }
                self.pendingHidden.removeValue(forKey: finalName)
                if FileManager.default.fileExists(atPath: finalURL.path) {
                    self.onFinalize?(hiddenURL, finalURL)
                } else {
                    self.onDiscard?(hiddenURL)
                }
            }
        }
    }

    /// 파일이 완전히 쓰이고 이미지로 읽힐 때까지 확인한 뒤, 0.2초 후 바로 모션을 시작한다.
    private func waitUntilReady(url: URL, name: String, hidden: Bool, attempt: Int) {
        guard isRunning else {
            inFlight.remove(name)
            return
        }
        let now = Date()
        if Self.isReadableScreenshot(url, now: now) {
            if hidden {
                let finalName = String(name.dropFirst())
                pendingHidden[finalName] = url
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.launchDelay) { [weak self] in
                guard let self, self.isRunning else { return }
                self.inFlight.remove(name)
                if hidden {
                    let finalName = String(name.dropFirst())
                    let finalURL = url.deletingLastPathComponent().appendingPathComponent(finalName)
                    if FileManager.default.fileExists(atPath: finalURL.path) {
                        // 0.2초 기다리는 사이에 이미 최종 파일로 바뀌었으면 최종 주소로 바로 보낸다.
                        self.pendingHidden.removeValue(forKey: finalName)
                        self.onCapture?(CapturedScreenshot(url: finalURL, globalRect: Self.captureRect(finalURL)))
                        return
                    }
                    guard FileManager.default.fileExists(atPath: url.path) else {
                        self.pendingHidden.removeValue(forKey: finalName)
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
        guard attempt < 16, FileManager.default.fileExists(atPath: url.path) else {
            inFlight.remove(name)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            self?.waitUntilReady(url: url, name: name, hidden: hidden, attempt: attempt + 1)
        }
    }

    private func listing(_ url: URL) -> Set<String>? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { return nil }
        return Set(names.filter(Self.isImageCandidate))
    }

    private static func isImageCandidate(_ name: String) -> Bool {
        let base = name.hasPrefix(".") ? String(name.dropFirst()) : name
        guard !base.isEmpty, !base.hasPrefix(".") else { return false }
        let ext = (base as NSString).pathExtension.lowercased()
        return imageExtensions.contains(ext)
    }

    private static func isReadableScreenshot(_ url: URL, now: Date) -> Bool {
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentTypeKey, .isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true,
              (values?.fileSize ?? 0) > 0,
              let type = values?.contentType, type.conforms(to: .image) else { return false }
        // 다른 곳에서 옮겨 온 옛 스크린샷은 붙이지 않는다.
        if let created = values?.creationDate, now.timeIntervalSince(created) > 90 { return false }
        guard getxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, 0) >= 0 else { return false }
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
