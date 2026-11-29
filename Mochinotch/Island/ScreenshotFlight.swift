import AppKit
import ImageIO
import SwiftUI

/// 오른쪽 아래 스크린샷 썸네일 자리에서 노치 아래 맡기기까지 사진이 날아간다.
/// 창은 노치 판 바로 아래 층에 깔린다. 그래서 마지막에 사진 위쪽이 노치 뒤로 쏙 숨는다.
@MainActor
final class ScreenshotFlight {
    static let shared = ScreenshotFlight()

    private var window: NSPanel?
    private var hideTask: Task<Void, Never>?

    /// `end`는 노치 아래 맨 앞 사진의 가운데. 둘 다 화면 왼쪽 위가 원점인 창 좌표다.
    /// 도착하면 `landed`를 부르고, 맡기기가 같은 자리에 사진을 그린 다음 창을 걷는다.
    func fly(image: NSImage, on screen: CGRect, start: CGRect, end: CGPoint, landed: @escaping () -> Void) {
        hideTask?.cancel()
        let panel = window ?? Self.makeWindow()
        window = panel
        panel.setFrame(screen, display: false)
        let plan = FlightPlan(start: start, end: end, card: ShelfLayout.card)
        let view = ScreenshotFlightView(image: image, plan: plan, began: Date())
        panel.contentView = NSHostingView(rootView: view)
        panel.orderFrontRegardless()

        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(plan.duration))
            guard !Task.isCancelled else { return }
            landed()
            // 맡기기가 같은 자리에 사진을 그릴 때까지 한 프레임 남짓 겹쳐 둔다.
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled, let self else { return }
            self.window?.orderOut(nil)
            self.window?.contentView = nil
        }
    }

    private static func makeWindow() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // 노치 판(메뉴 막대 + 3)보다 한 칸 아래. 날아온 사진이 판 뒤로 들어간다.
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 2)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        return panel
    }

    /// 큰 스크린샷을 통째로 그리면 첫 프레임이 늦다. 날아가는 동안 보일 만큼만 줄여 읽는다.
    nonisolated static func thumbnail(_ url: URL, maxPixel: CGFloat) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    /// macOS가 지금 띄워 둔 오른쪽 아래 썸네일 창의 실제 위치. 못 찾으면 계산한 자리로 돌아간다.
    static func liveThumbnailRect(in screen: NSScreen) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let screenTopLeft = CGRect(
            x: screen.frame.minX,
            y: primaryHeight - screen.frame.maxY,
            width: screen.frame.width,
            height: screen.frame.height
        )
        for info in list {
            guard let owner = info[kCGWindowOwnerName as String] as? String,
                  owner.caseInsensitiveCompare("screencaptureui") == .orderedSame,
                  let raw = info[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: raw as CFDictionary) else { continue }
            guard bounds.width >= 40, bounds.width <= 360,
                  bounds.height >= 30, bounds.height <= 260,
                  screenTopLeft.contains(CGPoint(x: bounds.midX, y: bounds.midY)),
                  bounds.midX > screenTopLeft.midX,
                  bounds.midY > screenTopLeft.midY else { continue }
            return CGRect(
                x: bounds.minX - screenTopLeft.minX,
                y: bounds.minY - screenTopLeft.minY,
                width: bounds.width,
                height: bounds.height
            )
        }
        return nil
    }

    /// macOS가 띄우는 떠 있는 썸네일 자리. 화면 오른쪽 아래, 사진 비율 그대로다.
    static func thumbnailRect(in screen: NSScreen, aspect: CGFloat) -> CGRect {
        let visible = screen.visibleFrame
        let frame = screen.frame
        let maxWidth = min(196, frame.width * 0.14)
        let maxHeight: CGFloat = 150
        var width = maxWidth
        var height = width / max(aspect, 0.1)
        if height > maxHeight {
            height = maxHeight
            width = height * aspect
        }
        let margin: CGFloat = 18
        let x = visible.maxX - frame.minX - margin - width
        // 창 좌표는 위가 0이다.
        let bottomFromTop = frame.maxY - visible.minY
        let y = bottomFromTop - margin - height
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

/// 날아가는 모양을 정하는 숫자. 손잡이는 출발점과 도착점 사이 거리에 대한 비율이다.
private struct FlightTuning {
    /// 출발 손잡이. 출발점에서 (가로 비율, 세로 비율)만큼. 음수 가로는 왼쪽, 음수 세로는 위쪽.
    var handleA: (CGFloat, CGFloat)
    /// 도착 손잡이. 도착점에서 (가로 비율, 세로 비율)만큼. 양수 세로는 아래쪽.
    var handleB: (CGFloat, CGFloat)
    /// 출발 전에 뒤로 당겨지는 시간과 거리.
    var windup: Double
    var pullback: CGPoint
    /// 휘어 올라가는 시간과, 그 처음·끝 속도. 길 전체를 1로 본다.
    var travel: Double
    var launch: Double
    var arrive: Double
    /// 노치 안으로 더 들어가는 높이, 잦아드는 빠르기, 출렁이는 반 박자 수. 반 박자가 정수라야 제자리에서 멈춘다.
    var plugLift: CGFloat
    var plugDecay: Double
    var plugWaves: Double
    /// 움직이는 쪽으로 늘어나는 세기.
    var stretch: CGFloat
    /// 뒤쪽이 좁아지는 기울기(도). 앞이 끌려가고 뒤가 멀어지는 느낌이다.
    var taper: Double
    /// 늘어날 때 앞쪽을 붙잡아 두는 정도. 1이면 앞은 길 위에 있고 뒤만 꼬리처럼 늘어진다.
    var trailing: CGFloat

    /// 오른쪽 아래로 세게 당겼다가 탁 놓여, 크게 휘며 쭉 끌려간다. 노치에 꽂힌 뒤 두어 번 튕겨 앉는다.
    static let pull = FlightTuning(
        handleA: (-0.62, 0), handleB: (0, 0.5),
        windup: 0.2, pullback: CGPoint(x: 28, y: 12),
        travel: 0.5, launch: 2.9, arrive: 0.35,
        plugLift: 28, plugDecay: 4.2, plugWaves: 3,
        stretch: 0.42, taper: 24, trailing: 1
    )
}

/// 날아가는 길. 썸네일 자리에서 출발해, 꺾이지 않는 한 줄 곡선으로 노치에 빨려 올라간다.
/// 노치에 닿으면 조금 더 들어갔다가 말랑하게 튕겨 앉는다.
struct FlightPlan {
    let start: CGRect
    let end: CGPoint
    let card: CGFloat
    private let tuning = FlightTuning.pull

    /// 숫자는 1배속으로 맞춰 두고 이 비율로 늦춘다. 모양은 그대로, 시간만 늘어난다.
    private let tempo = 0.9
    private let plugOmega = 14.0
    private var plug: Double { tuning.plugWaves * .pi / plugOmega }
    var duration: Double { (tuning.windup + tuning.travel + plug) / tempo }

    struct Pose {
        var center: CGPoint
        var size: CGSize
        var tilt: Double
        var border: CGFloat
        var corner: CGFloat
        var opacity: Double
        var shadow: Double
        /// 움직이는 쪽으로 늘어나는 정도와 그 방향.
        var stretch: CGFloat
        var heading: Double
        /// 뒤쪽이 좁아지는 기울기(도).
        var taper: Double
        /// 화면 축 기준으로 눌리는 정도.
        var squishX: CGFloat
        var squishY: CGFloat
    }

    private let origin: CGPoint
    private let handleA: CGPoint
    private let handleB: CGPoint
    /// 길이를 따라 고르게 움직이도록 미리 잰 표. 휘는 곳에서 갑자기 빨라지지 않는다.
    private let table: [(length: CGFloat, t: CGFloat)]
    private let length: CGFloat

    init(start: CGRect, end: CGPoint, card: CGFloat) {
        self.start = start
        self.end = end
        self.card = card
        let tuning = FlightTuning.pull
        let origin = CGPoint(x: start.midX, y: start.midY)
        let dx = origin.x - end.x
        let dy = origin.y - end.y
        let a = CGPoint(x: origin.x + dx * tuning.handleA.0, y: origin.y + dy * tuning.handleA.1)
        let b = CGPoint(x: end.x + dx * tuning.handleB.0, y: end.y + dy * tuning.handleB.1)
        self.origin = origin
        handleA = a
        handleB = b
        var rows: [(CGFloat, CGFloat)] = [(0, 0)]
        var total: CGFloat = 0
        var last = origin
        let steps = 160
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps)
            let point = Self.bezier(origin, a, b, end, t)
            total += hypot(point.x - last.x, point.y - last.y)
            rows.append((total, t))
            last = point
        }
        table = rows
        length = max(1, total)
    }

    func pose(at time: Double) -> Pose {
        // 안쪽 시계. 늘어남과 기울기는 이 시계의 빠르기로 재서, 늦춰도 모양은 같다.
        let seconds = time * tempo
        let here = point(at: seconds)
        let before = point(at: seconds - 1.0 / 120)
        let velocity = CGPoint(x: (here.x - before.x) * 120, y: (here.y - before.y) * 120)
        let speed = hypot(velocity.x, velocity.y)
        let heading = speed > 1 ? atan2(Double(velocity.y), Double(velocity.x)) : 0
        let progress = self.progress(seconds)

        // 크기는 앞쪽에서 빨리 줄어 노치 앞에서는 이미 맡기기 사진만 해진다.
        let shrink = CGFloat(1 - pow(1 - min(1, max(0, Double(progress) * 1.35)), 2.2))
        let width = Self.lerp(start.width, card, shrink)
        let height = Self.lerp(start.height, card, shrink)

        // 당겨지는 동안 가로로 눌리고, 놓이는 순간 풀린다. 당김이 없으면 집어 들 때 살짝 눌린다.
        let windup = tuning.windup
        let coil = windup > 0
            ? CGFloat(sin(.pi * min(1, max(0, seconds / windup))))
            : Self.bump(seconds, at: 0.03, width: 0.045) * 0.6
        // 노치에서 튕겨 내려와 앉는 순간 세로로 한 번 눌린다.
        let landAt = windup + tuning.travel + .pi / plugOmega * 1.4
        let land = Self.bump(seconds, at: landAt, width: 0.07)
        let squishX = 1 + 0.14 * coil + 0.1 * land
        let squishY = 1 - 0.14 * coil - 0.12 * land

        // 끌려가는 쪽으로 기울고, 끝에서는 맡기기 맨 앞 사진처럼 -3도.
        let lean = max(-11, min(11, -Double(velocity.x) / 380))
        let settle = Self.smooth(min(1, max(0, Double(progress))))
        let tilt = lean * (1 - settle * 0.6) + -3 * settle

        let pace = tanh(Double(speed) / 4200)
        let stretch = CGFloat(Double(tuning.stretch) * pace)
        // 앞쪽은 길 위에 두고 뒤쪽만 늘인다. 늘어난 만큼 가운데가 뒤로 물러난다.
        let tail = stretch * max(width, height) / 2 * tuning.trailing
        let center = CGPoint(
            x: here.x - CGFloat(cos(heading)) * tail,
            y: here.y - CGFloat(sin(heading)) * tail
        )
        return Pose(
            center: center,
            size: CGSize(width: width, height: height),
            tilt: tilt,
            border: Self.lerp(0, 2, shrink),
            corner: Self.lerp(10, 7, shrink),
            opacity: min(1, max(0, seconds / 0.05)),
            shadow: Double(1 - 0.75 * shrink),
            stretch: stretch,
            heading: heading,
            taper: tuning.taper * pace,
            squishX: squishX,
            squishY: squishY
        )
    }

    /// 길을 따라 간 정도. 처음·끝 속도를 맞춘 3차 곡선이라 출발 기세와 도착 속도가 시안마다 다르다.
    private func progress(_ seconds: Double) -> CGFloat {
        let t = seconds - tuning.windup
        guard t > 0 else { return 0 }
        guard t < tuning.travel else { return 1 }
        let u = t / tuning.travel
        let v0 = tuning.launch
        let v1 = tuning.arrive
        let b = 3 - 2 * v0 - v1
        let c = v0 + v1 - 2
        return CGFloat(v0 * u + b * u * u + c * u * u * u)
    }

    private func point(at seconds: Double) -> CGPoint {
        let t = max(0, seconds)
        if t < tuning.windup {
            // 뒤로 당겨진다. 고무줄처럼 끝에서 가장 멀다.
            let pull = CGFloat(sin(.pi / 2 * t / tuning.windup))
            return CGPoint(x: origin.x + tuning.pullback.x * pull, y: origin.y + tuning.pullback.y * pull)
        }
        let progress = self.progress(t)
        var point = pathPoint(progress)
        if t - tuning.windup < tuning.travel {
            // 놓는 순간에는 당겨진 자리에서 출발한다. 처음 몇 프레임 동안 그 차이를 풀어 준다.
            let release = CGFloat(max(0, 1 - (t - tuning.windup) / 0.12))
            point.x += tuning.pullback.x * release * release
            point.y += tuning.pullback.y * release * release
            return point
        }
        // 노치 안으로 들어갔다 나와 잦아든다. 위로 갈수록 y가 작다.
        let tau = t - tuning.windup - tuning.travel
        let lift = tuning.plugLift * CGFloat(exp(-tuning.plugDecay * tau) * sin(plugOmega * tau))
        point.y -= lift
        return point
    }

    private func pathPoint(_ progress: CGFloat) -> CGPoint {
        let target = min(length, max(0, progress * length))
        var low = 0
        var high = table.count - 1
        while high - low > 1 {
            let mid = (low + high) / 2
            if table[mid].length < target { low = mid } else { high = mid }
        }
        let a = table[low]
        let b = table[high]
        let span = max(0.0001, b.length - a.length)
        let t = a.t + (b.t - a.t) * (target - a.length) / span
        return Self.bezier(origin, handleA, handleB, end, t)
    }

    private static func bezier(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint, _ t: CGFloat) -> CGPoint {
        let u = 1 - t
        let a = u * u * u
        let b = 3 * u * u * t
        let c = 3 * u * t * t
        let d = t * t * t
        return CGPoint(
            x: a * p0.x + b * p1.x + c * p2.x + d * p3.x,
            y: a * p0.y + b * p1.y + c * p2.y + d * p3.y
        )
    }

    private static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
    private static func smooth(_ t: Double) -> Double { t * t * (3 - 2 * t) }
    private static func bump(_ t: Double, at center: Double, width: Double) -> CGFloat {
        CGFloat(exp(-pow((t - center) / width, 2)))
    }
}

private struct ScreenshotFlightView: View {
    let image: NSImage
    let plan: FlightPlan
    let began: Date

    var body: some View {
        TimelineView(.animation) { context in
            FlightCard(image: image, pose: plan.pose(at: context.date.timeIntervalSince(began)))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
    }
}

/// 한 순간의 날아가는 사진. 움직이는 방향으로 늘어나고, 뒤쪽이 멀어지듯 좁아진다.
struct FlightCard: View {
    let image: NSImage
    let pose: FlightPlan.Pose

    var body: some View {
        let inner = CGSize(
            width: max(1, pose.size.width - pose.border * 2),
            height: max(1, pose.size.height - pose.border * 2)
        )
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fill)
            .frame(width: inner.width, height: inner.height)
            .clipShape(RoundedRectangle(cornerRadius: max(2, pose.corner - pose.border), style: .continuous))
            .padding(pose.border)
            .background(RoundedRectangle(cornerRadius: pose.corner, style: .continuous).fill(.white))
            .rotationEffect(.degrees(pose.tilt))
            // 가는 방향을 가로축에 맞춘 뒤 늘이고 뒤를 좁힌다. 그다음 원래 방향으로 돌린다.
            .rotationEffect(.radians(-pose.heading))
            .scaleEffect(x: 1 + pose.stretch, y: 1 / (1 + pose.stretch))
            .rotation3DEffect(.degrees(-pose.taper), axis: (x: 0, y: 1, z: 0), perspective: 0.7)
            .rotationEffect(.radians(pose.heading))
            .scaleEffect(x: pose.squishX, y: pose.squishY)
            .shadow(color: .black.opacity(0.22 + 0.16 * pose.shadow), radius: 2.5 + 9 * pose.shadow, y: 1 + 5 * pose.shadow)
            .opacity(pose.opacity)
            .position(pose.center)
    }
}
