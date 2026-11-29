import Foundation
import UniformTypeIdentifiers

/// 방금 찍은 스크린샷. 화면 썸네일이 사라지고 파일로 저장된 순간에 온다.
struct CapturedScreenshot: Equatable {
    let url: URL
    /// 찍은 영역. 화면 왼쪽 위가 원점인 전역 좌표다. 없을 수 있다.
    let globalRect: CGRect?
}

/// 스크린샷 저장 폴더를 지켜본다. macOS는 오른쪽 아래 썸네일이 사라질 때 파일을 저장한다.
/// 파일에 붙는 `kMDItemIsScreenCapture` 표시로 그냥 저장한 이미지와 구분한다. 콜백은 메인 스레드에서 온다.
final class ScreenshotWatcher {
    var onCapture: ((CapturedScreenshot) -> Void)?
    /// 폴더를 읽지 못하면 `true`. 데스크탑·문서 폴더는 처음 한 번 허락을 받아야 읽힌다.
    var onAccessChange: ((Bool) -> Void)?

    private var source: DispatchSourceFileSystemObject?
    private var folder: URL?
    private var known: Set<String> = []
    private var rebindTimer: Timer?
    private var scanWork: DispatchWorkItem?
    private(set) var accessDenied = false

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

    /// 저장은 숨은 임시 파일을 쓰고 이름을 바꾸는 식이라 이벤트가 몇 번 겹친다. 잠깐 모았다 한 번 본다.
    private func scheduleScan() {
        scanWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.scan() }
        scanWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    private func scan() {
        guard let folder, let names = listing(folder) else { return }
        let fresh = names.subtracting(known)
        known = names
        let now = Date()
        let shots = fresh
            .map { folder.appendingPathComponent($0) }
            .filter { Self.isRecentScreenshot($0, now: now) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for url in shots {
            onCapture?(CapturedScreenshot(url: url, globalRect: Self.captureRect(url)))
        }
    }

    private func listing(_ url: URL) -> Set<String>? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { return nil }
        return Set(names.filter { !$0.hasPrefix(".") })
    }

    private static func isRecentScreenshot(_ url: URL, now: Date) -> Bool {
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentTypeKey, .isRegularFileKey])
        guard values?.isRegularFile == true,
              let type = values?.contentType, type.conforms(to: .image) else { return false }
        // 다른 곳에서 옮겨 온 옛 스크린샷은 붙이지 않는다.
        if let created = values?.creationDate, now.timeIntervalSince(created) > 90 { return false }
        return getxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, 0) >= 0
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
