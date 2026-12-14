import CryptoKit
import Darwin
import Foundation
import Security

/// GitHub 릴리즈의 DMG를 받아, 이 앱이 꺼지면 같은 자리에 새 앱을 넣고 다시 켠다.
/// 새 앱이 지금 앱과 같은 인증서로 서명되어야 macOS가 같은 앱으로 보고 권한을 이어 준다.
enum AppUpdater {
    struct Release: Equatable {
        var version: String
        var page: URL
        var notes: String
        var dmg: URL?
        /// GitHub가 올린 파일마다 붙여 주는 SHA-256.
        var sha256: String?
    }

    enum Failure: Error {
        case notReplaceable
        case noDownload
        case download
        case checksum
        case mount
        case missingApp
        case version
        case signature
    }

    static func release(from json: [String: Any], tag: String, page: URL) -> Release {
        let assets = json["assets"] as? [[String: Any]] ?? []
        let chosen = chooseDownload(from: assets)
        let notes = json["body"] as? String ?? ""
        let safePage = githubPage(page.absoluteString)
            ?? URL(string: "https://github.com/sleeeppy/mochinotch/releases/latest")!
        return Release(version: tag, page: safePage, notes: notes, dmg: chosen?.url, sha256: chosen?.sha256)
    }

    /// 릴리즈 목록에서 `.dmg`가 포함된 최신 정식 macOS 릴리즈만 고른다.
    /// `win-v*` 태그나 `.dmg`가 없는 Windows 전용 릴리즈는 건너뛴다.
    static func latestMacRelease(from list: [[String: Any]]) -> Release? {
        var best: (parsed: ReleaseVersion, release: Release)?
        for json in list {
            if json["draft"] as? Bool == true { continue }
            if json["prerelease"] as? Bool == true { continue }
            guard let tag = json["tag_name"] as? String,
                  !ReleaseVersion.isWindowsOnlyTag(tag),
                  let parsed = ReleaseVersion.parse(tag) else { continue }
            let page = githubPage(json["html_url"] as? String)
                ?? URL(string: "https://github.com/sleeeppy/mochinotch/releases/latest")!
            let candidate = release(from: json, tag: tag, page: page)
            guard candidate.dmg != nil else { continue }
            if best == nil || parsed > best!.parsed {
                best = (parsed, candidate)
            }
        }
        return best?.release
    }

    /// 릴리즈 페이지는 GitHub HTTPS만 연다.
    static func githubPage(_ string: String?) -> URL? {
        guard let string, let url = URL(string: string),
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "github.com"
        else { return nil }
        return url
    }

    /// 받는 주소는 GitHub의 HTTPS만 허용한다.
    static func isAllowedDownload(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        if host == "github.com" || host.hasSuffix(".github.com") { return true }
        if host == "githubusercontent.com" || host.hasSuffix(".githubusercontent.com") { return true }
        return false
    }

    /// DMG 안에서 바로 켰거나 macOS가 격리한 사본이면 바꿀 자리가 없다.
    static func canReplace(_ app: URL = Bundle.main.bundleURL) -> Bool {
        let path = app.path
        guard !path.hasPrefix("/Volumes/"), !path.contains("/AppTranslocation/") else { return false }
        let manager = FileManager.default
        return manager.isWritableFile(atPath: app.deletingLastPathComponent().path)
            && manager.isWritableFile(atPath: path)
    }

    /// 새 앱을 꺼내 확인하고, 이 앱이 꺼지길 기다렸다 바꿔 넣을 스크립트를 띄운다. 끝나면 앱을 끄면 된다.
    /// `progress`는 받는 동안 0에서 1까지, 다 받으면 1로 한 번 더 불린다. 메인 스레드가 아닐 수 있다.
    static func prepare(_ release: Release, progress: @escaping (Double) -> Void) async throws {
        let target = Bundle.main.bundleURL
        guard canReplace(target) else { throw Failure.notReplaceable }
        guard let source = release.dmg, isAllowedDownload(source) else { throw Failure.noDownload }
        let manager = FileManager.default
        let work = manager.temporaryDirectory
            .appendingPathComponent("mochinotch-update-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: work, withIntermediateDirectories: true)
        do {
            let dmg = work.appendingPathComponent("update.dmg")
            try await download(source, to: dmg, progress: progress)
            progress(1)
            try verifyChecksum(dmg, expected: release.sha256)
            let staged = try extractApp(dmg, into: work)
            try verify(staged, version: release.version)
            clearQuarantine(staged)
            try launchSwap(staged: staged, target: target, work: work)
            log("ready \(release.version)")
        } catch {
            try? manager.removeItem(at: work)
            log("failed \(release.version) \(error)")
            throw error
        }
    }

    /// async `download(for:)`는 진행을 알려 주지 않아서, 작업의 `progress`를 지켜본다.
    private static func download(_ url: URL, to destination: URL, progress: @escaping (Double) -> Void) async throws {
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.setValue("Mochinotch", forHTTPHeaderField: "User-Agent")
        // 자산 API는 이 헤더가 있어야 파일로 넘어간다. 없으면 JSON 설명만 온다.
        if url.host?.lowercased() == "api.github.com" {
            request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        }
        let gate = DownloadGate()
        let session = URLSession(configuration: .ephemeral, delegate: gate, delegateQueue: nil)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var observation: NSKeyValueObservation?
            let task = session.downloadTask(with: request) { file, response, error in
                observation?.invalidate()
                defer { session.finishTasksAndInvalidate() }
                guard let file, error == nil, (response as? HTTPURLResponse)?.statusCode == 200 else {
                    continuation.resume(throwing: error ?? Failure.download)
                    return
                }
                // 이 블록이 끝나면 받은 파일이 지워진다.
                do {
                    try FileManager.default.moveItem(at: file, to: destination)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            var reported = -1
            observation = task.progress.observe(\.fractionCompleted) { value, _ in
                let percent = Int(value.fractionCompleted * 100)
                guard percent != reported else { return }
                reported = percent
                progress(Double(percent) / 100)
            }
            task.resume()
        }
    }

    /// 값이 없던 예전 릴리즈는 서명 확인만 한다.
    private static func verifyChecksum(_ file: URL, expected: String?) throws {
        guard let expected else { return }
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard actual == expected else { throw Failure.checksum }
    }

    private static func extractApp(_ dmg: URL, into work: URL) throws -> URL {
        let manager = FileManager.default
        let mount = work.appendingPathComponent("mount", isDirectory: true)
        try manager.createDirectory(at: mount, withIntermediateDirectories: true)
        guard run("/usr/bin/hdiutil", ["attach", dmg.path, "-nobrowse", "-readonly", "-noautoopen", "-noverify", "-mountpoint", mount.path]) else {
            throw Failure.mount
        }
        defer { run("/usr/bin/hdiutil", ["detach", mount.path, "-force"]) }
        let items = (try? manager.contentsOfDirectory(at: mount, includingPropertiesForKeys: nil)) ?? []
        guard let app = items.first(where: { $0.pathExtension == "app" }) else { throw Failure.missingApp }
        let staged = work.appendingPathComponent(app.lastPathComponent)
        guard run("/usr/bin/ditto", [app.path, staged.path]) else { throw Failure.missingApp }
        return staged
    }

    /// 서명이 맞는 앱에서만 격리 표시를 지운다. 심볼릭 링크는 따라가지 않는다.
    static func clearQuarantine(_ root: URL) {
        let manager = FileManager.default
        guard let enumerator = manager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: []
        ) else { return }
        for case let url as URL in enumerator {
            let link = (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
            if link {
                enumerator.skipDescendants()
                continue
            }
            removeQuarantine(url)
        }
        removeQuarantine(root)
    }

    private static func removeQuarantine(_ url: URL) {
        url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return }
            removexattr(path, "com.apple.quarantine", XATTR_NOFOLLOW)
        }
    }

    private static func chooseDownload(from assets: [[String: Any]]) -> (url: URL, sha256: String?)? {
        let dmgs = assets.filter { ($0["name"] as? String)?.lowercased().hasSuffix(".dmg") == true }
        let preferred = dmgs.filter { ($0["name"] as? String)?.lowercased().contains("mochinotch") == true }
        let rest = dmgs.filter { ($0["name"] as? String)?.lowercased().contains("mochinotch") != true }
        for asset in preferred + rest {
            guard let url = downloadURL(from: asset) else { continue }
            return (url, sha256Digest(asset["digest"] as? String))
        }
        return nil
    }

    /// `releases/download`는 한국 엣지에서 504가 난다. 자산 API는
    /// `release-assets.githubusercontent.com`으로 넘어가고, 그 주소는 받을 수 있다.
    private static func downloadURL(from asset: [String: Any]) -> URL? {
        let candidates = [asset["url"] as? String, asset["browser_download_url"] as? String]
        for string in candidates {
            guard let url = string.flatMap(URL.init(string:)), isAllowedDownload(url) else { continue }
            return url
        }
        return nil
    }

    private static func sha256Digest(_ value: String?) -> String? {
        guard let lowered = value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              lowered.hasPrefix("sha256:") else { return nil }
        let hex = String(lowered.dropFirst("sha256:".count))
        guard hex.count == 64, hex.allSatisfy(\.isHexDigit) else { return nil }
        return hex
    }

    /// 같은 앱, 받으려던 버전, 지금 앱과 같은 서명인지 본다.
    private static func verify(_ app: URL, version expected: String) throws {
        guard let bundle = Bundle(url: app),
              bundle.bundleIdentifier == Bundle.main.bundleIdentifier,
              let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let actualVersion = ReleaseVersion.parse(version),
              let expectedVersion = ReleaseVersion.parse(expected),
              actualVersion.numbers == expectedVersion.numbers
        else { throw Failure.version }

        var running: SecCode?
        var runningStatic: SecStaticCode?
        var requirement: SecRequirement?
        var candidate: SecStaticCode?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
              SecCodeCopyStaticCode(running, [], &runningStatic) == errSecSuccess, let runningStatic,
              SecCodeCopyDesignatedRequirement(runningStatic, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCreateWithPath(app as CFURL, [], &candidate) == errSecSuccess, let candidate,
              SecStaticCodeCheckValidity(candidate, flags, requirement) == errSecSuccess
        else { throw Failure.signature }
    }

    private static func launchSwap(staged: URL, target: URL, work: URL) throws {
        let script = work.appendingPathComponent("swap.sh")
        try swapScript.write(to: script, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path, String(getpid()), staged.path, target.path, work.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    /// 앱이 30초 안에 꺼지지 않으면 아무것도 바꾸지 않는다. 넣다가 실패하면 원래 앱을 되돌린다.
    private static let swapScript = """
        #!/bin/sh
        pid="$1"; staged="$2"; target="$3"; work="$4"
        tries=0
        while kill -0 "$pid" 2>/dev/null; do
          tries=$((tries + 1))
          [ "$tries" -gt 150 ] && exit 1
          sleep 0.2
        done
        if mv "$target" "$work/previous.app"; then
          if mv "$staged" "$target"; then
            rm -rf "$work"
          else
            mv "$work/previous.app" "$target"
          fi
        fi
        open "$target"

        """

    @discardableResult
    private static func run(_ path: String, _ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return false
        }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    private static func log(_ message: String) {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Mochinotch/update.log")
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }
}

/// GitHub가 다른 호스트로 보내면 받지 않는다.
private final class DownloadGate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let url = request.url, AppUpdater.isAllowedDownload(url) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}
