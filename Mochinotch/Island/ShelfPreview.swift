import AppKit
import Quartz

/// 맡긴 파일을 훑어보기로 연다. 노치 창은 키 창이 되지 않아 훑어보기가 주인을 찾지 못한다.
/// 보이지 않는 작은 창을 키 창으로 세워 훑어보기의 주인으로 삼는다.
@MainActor
final class ShelfPreview: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = ShelfPreview()

    private var urls: [URL] = []
    private var index = 0
    private var host: PreviewHostWindow?

    func show(_ urls: [URL], selecting index: Int) {
        guard !urls.isEmpty, let panel = QLPreviewPanel.shared() else { return }
        self.urls = urls
        self.index = min(max(0, index), urls.count - 1)
        NSApp.activate(ignoringOtherApps: true)
        let host = self.host ?? PreviewHostWindow(owner: self)
        self.host = host
        host.makeKeyAndOrderFront(nil)
        if panel.isVisible, panel.dataSource === self {
            panel.reloadData()
            panel.currentPreviewItemIndex = self.index
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    /// 맡기기에서 빠진 파일은 훑어보기에서도 닫는다.
    func drop(_ removed: [URL]) {
        guard !removed.isEmpty, urls.contains(where: removed.contains) else { return }
        urls.removeAll { removed.contains($0) }
        guard let panel = QLPreviewPanel.shared(), panel.isVisible, panel.dataSource === self else { return }
        if urls.isEmpty {
            panel.orderOut(nil)
        } else {
            panel.reloadData()
        }
    }

    /// 숨김 임시 스크린샷이 최종 이름으로 바뀌면 훑어보기 주소도 같이 바꾼다.
    func replace(_ old: URL, with new: URL) {
        var changed = false
        for index in urls.indices where urls[index] == old {
            urls[index] = new
            changed = true
        }
        guard changed, let panel = QLPreviewPanel.shared(), panel.isVisible, panel.dataSource === self else { return }
        panel.reloadData()
    }

    fileprivate func begin(_ panel: QLPreviewPanel) {
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        panel.currentPreviewItemIndex = index
    }

    fileprivate func end(_ panel: QLPreviewPanel) {
        panel.dataSource = nil
        panel.delegate = nil
        host?.orderOut(nil)
        // 앞에 있던 앱으로 돌아간다. 메뉴 막대 앱이 앞에 남아 있으면 키보드 입력을 가로챈다.
        NSApp.hide(nil)
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { urls.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated {
            guard urls.indices.contains(index) else { return nil }
            return urls[index] as NSURL
        }
    }
}

/// 훑어보기의 주인 노릇만 하는 투명한 창. 화면에는 아무것도 그리지 않는다.
private final class PreviewHostWindow: NSWindow {
    private weak var owner: ShelfPreview?

    init(owner: ShelfPreview) {
        self.owner = owner
        super.init(
            contentRect: NSRect(x: -100, y: -100, width: 1, height: 1),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        alphaValue = 0
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .ignoresCycle, .transient]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { owner?.begin(panel) }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { owner?.end(panel) }
    }
}
