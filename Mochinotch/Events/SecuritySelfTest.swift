import AppKit
import Darwin
import Foundation

/// `Mochinotch --self-test`에서 이벤트, 업데이트, 훅 병합을 확인한다.
enum SecuritySelfTest {
    static func run() -> Int32 {
        let tests: [(String, () throws -> Void)] = [
            ("음수 Content-Length는 거절한다", testNegativeLength),
            ("POST /event가 아니면 거절한다", testRejectsGet),
            ("본문 길이는 바이트로 자른다", testByteLength),
            ("출시 전 태그가 이전 버전보다 새 것이다", testPrereleaseNewer),
            ("같은 숫자의 출시 전 태그는 정식보다 낮다", testPrereleaseOlderThanRelease),
            ("순수 버전 비교는 그대로다", testPlainVersions),
            ("OS별 릴리즈 목록에서 DMG가 있는 최신 macOS 릴리즈만 고른다", testLatestMacReleaseSelection),
            ("http DMG와 대문자 SHA256를 가른다", testDownloadChoice),
            ("504가 나는 공개 주소 대신 자산 API를 고른다", testPrefersAssetAPI),
            ("격리 해제는 바깥 심볼릭 링크를 따라가지 않는다", testQuarantineSkipsSymlink),
            ("테이블 뒤의 Codex notify는 하나로 감싼다", testCodexNotifyAfterTable),
            ("Codex notify를 두 번 넣지 않는다", testCodexNotifyIdempotent),
            ("훅 경로는 항상 셸 따옴표로 감싼다", testShellQuote),
            ("꺼 둔 Kiro 훅은 유지한다", testDisabledKiroHook),
            ("Antigravity 훅은 다른 항목을 두고 한 번만 넣는다", testAntigravityHookMerge),
            ("Antigravity 종료 이유를 완료·실패·중단으로 나눈다", testAntigravityNotice),
            ("이벤트 토큰이 다르면 거절한다", testEventToken),
            ("Codex 서브에이전트 승인은 확인으로 올리지 않는다", testCodexSubagentPermissionIsQuiet),
            ("Codex 권한 검사와 실제 완료를 구분한다", testCodexParentStillNotifies),
            ("Codex 주석 notify와 옛 권한 훅 잔재를 처리한다", testCodexConnectionAndLegacyCleanup),
            ("노치는 커서 화면, 없으면 키보드 화면을 고른다", testEdgeScreen),
            ("연결된 화면이 있으면 노치 자리를 잡는다", testLiveDisplays)
        ]
        var failed = 0
        for (name, test) in tests {
            do {
                try test()
                print("통과  \(name)")
            } catch {
                failed += 1
                print("실패  \(name): \(error)")
            }
        }
        if failed == 0 {
            print("보안 \(tests.count)개 모두 통과")
            return 0
        }
        print("보안 \(tests.count)개 중 \(failed)개 실패")
        return 1
    }

    private static func testNegativeLength() throws {
        let request = Data("POST /event HTTP/1.1\r\nContent-Length: -1\r\n\r\n{}".utf8)
        try expect(EventHTTP.parse(request, complete: true) == .reject, "음수 길이를 받았다")
    }

    private static func testRejectsGet() throws {
        let request = Data("GET /event HTTP/1.1\r\nX-Ignore: POST \r\nContent-Length: 2\r\n\r\n{}".utf8)
        try expect(EventHTTP.parse(request, complete: true) == .reject, "GET을 받았다")
    }

    private static func testByteLength() throws {
        let json = #"{"title":"가나다"}"#
        let payload = Data(json.utf8)
        var request = Data("POST /event HTTP/1.1\r\nContent-Length: \(payload.count)\r\nX-Mochinotch-Token: secret\r\n\r\n".utf8)
        request.append(payload)
        request.append(Data("XXXX".utf8))
        guard case .event(let body, let token) = EventHTTP.parse(request, complete: true) else {
            throw Failure("이벤트로 풀지 못했다")
        }
        try expect(body == payload, "본문 \(body.count)바이트")
        try expect(token == "secret", "토큰 \(token)")
    }

    private static func testPrereleaseNewer() throws {
        try expect(ReleaseVersion.isNewer("0.6.10-rc1", than: "0.6.9"), "0.6.10-rc1")
        try expect(ReleaseVersion.isNewer("1.2.3-rc.1", than: "1.2.2"), "1.2.3-rc.1")
        try expect(ReleaseVersion.isNewer("v0.7.0", than: "0.6.9"), "v0.7.0")
        try expect(ReleaseVersion.isNewer("1.10.0", than: "1.9.9"), "1.10.0")
    }

    private static func testPrereleaseOlderThanRelease() throws {
        try expect(!ReleaseVersion.isNewer("1.2.3-rc.1", than: "1.2.3"), "rc가 정식보다 높다")
        try expect(!ReleaseVersion.isNewer("v1.2.3", than: "1.2.3"), "같은 버전")
    }

    private static func testPlainVersions() throws {
        try expect(ReleaseVersion.parse("v0.6.10-rc1")?.numbers == [0, 6, 10], "숫자 조각")
        try expect(ReleaseVersion.parse("mac-v1.1.4")?.coreString == "1.1.4", "mac-v 파싱")
        try expect(ReleaseVersion.isNewer("mac-v1.1.4", than: "1.1.3"), "mac-v 비교")
        try expect(!ReleaseVersion.isNewer("mac-v1.1.4", than: "1.1.4"), "mac-v 동일")
        try expect(ReleaseVersion.isWindowsOnlyTag("win-v1.2.0"), "win-v 판별")
        try expect(!ReleaseVersion.isWindowsOnlyTag("mac-v1.1.4"), "mac-v 판별")
    }

    private static func testLatestMacReleaseSelection() throws {
        let releases: [[String: Any]] = [
            [
                "tag_name": "win-v2.0.0",
                "html_url": "https://github.com/sleeeppy/mochinotch/releases/tag/win-v2.0.0",
                "assets": [[
                    "name": "Mochinotch-win-x64-setup.exe",
                    "url": "https://api.github.com/repos/sleeeppy/mochinotch/releases/assets/10"
                ]]
            ],
            [
                "tag_name": "mac-v1.1.5",
                "prerelease": true,
                "html_url": "https://github.com/sleeeppy/mochinotch/releases/tag/mac-v1.1.5",
                "assets": [[
                    "name": "Mochinotch-1.1.5.dmg",
                    "url": "https://api.github.com/repos/sleeeppy/mochinotch/releases/assets/11"
                ]]
            ],
            [
                "tag_name": "mac-v1.1.4",
                "html_url": "https://github.com/sleeeppy/mochinotch/releases/tag/mac-v1.1.4",
                "assets": [[
                    "name": "Mochinotch-1.1.4.dmg",
                    "url": "https://api.github.com/repos/sleeeppy/mochinotch/releases/assets/12"
                ]]
            ],
            [
                "tag_name": "v1.1.3",
                "html_url": "https://github.com/sleeeppy/mochinotch/releases/tag/v1.1.3",
                "assets": [[
                    "name": "Mochinotch-1.1.3.dmg",
                    "url": "https://api.github.com/repos/sleeeppy/mochinotch/releases/assets/13"
                ]]
            ]
        ]
        let chosen = AppUpdater.latestMacRelease(from: releases)
        try expect(chosen?.version == "mac-v1.1.4", "선택된 태그 \(chosen?.version ?? "nil")")
        try expect(chosen?.dmg?.absoluteString == "https://api.github.com/repos/sleeeppy/mochinotch/releases/assets/12", "DMG 주소")
    }

    private static func testDownloadChoice() throws {
        let json: [String: Any] = [
            "assets": [
                [
                    "name": "Evil.dmg",
                    "browser_download_url": "http://evil.example/update.dmg",
                    "digest": "SHA256:abcd"
                ],
                [
                    "name": "Mochinotch.dmg",
                    "browser_download_url": "https://github.com/sleeeppy/mochinotch/releases/download/v9/Mochinotch.dmg",
                    "digest": "SHA256:" + String(repeating: "ab", count: 32)
                ]
            ]
        ]
        let page = URL(string: "https://evil.example/release")!
        let release = AppUpdater.release(from: json, tag: "v9.0.0", page: page)
        try expect(release.dmg?.host == "github.com", "host \(release.dmg?.host ?? "nil")")
        try expect(release.sha256 == String(repeating: "ab", count: 32), "digest \(release.sha256 ?? "nil")")
        try expect(release.page.host == "github.com", "page \(release.page.host ?? "nil")")
    }

    private static func testPrefersAssetAPI() throws {
        let page = URL(string: "https://github.com/sleeeppy/mochinotch/releases/tag/v9")!
        let api = "https://api.github.com/repos/sleeeppy/mochinotch/releases/assets/1"
        let browser = "https://github.com/sleeeppy/mochinotch/releases/download/v9/Mochinotch.dmg"
        let preferred: [String: Any] = [
            "assets": [[
                "name": "Mochinotch.dmg",
                "url": api,
                "browser_download_url": browser
            ]]
        ]
        let chosen = AppUpdater.release(from: preferred, tag: "v9.0.0", page: page)
        try expect(chosen.dmg?.absoluteString == api, "url \(chosen.dmg?.absoluteString ?? "nil")")

        let fallback: [String: Any] = [
            "assets": [[
                "name": "Mochinotch.dmg",
                "url": "http://evil.example/asset",
                "browser_download_url": browser
            ]]
        ]
        let rescued = AppUpdater.release(from: fallback, tag: "v9.0.0", page: page)
        try expect(rescued.dmg?.absoluteString == browser, "fallback \(rescued.dmg?.absoluteString ?? "nil")")
    }

    private static func testQuarantineSkipsSymlink() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mochi-quarantine-\(UUID().uuidString)", isDirectory: true)
        let bundle = root.appendingPathComponent("Mochinotch.app/Contents", isDirectory: true)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let inside = bundle.appendingPathComponent("inside.bin")
        let target = outside.appendingPathComponent("secret.bin")
        try Data("in".utf8).write(to: inside)
        try Data("out".utf8).write(to: target)
        try markQuarantine(inside)
        try markQuarantine(target)
        try FileManager.default.createSymbolicLink(
            at: bundle.appendingPathComponent("escape"),
            withDestinationURL: target
        )
        AppUpdater.clearQuarantine(root.appendingPathComponent("Mochinotch.app"))
        try expect(!hasQuarantine(inside), "앱 안 파일이 그대로다")
        try expect(hasQuarantine(target), "바깥 파일의 격리가 지워졌다")
    }

    private static func testCodexNotifyAfterTable() throws {
        try withHome("/tmp/mochi-audit-home") {
        let merged = try HookInstaller.previewCodex("""
        [model]
        name = "gpt"

        notify = ["/bin/echo", "keep-me"]
        """)
        let lines = merged.split(separator: "\n").filter {
            $0.trimmingCharacters(in: .whitespaces).hasPrefix("notify")
        }
        try expect(lines.count == 1, "notify \(lines.count)줄\n\(merged)")
        try expect(merged.contains("mochinotch-notify"), "릴레이가 없다")
        try expect(merged.contains("keep-me"), "원래 명령이 없다")
        try expect(merged.contains("--chain"), "chain이 없다")
        }
    }

    private static func testCodexNotifyIdempotent() throws {
        try withHome("/tmp/mochi-audit-home") {
        let once = try HookInstaller.previewCodex("notify = [\"/bin/echo\", \"keep-me\"]\n\n[model]\nname = \"gpt\"\n")
        let twice = try HookInstaller.previewCodex(once)
        try expect(once == twice, "두 번째에 또 고쳤다")
        let lines = twice.split(separator: "\n").filter {
            $0.trimmingCharacters(in: .whitespaces).hasPrefix("notify")
        }
        try expect(lines.count == 1, "notify \(lines.count)줄")
        }
    }

    private static func testShellQuote() throws {
        try withHome("/tmp/mochi-audit-dollar$(id)") {
        let merged = try HookInstaller.previewClaude(nil)
        let parsed = try OrderedJSON.parse(merged)
        let command = parsed["hooks"]?["Stop"]?.arrayValue?.first?["hooks"]?.arrayValue?.first?["command"]?.stringValue ?? ""
        try expect(command.contains("$(id)"), "경로가 없다: \(command)")
        try expect(command.contains("'"), "따옴표가 없다: \(command)")
        }
    }

    private static func testDisabledKiroHook() throws {
        try withHome("/tmp/mochi-audit-home") {
        let original = """
        {"version":"v1","hooks":[{"enabled":false,"trigger":"Stop","action":{"type":"command","command":"\(HookInstaller.relayURL.path) --source kiro"},"extra":"keep"}]}
        """
        let merged = HookInstaller.previewKiro(original)
        try expect(merged.contains("\"enabled\""), "enabled가 사라졌다")
        try expect(merged.contains("keep"), "extra가 사라졌다")
        }
    }

    private static func testAntigravityHookMerge() throws {
        try withHome("/tmp/mochi-audit-home") {
        let original = """
        {"other-tool":{"Stop":[{"type":"command","command":"other --stop"}]}}
        """
        let merged = try HookInstaller.previewAntigravity(original)
        let parsed = try OrderedJSON.parse(merged)
        try expect(parsed["other-tool"]?["Stop"]?.arrayValue?.count == 1, "다른 도구 항목이 바뀌었다")
        let command = parsed["mochinotch"]?["Stop"]?.arrayValue?.first?["command"]?.stringValue ?? ""
        try expect(command.contains("--source antigravity"), "Stop 훅이 없다: \(merged)")
        try expect(try HookInstaller.previewAntigravity(merged) == merged, "두 번 넣었다")
        let disabled = """
        {"mochinotch":{"enabled":false,"Stop":[{"type":"command","command":"\(HookInstaller.relayURL.path) --source antigravity"}]}}

        """
        try expect(try HookInstaller.previewAntigravity(disabled) == disabled, "꺼 둔 항목을 고쳤다")
        }
    }

    private static func testAntigravityNotice() throws {
        let done = HookRelay.antigravityNotice([
            "terminationReason": "model_stop", "error": "", "conversationId": "c1", "executionNum": 2,
            "workspacePaths": ["/Users/me/project"],
        ])
        try expect(done.kind == "completed" && done.detail == "project", "완료: \(done)")
        try expect(done.dedupeID == "antigravity:c1:2", "중복 키: \(String(describing: done.dedupeID))")
        let failed = HookRelay.antigravityNotice(["terminationReason": "error", "error": "quota exceeded"])
        try expect(failed.kind == "failed" && failed.detail == "quota exceeded", "실패: \(failed)")
        let steps = HookRelay.antigravityNotice(["terminationReason": "max_steps_exceeded"])
        try expect(steps.kind == "failed", "단계 초과: \(steps)")
        let cancelled = HookRelay.antigravityNotice(["terminationReason": "user_cancelled"])
        try expect(cancelled.kind == "cancelled", "중단: \(cancelled)")
    }

    private static func testEventToken() throws {
        let previous = EventToken.storageURL
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mochi-token-\(UUID().uuidString)")
        EventToken.storageURL = url
        defer {
            EventToken.storageURL = previous
            try? FileManager.default.removeItem(at: url)
        }
        let token = EventToken.loadOrCreate()
        try expect(EventToken.accepts(token), "만든 토큰을 거절했다")
        try expect(!EventToken.accepts(token + "x"), "다른 토큰을 받았다")
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        try expect((mode?.intValue ?? 0) & 0o077 == 0, "모드 \(String(mode?.intValue ?? 0, radix: 8))")
    }

    private static func testCodexSubagentPermissionIsQuiet() throws {
        let event: [String: Any] = [
            "hook_event_name": "PermissionRequest",
            "tool_name": "Bash",
            "agent_id": "child-thread",
            "agent_type": "worker",
            "tool_input": ["command": "ls"],
        ]
        try expect(HookRelay.codexNotice(event) == nil, "서브에이전트 승인을 올렸다")
        let blank: [String: Any] = [
            "hook_event_name": "PermissionRequest",
            "tool_name": "Bash",
            "agent_id": "",
            "tool_input": ["command": "ls"],
        ]
        try expect(HookRelay.codexNotice(blank) == nil, "빈 agent_id의 권한 검사를 올렸다")
    }

    private static func testCodexParentStillNotifies() throws {
        let ask: [String: Any] = [
            "hook_event_name": "PermissionRequest",
            "tool_name": "Bash",
            "tool_input": ["command": "ls"],
        ]
        try expect(HookRelay.codexNotice(ask) == nil, "권한 검사만으로 확인을 올렸다")
        try expect(HookRelay.codexNotice(["hook_event_name": "PermissionRequest"]) == nil, "빈 승인을 올렸다")

        let done: [String: Any] = [
            "type": "agent-turn-complete",
            "turn-id": "turn-1",
            "last-assistant-message": "끝",
        ]
        let finished = HookRelay.codexNotice(done)
        try expect(finished?.kind == "completed", "완료 kind \(finished?.kind ?? "nil")")
        try expect(finished?.dedupeID == "codex:turn-1", "id \(finished?.dedupeID ?? "nil")")
        try expect(finished?.detail == "끝", "detail \(finished?.detail ?? "nil")")
        try expect(HookRelay.codexNotice(["type": "agent-turn-start"]) == nil, "시작을 완료로 봤다")

        let suggestions: [String: Any] = [
            "type": "agent-turn-complete",
            "turn-id": "suggest-1",
            "last-assistant-message": #"{"suggestions":[{"title":"Bring the active Humanize Korean skill up to the project's v2.0"}]}"#,
        ]
        try expect(HookRelay.codexNotice(suggestions) == nil, "제안 JSON을 완료로 올렸다")
        let emptySuggestions: [String: Any] = [
            "type": "agent-turn-complete",
            "last-assistant-message": #"{"suggestions":[]}"#,
        ]
        try expect(HookRelay.codexNotice(emptySuggestions) == nil, "빈 제안 목록을 올렸다")
        let exclude: [String: Any] = [
            "type": "agent-turn-complete",
            "last-assistant-message": #"{"exclude":[]}"#,
        ]
        try expect(HookRelay.codexNotice(exclude) == nil, "제외 목록을 올렸다")
        let guardian: [String: Any] = [
            "type": "agent-turn-complete",
            "last-assistant-message": #"{"risk_level":"low","user_authorization":"medium","outcome":"allow","rationale":"로컬"}"#,
        ]
        try expect(HookRelay.codexNotice(guardian) == nil, "가디언 판정을 올렸다")
        let picture: [String: Any] = [
            "type": "agent-turn-complete",
            "input-messages": ["Use your image generation tool to create this image. Do NOT draw it with code."],
            "last-assistant-message": "이미지를 저장했습니다.",
        ]
        try expect(HookRelay.codexNotice(picture) == nil, "이미지 생성 턴을 올렸다")
        for (prompt, draft) in [
            ("You write concise git commit messages.", #"{"subject":"Fix shelf","body":"- Refresh demo"}"#),
            ("You write concise git commit messages.", #"{"branch":"fix/shelf","body":"","subject":"Fix shelf"}"#),
            ("You write source control change request content.", ###"{"title":"Fix shelf","body":"## Summary\n- Refresh demo"}"###),
        ] {
            var event: [String: Any] = ["type": "agent-turn-complete", "last-assistant-message": draft]
            try expect(HookRelay.codexNotice(event)?.detail == "Fix shelf", "초안 제목 대신 JSON을 표시했다")
            event["input-messages"] = [prompt + "\nReturn a JSON object with keys:"]
            try expect(HookRelay.codexNotice(event) == nil, "자동 생성 초안을 완료로 올렸다")
        }
        let title: [String: Any] = [
            "type": "agent-turn-complete",
            "last-assistant-message": #"{"title":"모델을 기본값으로 설정하기","needsRefinement":true}"#,
        ]
        try expect(HookRelay.codexNotice(title) == nil, "T3 제목 생성 결과를 올렸다")
        for prompt in [
            "Generate a title that will help the user recognize this T3 Code thread weeks later.\nReturn JSON",
            "Regenerate the title for an existing T3 Code thread so the user can recognize it weeks later.",
            "You generate concise git branch names.\nReturn a JSON object with key: branch.",
            "You prepare a guided tour of change request #12 for a maintainer.",
            "Clean this speech-to-text transcript.\n\n<transcript>\n안녕\n</transcript>\n\nUse it.\n<composer_before>\n\n</composer_before>",
            "<image name=[Image #1] path=\"/tmp/shot.png\">\n\n</image>\nYou generate concise git branch names.\nReturn a JSON object with key: branch.",
            "<image name=[Image #1] path=\"/tmp/shot.png\">\n\n</image>\nCodex could not read the local image at `-`: No such file\nGenerate a title that will help the user recognize this T3 Code thread weeks later.",
            "You write concise git commit messages.\r\nReturn a JSON object with keys:",
            "Clean this speech-to-text transcript.\r\n\r\n<transcript>\r\n안녕\r\n</transcript>\r\n<composer_before>\r\n\r\n</composer_before>",
            "The following is the Codex agent history whose request action you are assessing.",
            "The following is the Codex agent history added since your last approval assessment.",
        ] {
            let event: [String: Any] = [
                "type": "agent-turn-complete",
                "input-messages": [prompt],
                "last-assistant-message": "결과",
            ]
            try expect(HookRelay.codexNotice(event) == nil, "T3 내부 작업을 완료로 올렸다: \(prompt.prefix(30))")
        }
        let mixedInput: [String: Any] = [
            "type": "agent-turn-complete",
            "input-messages": [["type": "image"], "You generate concise git branch names.\nReturn a JSON object with key: branch."],
            "last-assistant-message": #"{"branch":"feat/mixed"}"#,
        ]
        try expect(HookRelay.codexNotice(mixedInput) == nil, "비문자열이 섞인 input-messages의 내부 프롬프트를 올렸다")
        for json in [
            #"{"transcription":"정리된 문장"}"#,
            #"{"stops":[{"order":1,"title":"요약","summary":"변경 요약"}]}"#,
        ] {
            let event: [String: Any] = [
                "type": "agent-turn-complete",
                "last-assistant-message": json,
            ]
            try expect(HookRelay.codexNotice(event) == nil, "T3 JSON 결과를 완료로 올렸다: \(json)")
        }
        let userJson: [String: Any] = [
            "type": "agent-turn-complete",
            "last-assistant-message": #"{"path":"src/app.ts"}"#,
        ]
        try expect(HookRelay.codexNotice(userJson)?.detail == #"{"path":"src/app.ts"}"#, "사용자가 받은 JSON을 숨겼다")
        let userStopsJson: [String: Any] = [
            "type": "agent-turn-complete",
            "last-assistant-message": #"{"stops":["a","b"]}"#,
        ]
        try expect(HookRelay.codexNotice(userStopsJson)?.detail == #"{"stops":["a","b"]}"#, "사용자가 받은 일반 stops JSON을 숨겼다")
    }

    private static func testCodexConnectionAndLegacyCleanup() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mochi-codex-\(UUID().uuidString)", isDirectory: true)
        let codexDir = root.appendingPathComponent(".codex", isDirectory: true)
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try withHome(root.path) {
            let config = codexDir.appendingPathComponent("config.toml")
            try Data("# notify = [\"/Users/me/.local/bin/mochinotch-notify\", \"--source\", \"codex\"]\n".utf8).write(to: config)
            try expect(!HookInstaller.isConnected(.codex), "주석 처리된 notify를 연결됨으로 봤다")

            let wrapped = "notify = [\"wrapper\", \"--previous-notify\", \"[\\\"/Users/me/.local/bin/mochinotch-notify\\\",\\\"--source\\\",\\\"codex\\\"]\"]\n"
            try Data(wrapped.utf8).write(to: config)
            try expect(HookInstaller.isConnected(.codex), "래퍼 안의 notify를 못 알아봤다")

            let hooks = codexDir.appendingPathComponent("hooks.json")
            let legacy = """
            {
              "hooks": {
                "PermissionRequest": [
                  {
                    "hooks": [
                      {
                        "type": "command",
                        "command": "/Users/me/.local/bin/mochinotch-notify --source codex"
                      }
                    ]
                  },
                  {
                    "hooks": [
                      {
                        "type": "command",
                        "command": "other-tool-hook"
                      }
                    ]
                  }
                ],
                "Stop": [
                  {
                    "hooks": [
                      {
                        "type": "command",
                        "command": "keep-stop-hook"
                      }
                    ]
                  }
                ]
              }
            }
            """
            try Data(legacy.utf8).write(to: hooks)
            try expect(HookInstaller.removeLegacyCodexPermissionHooks(), "옛 PermissionRequest 훅을 못 지웠다")
            let cleaned = try String(contentsOf: hooks, encoding: .utf8)
            try expect(!cleaned.contains("mochinotch-notify"), "옛 PermissionRequest 훅이 남아 있다")
            try expect(cleaned.contains("other-tool-hook"), "다른 PermissionRequest 훅을 지웠다")
            try expect(cleaned.contains("keep-stop-hook"), "Stop 훅을 지웠다")
            try expect(!HookInstaller.removeLegacyCodexPermissionHooks(), "두 번째 정리에 또 고쳤다")
        }
    }

    private static func withHome(_ path: String, _ body: () throws -> Void) throws {
        let previous = HookInstaller.homeOverride
        HookInstaller.homeOverride = URL(fileURLWithPath: path, isDirectory: true)
        defer { HookInstaller.homeOverride = previous }
        try body()
    }

    private static func markQuarantine(_ url: URL) throws {
        let value = Data("0083;00000000;test;AAAA".utf8)
        let result = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return value.withUnsafeBytes { buffer in
                setxattr(path, "com.apple.quarantine", buffer.baseAddress, buffer.count, 0, 0)
            }
        }
        try expect(result == 0, "xattr \(result)")
    }

    private static func hasQuarantine(_ url: URL) -> Bool {
        url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            return getxattr(path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW) >= 0
        }
    }

    private static func testEdgeScreen() throws {
        let laptop = ScreenBox(id: "laptop", frame: CGRect(x: 0, y: 0, width: 1512, height: 982))
        let external = ScreenBox(id: "dell", frame: CGRect(x: 1512, y: 0, width: 2560, height: 1440))
        let screens = [laptop, external]
        try expect(
            ScreenFocus.pick(cursor: CGPoint(x: 2000, y: 100), screens: screens, focusID: "laptop") == "dell",
            "커서가 있는 화면을 놓쳤다"
        )
        try expect(
            ScreenFocus.pick(cursor: CGPoint(x: 1600, y: -40), screens: screens, focusID: "laptop") == "laptop",
            "화면 밖 커서가 키보드 화면보다 앞섰다"
        )
        try expect(
            ScreenFocus.pick(cursor: CGPoint(x: -80, y: 40), screens: screens, focusID: nil) == "laptop",
            "가까운 화면을 못 골랐다"
        )
        try expect(
            ScreenFocus.pick(cursor: nil, screens: screens, focusID: "dell") == "dell",
            "키보드 화면"
        )
        try expect(ScreenFocus.pick(cursor: nil, screens: [], focusID: "dell") == nil, "화면 없음")
    }

    private static func testLiveDisplays() throws {
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            print("  창 서버에 화면이 없어 실화면 확인은 건너뜀")
            return
        }
        let info = NotchGeometry.current()
        try expect(info.screenFrame.width > 0, "커서 화면 너비")
        guard let edge = NotchGeometry.activeScreen() else {
            throw Failure("커서 화면이 없다")
        }
        try expect(info.screenFrame.equalTo(edge.frame), "노치가 커서 화면과 다르다")
        print("  화면 \(screens.count)개 · 커서 \(edge.localizedName)")
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }

    private struct Failure: Error, CustomStringConvertible {
        var description: String
        init(_ description: String) { self.description = description }
    }
}
