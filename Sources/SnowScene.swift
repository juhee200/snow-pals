import AppKit
import QuartzCore

/// 눈이 쌓일 수 있는 가로선 하나. 창의 윗변(지붕) 또는 화면 바닥이다.
/// 좌표는 화면 좌상단 원점, y 아래 방향이다.
struct Surface {
    let key: Int                              // 창 번호. 바닥은 SnowScene.floorKey
    let y: CGFloat                            // 윗변의 y
    let left: CGFloat                         // 창 왼쪽 변의 x. 쌓인 눈 배열 0번 칸의 위치
    let right: CGFloat                        // 창 오른쪽 변의 x
    let radius: CGFloat                       // 창 모서리 곡선의 반지름. 바닥은 0
    var segments: [ClosedRange<CGFloat>]      // 다른 창에 가려지지 않은 구간
}

/// 창 하나에 쌓인 눈. 창 번호로 찾는다.
struct Pile {
    var heights: [CGFloat]
    var lastSeen: TimeInterval
    var lastOrigin: CGPoint?      // 직전에 확인한 창 좌상단
    var velocity = CGVector.zero  // 창의 이동 속도(pt/s). 조회값의 떨림을 줄이려고 서서히 따라가게 한다.
    var shedding: CGFloat = 0     // 아직 털어 내지 않은 비율. 약 0.33초에 걸쳐 나눠서 덜어 낸다.
    var shedVelocity = CGVector.zero   // 털리는 눈이 이어받을 속도
}

private struct Flake {
    var x: CGFloat, y: CGFloat
    var speed: CGFloat
    var phase: CGFloat
    let layer: CALayer
    // 창을 옮겨 털려 나온 눈은 life 동안 튀어 올랐다가 흐려지며 사라진다.
    var vx: CGFloat = 0, vy: CGFloat = 0
    var life: TimeInterval = 0
    var gravity: CGFloat = 0
    var drag: CGFloat = 0          // 초당 속도 감쇠율. 가루눈은 크게 줘서 공중에 머물게 한다.
    var isBurst = false            // 창 털기로 날리는 눈(마스크 없이 공중에 흩날림)
}

/// 캐릭터 한 종의 그림 묶음. walk(걷는 모습)와 idle(멈춰 있을 때 모습)을 가진다.
struct PalSpriteSet {
    let walk: CGImage
    let idle: CGImage?
}

/// 창 지붕 위에서만 걷는 캐릭터. 바닥으로 내려오지 않는다.
private final class Pal {
    let layer = CALayer()
    var kind: PalKind = .penguin
    var spriteSet: PalSpriteSet?   // 번들 또는 사용자 폴더 그림. 없으면 내장 도형 캐릭터를 쓴다.
    var showingIdle = false
    var placed = false
    var walking = true
    var surfaceKey = 0
    var relX: CGFloat = 0          // 올라선 창 기준 x. 창이 움직이면 같이 움직인다.
    var facing: CGFloat = 1
    var stateTimer: TimeInterval = 0
    var animClock: TimeInterval = 0
    var fade: Double = 0
    var velocity: CGFloat = 0      // 현재 걷는 속도(pt/s). 목표 속도로 서서히 바뀐다.
    var turn: CGFloat = 1          // 화면에 보이는 좌우 방향(-1...1). facing으로 서서히 돌아선다.
    var stride: CGFloat = 0        // 걸음 위상. 걸은 거리에 비례해 늘어난다.
    var snowDepth: CGFloat = 0     // 발밑 눈 높이. 칸 사이 단차에 튀지 않게 서서히 따라간다.
}

/// 바닥 눈굴(개미굴) 그래프의 노드와 통로 간선.
private struct BurrowNode {
    let id: Int
    var pos: CGPoint          // 시뮬레이션 좌표 (좌상단 원점)
}

private struct BurrowEdge {
    let from: Int
    let to: Int
    var progress: CGFloat     // 0...1 (클릭 굴착 시 0→1 진행, 드래그 시 1)
}

/// 바닥 눈굴을 파고 지하 통로를 탐험하는 캐릭터.
private final class BurrowDigger {
    let layer = CALayer()
    var kind: PalKind = .penguin
    var spriteSet: PalSpriteSet?
    var showingIdle = false
    var diggingEdgeIndex: Int?
    var currentNodeId: Int?
    var targetNodeId: Int?
    var edgeProgress: CGFloat = 0
    var pos: CGPoint = .zero
    var facing: CGFloat = 1
    var turn: CGFloat = 1
    var slopeAngle: CGFloat = 0
    var stride: CGFloat = 0
    var animClock: TimeInterval = 0
    var stateTimer: TimeInterval = 0
    var walking = true
    var fade: Double = 0
    var sprayCooldown: TimeInterval = 0
}

/// 모니터 한 대의 눈·쌓인 눈·캐릭터를 계산하고 CALayer로 그린다.
final class SnowScene {
    static let floorKey = -1
    private static let column: CGFloat = 3        // 쌓인 눈 배열 한 칸의 너비(pt)
    private static let floorOpenMultiplier: CGFloat = 2.5    // 창 양옆(탁 트인 바닥) 눈 쌓임 배율
    private static let floorUnderMultiplier: CGFloat = 0.45  // 창 아래(가려진 바닥) 살짝 들이치는 눈 배율
    private static let pileLifetime: TimeInterval = 600
    private static let flakeImage = Sprites.flakeImage()
    /// 창 모서리 반지름. 창마다 실제 값을 읽을 방법이 없어 macOS 버전별 대푯값을 쓴다.
    private static let cornerRadius: CGFloat =
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26 ? 20 : 10

    let rootLayer = CALayer()
    private let outsideHost = CALayer()        // 창 바깥 영역만 보이도록 마스킹되는 컨테이너
    private let outsideMask = CAShapeLayer()
    private let flakeHost = CALayer()
    private let floorPileShade = CAShapeLayer()
    private let floorPileLayer = CAShapeLayer()
    private let burrowContainer = CALayer()     // 바닥 눈 윤곽으로 마스킹되는 눈굴 컨테이너
    private let burrowClipMask = CAShapeLayer()
    private let burrowRimLayer = CAShapeLayer()
    private let burrowInteriorLayer = CAShapeLayer()
    private let burrowPalHost = CALayer()
    private let sweeperLayer = CALayer()
    private let pileShade = CAShapeLayer()     // 창 지붕 눈 더미 윗선에 비치는 옅은 하늘색 띠
    private let pileLayer = CAShapeLayer()
    private let burstHost = CALayer()          // 창을 흔들어 털려 날아가는 눈덩이·가루눈
    private let palHost = CALayer()

    private var size: CGSize
    private var leftInset: CGFloat
    private var rightInset: CGFloat
    private var topInset: CGFloat
    private var bottomInset: CGFloat
    private var floorY: CGFloat
    private let scale: CGFloat
    private let pointsPerCm: CGFloat           // 모니터 실제 물리 크기 기준 1cm당 pt
    private let maxHeight: CGFloat             // 한 칸에 쌓이는 최대 높이(pt)

    private var surfaces: [Surface] = []
    private var windowRects: [CGRect] = []     // 눈송이를 숨길 창 안쪽 영역
    private var suspended = false              // 전체 화면 창이 있으면 true
    private var piles: [Int: Pile] = [:]
    private var flakes: [Flake] = []
    private var sparePool: [CALayer] = []
    private var burstPool: [CALayer] = []
    private var pals: [Pal] = []
    private var palImages: [PalKind: [PalPose: CGImage]] = [:]
    private var spriteSets: [PalSpriteSet] = []
    private var sweeperImage: CGImage?
    private var sweeperActive = false
    private var sweeperX: CGFloat = 0
    private var sweeperFacing: CGFloat = 1
    private var sweeperClock: TimeInterval = 0

    private var clock: TimeInterval = 0
    private var spawnDebt: Double = 0
    private var pilesDirty = true
    private var lastPileBuild: TimeInterval = -1

    // 바닥 눈굴(개미굴) 상태
    private var burrowNodes: [BurrowNode] = []
    private var burrowEdges: [BurrowEdge] = []
    private var nextBurrowNodeId = 1
    private var lastBurrowTipNodeId: Int?
    private var pendingBurrowTargets: [CGPoint] = []
    private var burrowDiggers: [BurrowDigger] = []
    private var burrowDirty = false
    private var burrowPressPoint: CGPoint?
    private var burrowDragging = false
    private var activeDragNodeId: Int?
    private var activeDragDigger: BurrowDigger?

    var snowing = true
    var intensity: Double = 1
    /// 창 위를 걷는 캐릭터의 표시 배율. 발밑(아래 가운데)을 기준으로 커지고 작아진다.
    var palScale: CGFloat = 1
    var burrowEnabled = true
    var sweeperEnabled = true {
        didSet {
            if !sweeperEnabled && sweeperActive {
                sweeperActive = false
                sweeperLayer.isHidden = true
            }
        }
    }

    init(size: CGSize, leftInset: CGFloat, rightInset: CGFloat, topInset: CGFloat, bottomInset: CGFloat,
         scale: CGFloat, pointsPerCm: CGFloat) {
        self.size = size
        self.leftInset = leftInset
        self.rightInset = rightInset
        self.topInset = topInset
        self.bottomInset = bottomInset
        self.floorY = size.height - bottomInset
        self.scale = scale
        self.pointsPerCm = pointsPerCm
        self.maxHeight = max(40, ceil(pointsPerCm * 1.4))
        rootLayer.frame = CGRect(origin: .zero, size: size)
        outsideHost.frame = rootLayer.bounds
        outsideHost.contentsScale = scale
        outsideMask.frame = rootLayer.bounds
        outsideMask.fillColor = CGColor(gray: 1, alpha: 1)
        outsideMask.path = CGPath(rect: rootLayer.bounds, transform: nil)
        outsideHost.mask = outsideMask
        rootLayer.addSublayer(outsideHost)

        for layer in [flakeHost, floorPileShade, floorPileLayer] as [CALayer] {
            layer.frame = rootLayer.bounds
            layer.contentsScale = scale
            outsideHost.addSublayer(layer)
        }

        // 바닥 눈굴: floorPileLayer 윤곽으로 마스킹해 눈 표면 밖으로 삐져나오지 않게 한다.
        burrowContainer.frame = rootLayer.bounds
        burrowContainer.contentsScale = scale
        burrowClipMask.frame = rootLayer.bounds
        burrowClipMask.fillColor = CGColor(gray: 1, alpha: 1)
        burrowContainer.mask = burrowClipMask

        for layer in [burrowRimLayer, burrowInteriorLayer] {
            layer.frame = rootLayer.bounds
            layer.contentsScale = scale
            layer.fillColor = nil
            layer.lineCap = .round
            layer.lineJoin = .round
            burrowContainer.addSublayer(layer)
        }
        burrowRimLayer.strokeColor = CGColor(red: 0.70, green: 0.83, blue: 0.96, alpha: 0.95)
        burrowRimLayer.lineWidth = 52
        burrowInteriorLayer.strokeColor = CGColor(red: 0.16, green: 0.28, blue: 0.45, alpha: 0.68)
        burrowInteriorLayer.lineWidth = 44
        outsideHost.addSublayer(burrowContainer)

        burrowPalHost.frame = rootLayer.bounds
        burrowPalHost.contentsScale = scale
        outsideHost.addSublayer(burrowPalHost)

        sweeperLayer.anchorPoint = CGPoint(x: 0.5, y: 0)
        sweeperLayer.contentsScale = scale
        sweeperLayer.contentsGravity = .resizeAspect
        sweeperLayer.isHidden = true
        outsideHost.addSublayer(sweeperLayer)

        for layer in [pileShade, pileLayer, burstHost, palHost] as [CALayer] {
            layer.frame = rootLayer.bounds
            layer.contentsScale = scale
            rootLayer.addSublayer(layer)
        }
        // 외곽선과 그림자를 쓰지 않는다. 같은 모양을 1.5pt 위에 하늘색으로 한 번 더 깔아 윗선만 구분한다.
        let snowWhite = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        let snowShade = CGColor(red: 0.76, green: 0.86, blue: 0.98, alpha: 0.9)
        for layer in [pileLayer, floorPileLayer] { layer.fillColor = snowWhite }
        for layer in [pileShade, floorPileShade] {
            layer.fillColor = snowShade
            layer.frame = rootLayer.bounds.offsetBy(dx: 0, dy: 1.5)
        }
        for kind in PalKind.allCases {
            var images: [PalPose: CGImage] = [:]
            for pose in PalPose.allCases { images[pose] = Sprites.palImage(kind, pose, scale: scale) }
            palImages[kind] = images
        }
        surfaces = [Surface(key: Self.floorKey, y: floorY, left: 0, right: size.width, radius: 0,
                            segments: [0...size.width])]
    }

    // MARK: - 설정 변경

    func setPalCount(_ count: Int) {
        while pals.count > count {
            pals.removeLast().layer.removeFromSuperlayer()
        }
        while pals.count < count {
            let pal = Pal()
            pal.layer.anchorPoint = CGPoint(x: 0.5, y: 0)
            pal.layer.contentsScale = scale
            pal.layer.contentsGravity = .resizeAspect
            pal.layer.isHidden = true
            palHost.addSublayer(pal.layer)
            pals.append(pal)
        }
        skinPals()
    }

    /// 외부/번들 그림이 있으면 그 그림을, 없으면 내장 도형 캐릭터를 차례로 배정한다.
    func setSpriteSets(_ sets: [PalSpriteSet]) {
        spriteSets = sets
        skinPals()
        skinBurrowDiggers()
    }

    private static func bounds(for image: CGImage) -> CGRect {
        let aspect = CGFloat(image.width) / CGFloat(max(1, image.height))
        // 토끼 귀처럼 세로로 긴 그림은 몸통 크기를 맞추려고 높이를 조금 더 준다.
        let baseHeight: CGFloat = aspect < 0.75 ? 54 : 46
        let height = min(baseHeight, 72 / aspect)
        return CGRect(x: 0, y: 0, width: height * aspect, height: height)
    }

    private func skinPals() {
        for (index, pal) in pals.enumerated() {
            if spriteSets.isEmpty {
                pal.spriteSet = nil
                pal.showingIdle = false
                pal.kind = PalKind(rawValue: index % PalKind.allCases.count)!
                pal.layer.bounds = CGRect(origin: .zero, size: Sprites.canvas)
            } else {
                let set = spriteSets[index % spriteSets.count]
                pal.spriteSet = set
                pal.showingIdle = false
                pal.layer.bounds = Self.bounds(for: set.walk)
                pal.layer.contents = set.walk
            }
        }
    }

    func setSweeperImage(_ image: CGImage?) {
        sweeperImage = image
        guard let image else {
            sweeperActive = false
            sweeperLayer.isHidden = true
            return
        }
        let aspect = CGFloat(image.width) / CGFloat(max(1, image.height))
        let height: CGFloat = 56
        sweeperLayer.bounds = CGRect(x: 0, y: 0, width: height * aspect, height: height)
        sweeperLayer.contents = image
    }

    func clearSnow() {
        piles.removeAll()
        pilesDirty = true
        sweeperActive = false
        sweeperLayer.isHidden = true
        clearBurrows()
    }

    /// Dock 표시·숨김·크기 변경이나 다른 모니터 이동 시 쌓인 눈과 눈굴을 유지한 채 바닥 기준선(floorY)을 부드럽게 맞춘다.
    func updateInsets(left: CGFloat, right: CGFloat, top: CGFloat, bottom: CGFloat) {
        let clampedBottom = max(0, min(size.height - 60, bottom))
        let newFloorY = size.height - clampedBottom
        let changed = abs(leftInset - left) > 0.5 || abs(rightInset - right) > 0.5
            || abs(topInset - top) > 0.5 || abs(bottomInset - clampedBottom) > 0.5
        guard changed else { return }

        let deltaY = newFloorY - floorY
        leftInset = left
        rightInset = right
        topInset = top
        bottomInset = clampedBottom
        floorY = newFloorY

        if abs(deltaY) > 0.5 {
            for i in burrowNodes.indices {
                burrowNodes[i].pos.y = max(topInset + 4, min(floorY - 4, burrowNodes[i].pos.y + deltaY))
            }
            for digger in burrowDiggers {
                digger.pos.y = max(topInset + 4, min(floorY - 4, digger.pos.y + deltaY))
            }
            for i in surfaces.indices where surfaces[i].key == Self.floorKey {
                let s = surfaces[i]
                surfaces[i] = Surface(key: s.key, y: floorY, left: s.left, right: s.right,
                                      radius: s.radius, segments: s.segments)
            }
            burrowDirty = true
        }

        pilesDirty = true
        lastPileBuild = -1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outsideMask.path = buildOutsideWindowsPath()
        CATransaction.commit()
    }

    // MARK: - 창 목록 반영

    /// windows는 이 화면 기준 좌표의 창 목록이며 앞쪽 창이 먼저 온다.
    func updateWindows(_ windows: [(id: Int, pid: Int, rect: CGRect)]) {
        // 단일 창 또는 같은 앱(PID)의 전체 너비 창들(예: Chrome 전체 화면의 툴바 + 콘텐츠 창)이
        // 화면 세로 구간 전체를 덮으면 전체 화면으로 보고 눈과 캐릭터를 모두 숨긴다.
        let fullScreen = isFullScreenCovered(by: windows)
        if fullScreen != suspended {
            suspended = fullScreen
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            rootLayer.isHidden = fullScreen
            if fullScreen { while !flakes.isEmpty { recycle(at: flakes.count - 1) } }
            CATransaction.commit()
        }
        if suspended { return }

        // 눈이 쌓일 지붕 대상은 높이 50pt 이상인 일반 창만 쓴다.
        let bodyWindows = windows.filter { $0.rect.height >= 50 }
        let rects = bodyWindows.map(\.rect)
        if rects != windowRects {
            lastPileBuild = -1   // 창이 움직이는 동안은 매 프레임 눈 더미를 다시 그린다.
            windowRects = rects
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            outsideMask.path = buildOutsideWindowsPath()
            CATransaction.commit()
        }
        let radius = Self.cornerRadius
        var next: [Surface] = []
        for (index, window) in bodyWindows.enumerated() {
            let y = window.rect.minY
            shakeIfMoved(id: window.id, rect: window.rect)

            let columns = Int(window.rect.width / Self.column) + 1
            var pile = piles[window.id] ?? Pile(heights: [], lastSeen: clock)
            if pile.heights.count != columns {
                pile.heights = Array(pile.heights.prefix(columns))
                    + Array(repeating: 0, count: max(0, columns - pile.heights.count))
            }
            pile.lastSeen = clock
            pile.lastOrigin = window.rect.origin
            piles[window.id] = pile

            // 메뉴 막대에 붙은 창과 화면 밖 창에는 눈을 쌓지 않는다.
            guard y > topInset + 6, y < floorY - 4 else { continue }
            // 모서리 곡선이 가파른 바깥쪽 30% 구간은 눈이 얹힐 면이 없으므로 뺀다.
            let lower = max(window.rect.minX + radius * 0.3, 0)
            let upper = min(window.rect.maxX - radius * 0.3, size.width)
            guard upper - lower >= 12 else { continue }
            var segments = [lower...upper]
            for front in bodyWindows[..<index] where front.rect.minY < y + radius && front.rect.maxY > y - 1 {
                segments = Self.subtract(front.rect.minX...front.rect.maxX, from: segments)
            }
            segments.removeAll { $0.upperBound - $0.lowerBound < 12 }
            if !segments.isEmpty {
                next.append(Surface(key: window.id, y: y, left: window.rect.minX, right: window.rect.maxX,
                                    radius: radius, segments: segments))
            }
        }
        // 바닥은 Dock 바로 위다. 바닥 선을 덮은 창 구간은 뺀다.
        var floorSegments = [0...size.width]
        for window in bodyWindows where window.rect.minY < floorY && window.rect.maxY > floorY - 1 {
            floorSegments = Self.subtract(window.rect.minX...window.rect.maxX, from: floorSegments)
        }
        floorSegments.removeAll { $0.upperBound - $0.lowerBound < 12 }
        let floorColumns = Int(size.width / Self.column) + 1
        var floorPile = piles[Self.floorKey] ?? Pile(heights: Array(repeating: 0, count: floorColumns), lastSeen: clock)
        floorPile.lastSeen = clock
        piles[Self.floorKey] = floorPile
        if !floorSegments.isEmpty {
            next.append(Surface(key: Self.floorKey, y: floorY, left: 0, right: size.width, radius: 0,
                                segments: floorSegments))
        }
        surfaces = next
        // Space 전환으로 잠시 사라진 창의 눈은 10분 동안 보관한다.
        piles = piles.filter { clock - $0.value.lastSeen < Self.pileLifetime }
        pilesDirty = true
    }

    /// 같은 앱(PID)의 전체 너비 창들이 이 모니터의 세로 작업 영역 전체를 빈틈없이 덮는지 검사한다.
    /// Chrome처럼 전체 화면에서 툴바 창과 콘텐츠 창이 분리되는 앱도 정확히 감지한다.
    private func isFullScreenCovered(by windows: [(id: Int, pid: Int, rect: CGRect)]) -> Bool {
        let effectiveTop = max(topInset, 44)
        var spansByPID: [Int: [(CGFloat, CGFloat)]] = [:]
        for window in windows {
            let rect = window.rect
            guard rect.minX <= leftInset + 4,
                  rect.maxX >= size.width - rightInset - 4,
                  rect.maxY > 0, rect.minY < size.height
            else { continue }
            spansByPID[window.pid, default: []].append((rect.minY, rect.maxY))
        }
        for spans in spansByPID.values {
            let sorted = spans.sorted { $0.0 < $1.0 }
            var curStart = sorted[0].0
            var curEnd = sorted[0].1
            for (start, end) in sorted.dropFirst() {
                if start <= curEnd + 2 {
                    curEnd = max(curEnd, end)
                } else {
                    if curStart <= effectiveTop + 4 && curEnd >= floorY - 4 { return true }
                    curStart = start
                    curEnd = end
                }
            }
            if curStart <= effectiveTop + 4 && curEnd >= floorY - 4 { return true }
        }
        return false
    }

    /// 창이 움직이면 털어 낼 비율을 정한다. 실제로 덜어 내는 일은 stepShedding이 여러 프레임에 나눠서 한다.
    /// - 이동 거리: 2000pt당 전부(50pt 이동에 2.5%).
    /// - 속도 변화: 출발·정지·방향 전환처럼 속도가 급히 바뀔 때 3000pt/s당 전부. 일정한 속도로 끄는 동안은 털리지 않는다.
    private func shakeIfMoved(id: Int, rect: CGRect) {
        guard var pile = piles[id], let last = pile.lastOrigin else { return }
        let dx = rect.minX - last.x, dy = rect.minY - last.y
        if dx == 0 && dy == 0 && pile.velocity == .zero { return }
        let elapsed = CGFloat(clock - pile.lastSeen)
        // 오래 안 보이다 다른 위치에 나타난 창은 이동으로 보지 않는다.
        guard elapsed > 0, elapsed < 0.5 else {
            pile.velocity = .zero
            piles[id] = pile
            return
        }
        let old = pile.velocity
        var velocity = CGVector(dx: old.dx + (dx / elapsed - old.dx) * 0.15,
                                dy: old.dy + (dy / elapsed - old.dy) * 0.15)
        if dx == 0 && dy == 0 && hypot(velocity.dx, velocity.dy) < 5 { velocity = .zero }
        // 조회 간격이 고르지 않아 생기는 속도 떨림은 무시한다.
        let deadZone = 40 + 0.1 * min(hypot(old.dx, old.dy), hypot(velocity.dx, velocity.dy))
        let jolt = max(0, hypot(velocity.dx - old.dx, velocity.dy - old.dy) - deadZone)
        let fraction = hypot(dx, dy) / 2000 + jolt / 3000
        if fraction > 0 {
            pile.shedding = min(1, pile.shedding + fraction)
            pile.shedVelocity = old
        }
        pile.velocity = velocity
        piles[id] = pile
    }

    /// 털기로 정해진 비율을 초당 최대 300%p 속도로 덜어 내고, 창 전체 너비에서 고르게 눈덩이와 가루눈을 날린다.
    private func stepShedding(_ dt: TimeInterval) {
        for key in Array(piles.keys) {
            guard var pile = piles[key], pile.shedding > 0.001, let origin = pile.lastOrigin else { continue }
            let fraction = min(pile.shedding, CGFloat(dt) * 3)
            pile.shedding -= fraction
            var candidates: [(x: CGFloat, y: CGFloat, removed: CGFloat)] = []
            for index in pile.heights.indices where pile.heights[index] > 0.3 {
                let h = pile.heights[index]
                let removed = h * fraction
                let x = origin.x + CGFloat(index) * Self.column
                if x > 0, x < size.width, Double.random(in: 0...1) < Double(removed) / 0.75 {
                    candidates.append((x, origin.y - .random(in: 0...h), removed))
                }
                pile.heights[index] -= removed
            }
            if candidates.count > 24 { candidates.shuffle() }
            for item in candidates.prefix(24) {
                spawnClump(x: item.x, y: item.y, carry: pile.shedVelocity)
                if item.removed > 0.4 && Double.random(in: 0...1) < 0.7 {
                    spawnPowder(x: item.x + .random(in: -8...8), y: item.y, carry: pile.shedVelocity)
                }
            }
            piles[key] = pile
            pilesDirty = true
            lastPileBuild = -1     // 눈이 줄어드는 동안은 매 프레임 다시 그린다.
        }
    }

    private static func subtract(_ cut: ClosedRange<CGFloat>, from segments: [ClosedRange<CGFloat>]) -> [ClosedRange<CGFloat>] {
        var result: [ClosedRange<CGFloat>] = []
        for segment in segments {
            if cut.upperBound <= segment.lowerBound || cut.lowerBound >= segment.upperBound {
                result.append(segment)
                continue
            }
            if cut.lowerBound > segment.lowerBound { result.append(segment.lowerBound...cut.lowerBound) }
            if cut.upperBound < segment.upperBound { result.append(cut.upperBound...segment.upperBound) }
        }
        return result
    }

    // MARK: - 지붕 선과 쌓인 눈 높이

    /// x 위치에서 지붕 선의 y. 창 모서리에서는 곡선을 따라 내려간다.
    private func baseline(_ surface: Surface, at x: CGFloat) -> CGFloat {
        let r = surface.radius
        let distance = min(x - surface.left, surface.right - x)
        guard r > 0, distance < r else { return surface.y }
        let k = r - max(0, distance)
        return surface.y + r - (r * r - k * k).squareRoot()
    }

    private func rawHeight(_ surface: Surface, at x: CGFloat) -> CGFloat {
        guard let heights = piles[surface.key]?.heights else { return 0 }
        let index = Int((x - surface.left) / Self.column)
        return heights.indices.contains(index) ? heights[index] : 0
    }

    /// 구간 양 끝에서는 높이를 줄여 눈 더미 끝을 둥글게 만든다.
    private func taper(_ segment: ClosedRange<CGFloat>, at x: CGFloat, width: CGFloat) -> CGFloat {
        let edge = min(x - segment.lowerBound, segment.upperBound - x)
        let t = max(0, min(1, edge / width))
        return t * (2 - t)
    }

    private func height(_ surface: Surface, _ segment: ClosedRange<CGFloat>, at x: CGFloat) -> CGFloat {
        rawHeight(surface, at: x) * taper(segment, at: x, width: 8)
    }

    /// 화면에 그릴 높이. 주변 5칸 평균으로 고르게 한 뒤 둥근 봉우리를 더해 솜처럼 보이게 한다.
    private func fluffyHeight(_ surface: Surface, _ segment: ClosedRange<CGFloat>, at x: CGFloat) -> CGFloat {
        var sum: CGFloat = 0
        for offset in -2...2 { sum += rawHeight(surface, at: x + CGFloat(offset) * Self.column) }
        let smooth = sum / 5
        let rel = x - surface.left
        let phase = CGFloat(abs(surface.key) % 7)
        let puff = 2.6 * abs(sin(rel * 0.19 + phase)) + 1.6 * abs(sin(rel * 0.11 + 1.3 + phase))
        // 1.2pt를 빼서 얇게 깔린 눈은 봉우리 부분만 뭉치로 보이게 한다. 창 윗변 전체에 흰 선이 생기지 않는다.
        return max(0, smooth + min(1, smooth / 4) * puff - 1.2) * taper(segment, at: x, width: 10)
    }

    private func segment(of surface: Surface, containing x: CGFloat) -> ClosedRange<CGFloat>? {
        surface.segments.first { $0.contains(x) }
    }

    private func deposit(on surface: Surface, at x: CGFloat, multiplier: CGFloat = 1) {
        guard var pile = piles[surface.key], !pile.heights.isEmpty else { return }
        var index = max(0, min(pile.heights.count - 1, Int((x - surface.left) / Self.column)))
        // 옆 칸이 1pt 넘게 낮으면 그쪽으로 굴러 내려가 완만한 더미가 된다.
        for _ in 0..<4 {
            let left = index > 0 ? pile.heights[index - 1] : .infinity
            let right = index < pile.heights.count - 1 ? pile.heights[index + 1] : .infinity
            let lower = min(left, right)
            guard lower < pile.heights[index] - 1 else { break }
            index += (left < right) ? -1 : 1
        }
        let limit = (surface.key == Self.floorKey && !sweeperEnabled)
            ? max(maxHeight, floorY - topInset)
            : maxHeight
        for (offset, amount) in [(0, CGFloat(0.6)), (-1, 0.3), (1, 0.3)] {
            let i = index + offset
            guard pile.heights.indices.contains(i) else { continue }
            pile.heights[i] = min(limit, pile.heights[i] + amount * multiplier)
        }
        piles[surface.key] = pile
        pilesDirty = true
    }

    /// (x, fromY)에서 toY까지 내려오는 동안 처음 닿는 눈 표면을 찾는다.
    private func landing(x: CGFloat, fromY: CGFloat, toY: CGFloat) -> Surface? {
        var best: (surface: Surface, top: CGFloat)?
        for surface in surfaces {
            guard let segment = segment(of: surface, containing: x) else { continue }
            let top = baseline(surface, at: x) - height(surface, segment, at: x)
            if fromY <= top && toY >= top && (best == nil || top < best!.top) {
                best = (surface, top)
            }
        }
        return best?.surface
    }

    /// 창 아래 노출된 바닥에는 바람에 살짝 들이치는 정도로만(창 양옆보다 적게) 쌓이게 한다.
    private func driftUnderWindowToFloor(at x: CGFloat) {
        guard let floorSurface = surfaces.first(where: { $0.key == Self.floorKey }),
              segment(of: floorSurface, containing: x) != nil
        else { return }
        deposit(on: floorSurface, at: x, multiplier: Self.floorUnderMultiplier)
    }

    /// 창 옆면에 부딪혀 사라질 눈송이를 창 바깥쪽(창 양옆) 바닥에 고르게 내려앉힌다.
    private func deflectSideFlakeToFloor(hitRect: CGRect, x: CGFloat) {
        guard let floorSurface = surfaces.first(where: { $0.key == Self.floorKey }) else { return }
        let distLeft = abs(x - hitRect.minX)
        let distRight = abs(x - hitRect.maxX)
        guard min(distLeft, distRight) < 24 else {
            driftUnderWindowToFloor(at: x)
            return
        }
        let spread = CGFloat.random(in: 8...64)
        let outsideX = distLeft <= distRight ? hitRect.minX - spread : hitRect.maxX + spread
        guard segment(of: floorSurface, containing: outsideX) != nil else { return }
        deposit(on: floorSurface, at: outsideX, multiplier: Self.floorOpenMultiplier)
    }

    // MARK: - 프레임 갱신

    func step(_ dt: TimeInterval) {
        if suspended { return }
        clock += dt
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stepShedding(dt)
        stepFlakes(dt)
        stepSweeper(dt)
        stepBurrowDiggers(dt)
        stepPals(dt)
        // 눈 더미 윤곽은 1초에 10번까지만 다시 만든다.
        if pilesDirty && clock - lastPileBuild >= 0.1 {
            let windowPath = buildPilePath(for: surfaces.filter { $0.key != Self.floorKey })
            pileLayer.path = windowPath
            pileShade.path = windowPath
            let floorPath = buildPilePath(for: surfaces.filter { $0.key == Self.floorKey })
            floorPileLayer.path = floorPath
            floorPileShade.path = floorPath
            burrowClipMask.path = floorPath
            pilesDirty = false
            lastPileBuild = clock
        }
        if burrowDirty {
            let tunnelPath = buildBurrowPath()
            burrowRimLayer.path = tunnelPath
            burrowInteriorLayer.path = tunnelPath
            burrowDirty = false
        }
        CATransaction.commit()
    }

    private func stepFlakes(_ dt: TimeInterval) {
        if snowing {
            spawnDebt += dt * intensity * Double(size.width) / 60
            while spawnDebt >= 1 {
                spawnDebt -= 1
                spawnFlake()
            }
        }
        let wind = 14 * sin(clock * 0.13)
        var index = 0
        while index < flakes.count {
            var flake = flakes[index]
            if flake.life > 0 {
                flake.life -= dt
                let keep = 1 - min(1, flake.drag * dt)
                flake.vx *= keep
                flake.vy = flake.vy * keep + flake.gravity * dt
                flake.x += flake.vx * dt
                flake.y += flake.vy * dt
                if flake.life <= 0 {
                    recycle(at: index)
                    continue
                }
                flake.layer.opacity = Float(min(1, flake.life / 0.4))
                flake.layer.position = CGPoint(x: flake.x, y: size.height - flake.y)
                flakes[index] = flake
                index += 1
                continue
            }
            let previousY = flake.y
            flake.y += flake.speed * dt
            flake.x += CGFloat((wind + 10 * sin(Double(flake.phase) + clock * 1.4)) * dt)
            if let surface = landing(x: flake.x, fromY: previousY, toY: flake.y) {
                if surface.key == Self.floorKey {
                    deposit(on: surface, at: flake.x, multiplier: Self.floorOpenMultiplier)
                } else {
                    deposit(on: surface, at: flake.x)
                    driftUnderWindowToFloor(at: flake.x)
                }
                recycle(at: index)
                continue
            }
            // 창 안쪽은 집 안이므로 눈송이를 보이지 않는다. 창 옆면에 닿은 눈은 창 바깥쪽(양옆) 바닥에 쌓는다.
            let point = CGPoint(x: flake.x, y: flake.y)
            if flake.y > floorY + 8 {
                recycle(at: index)
                continue
            }
            if let hitRect = windowRects.first(where: { $0.contains(point) }) {
                deflectSideFlakeToFloor(hitRect: hitRect, x: flake.x)
                recycle(at: index)
                continue
            }
            flake.layer.position = CGPoint(x: flake.x, y: size.height - flake.y)
            flakes[index] = flake
            index += 1
        }
    }

    private func flakeLayer(diameter: CGFloat, burst: Bool = false) -> CALayer {
        let layer: CALayer
        if burst, let spare = burstPool.popLast() {
            layer = spare
        } else if !burst, let spare = sparePool.popLast() {
            layer = spare
        } else {
            layer = CALayer()
            layer.contents = Self.flakeImage
            (burst ? burstHost : flakeHost).addSublayer(layer)
        }
        layer.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        layer.opacity = Float.random(in: 0.75...1)
        layer.isHidden = false
        return layer
    }

    /// 털린 눈덩이. 창이 움직이던 속도를 이어받아 위로 살짝 튀어 오르며 사방으로 흩날린다.
    private func spawnClump(x: CGFloat, y: CGFloat, carry: CGVector) {
        let big = Double.random(in: 0...1) < 0.38
        let layer = flakeLayer(diameter: big ? .random(in: 6.5...13) : .random(in: 3.5...6.5), burst: true)
        layer.position = CGPoint(x: x, y: size.height - y)
        flakes.append(Flake(x: x, y: y, speed: 0, phase: 0, layer: layer,
                            vx: max(-520, min(520, carry.dx * 0.65)) + .random(in: -115...115),
                            vy: max(-360, min(320, carry.dy * 0.55)) + .random(in: -135 ... -20),
                            life: big ? .random(in: 1.0...1.6) : .random(in: 0.9...1.5),
                            gravity: big ? 620 : 280, drag: big ? 1.1 : 2.4, isBurst: true))
    }

    /// 털릴 때 함께 퍼지는 고운 가루눈. 공기 저항을 크게 줘서 공중에 오래 흩날린다.
    private func spawnPowder(x: CGFloat, y: CGFloat, carry: CGVector) {
        let layer = flakeLayer(diameter: .random(in: 2.2...4.8), burst: true)
        layer.position = CGPoint(x: x, y: size.height - y)
        flakes.append(Flake(x: x, y: y, speed: 0, phase: 0, layer: layer,
                            vx: max(-460, min(460, carry.dx * 0.5)) + .random(in: -140...140),
                            vy: max(-320, min(260, carry.dy * 0.4)) + .random(in: -110...15),
                            life: .random(in: 1.1...1.9),
                            gravity: 145, drag: 3.4, isBurst: true))
    }

    private func spawnFlake() {
        let diameter = CGFloat.random(in: 3.5...7.5)
        let layer = flakeLayer(diameter: diameter)
        flakes.append(Flake(x: .random(in: -20...size.width + 20), y: -10,
                            speed: 30 + diameter * 8 + .random(in: 0...15),
                            phase: .random(in: 0...(2 * .pi)), layer: layer))
    }

    private func recycle(at index: Int) {
        let flake = flakes.remove(at: index)
        flake.layer.isHidden = true
        if flake.isBurst {
            burstPool.append(flake.layer)
        } else {
            sparePool.append(flake.layer)
        }
    }

    private func spawnSweepSpray(x: CGFloat, y: CGFloat, facing: CGFloat) {
        let big = Double.random(in: 0...1) < 0.35
        let layer = flakeLayer(diameter: big ? .random(in: 5...9) : .random(in: 2.5...5))
        layer.position = CGPoint(x: x, y: size.height - y)
        flakes.append(Flake(x: x, y: y, speed: 0, phase: 0, layer: layer,
                            vx: facing * .random(in: 70...170),
                            vy: -.random(in: 80...185),
                            life: big ? .random(in: 0.55...0.95) : .random(in: 0.4...0.75),
                            gravity: big ? 620 : 420, drag: big ? 1.5 : 2.6))
    }

    /// 바닥 눈이 1cm(pointsPerCm) 이상 쌓이면 빗자루 캐릭터가 나타나 바닥을 쓸며 눈을 치운다.
    private func stepSweeper(_ dt: TimeInterval) {
        guard sweeperEnabled, sweeperImage != nil else {
            if sweeperActive {
                sweeperActive = false
                sweeperLayer.isHidden = true
            }
            return
        }
        if !sweeperActive {
            guard let floorSurface = surfaces.first(where: { $0.key == Self.floorKey }),
                  let floorPile = piles[Self.floorKey], !floorPile.heights.isEmpty
            else { return }
            var peakX: CGFloat?
            var peakHeight: CGFloat = 0
            for seg in floorSurface.segments {
                let lo = max(0, Int((seg.lowerBound - floorSurface.left) / Self.column))
                let hi = min(floorPile.heights.count - 1, Int((seg.upperBound - floorSurface.left) / Self.column))
                guard lo <= hi else { continue }
                for i in lo...hi where floorPile.heights[i] > peakHeight {
                    peakHeight = floorPile.heights[i]
                    peakX = floorSurface.left + CGFloat(i) * Self.column
                }
            }
            guard let peakX, peakHeight >= pointsPerCm else { return }
            sweeperActive = true
            sweeperClock = 0
            if peakX <= size.width * 0.5 {
                sweeperFacing = 1
                sweeperX = -38
            } else {
                sweeperFacing = -1
                sweeperX = size.width + 38
            }
        }

        let prevX = sweeperX
        sweeperX += sweeperFacing * 115 * CGFloat(dt)
        sweeperClock += dt

        if var floorPile = piles[Self.floorKey], !floorPile.heights.isEmpty {
            let leadOffset = sweeperFacing * 18
            let sweepMinX = min(prevX, sweeperX) + leadOffset - 12
            let sweepMaxX = max(prevX, sweeperX) + leadOffset + 12
            let lo = max(0, Int(floor(sweepMinX / Self.column)))
            let hi = min(floorPile.heights.count - 1, Int(ceil(sweepMaxX / Self.column)))
            if lo <= hi {
                var cleared = false
                var puffs = 0
                for i in lo...hi where floorPile.heights[i] > 0.1 {
                    let h = floorPile.heights[i]
                    floorPile.heights[i] = 0
                    cleared = true
                    if puffs < 4, h > 1.5, Double.random(in: 0...1) < 0.6 {
                        puffs += 1
                        let colX = CGFloat(i) * Self.column
                        spawnSweepSpray(x: colX, y: floorY - CGFloat.random(in: 0...h), facing: sweeperFacing)
                    }
                }
                if cleared {
                    piles[Self.floorKey] = floorPile
                    pilesDirty = true
                    lastPileBuild = -1
                    pruneBurrowsInClearedSnow()
                }
            }
        }

        let phase = CGFloat(sin(sweeperClock * 11))
        let hop = 2.8 * abs(phase)
        let stretch = 1 + 0.04 * abs(phase)
        sweeperLayer.isHidden = false
        sweeperLayer.position = CGPoint(x: sweeperX, y: size.height - floorY - 1 + hop)
        var transform = CATransform3DMakeScale(sweeperFacing * (2 - stretch), stretch, 1)
        transform = CATransform3DRotate(transform, 0.09 * phase, 0, 0, 1)
        sweeperLayer.transform = transform

        if (sweeperFacing > 0 && sweeperX > size.width + 44) || (sweeperFacing < 0 && sweeperX < -44) {
            sweeperActive = false
            sweeperLayer.isHidden = true
        }
    }

    // MARK: - 캐릭터

    private func spot(of pal: Pal) -> (surface: Surface, segment: ClosedRange<CGFloat>)? {
        guard pal.placed, let surface = surfaces.first(where: { $0.key == pal.surfaceKey }),
              let segment = segment(of: surface, containing: surface.left + pal.relX) else { return nil }
        return (surface, segment)
    }

    /// 보이는 창 지붕 가운데 너비 60pt 이상인 구간 하나를 골라 캐릭터를 올린다. 바닥은 고르지 않는다.
    private func place(_ pal: Pal) {
        var candidates: [(Surface, ClosedRange<CGFloat>)] = []
        for surface in surfaces where surface.key != Self.floorKey {
            for segment in surface.segments where segment.upperBound - segment.lowerBound >= 60 {
                candidates.append((surface, segment))
            }
        }
        guard let (surface, segment) = candidates.randomElement() else {
            pal.placed = false
            return
        }
        pal.placed = true
        pal.surfaceKey = surface.key
        pal.relX = .random(in: segment.lowerBound + 15...segment.upperBound - 15) - surface.left
        pal.facing = Bool.random() ? 1 : -1
        pal.walking = Bool.random()
        pal.stateTimer = pal.walking ? .random(in: 3...9) : .random(in: 2...4.5)
        pal.fade = 0
        pal.velocity = 0
        pal.turn = pal.facing
        pal.snowDepth = max(0, height(surface, segment, at: surface.left + pal.relX) - 1.2)
    }

    private func stepPals(_ dt: TimeInterval) {
        for pal in pals {
            pal.animClock += dt
            // 올라서 있던 지붕이 닫히거나 가려지면 다른 창 지붕으로 옮겨 간다.
            if spot(of: pal) == nil { place(pal) }
            guard let (surface, segment) = spot(of: pal) else {
                pal.layer.isHidden = true
                continue
            }
            var x = surface.left + pal.relX
            pal.stateTimer -= dt
            if pal.stateTimer <= 0 {
                pal.walking.toggle()
                pal.stateTimer = pal.walking ? .random(in: 4...10) : .random(in: 2...4.5)
                if pal.walking && Bool.random() { pal.facing = -pal.facing }
            }
            // 구간 끝에 닿으면 방향만 바꾼다. 속도는 아래에서 서서히 따라가므로 멈췄다가 돌아선다.
            let lower = segment.lowerBound + 12, upper = segment.upperBound - 12
            if x < lower { pal.facing = 1 } else if x > upper { pal.facing = -1 }
            let cruise: CGFloat = 24
            let target = (pal.walking && lower < upper) ? pal.facing * cruise : 0
            pal.velocity += (target - pal.velocity) * CGFloat(min(1, 4 * dt))
            x += pal.velocity * CGFloat(dt)
            pal.relX = x - surface.left
            pal.stride += abs(pal.velocity) * CGFloat(dt) * 0.3
            pal.turn += (pal.facing - pal.turn) * CGFloat(min(1, 10 * dt))
            let depth = max(0, height(surface, segment, at: x) - 1.2)
            pal.snowDepth += (depth - pal.snowDepth) * CGFloat(min(1, 8 * dt))

            // 걷는 정도(0...1)에 비례해 걸음마다 살짝 뛰고 좌우로 기운다. 서 있을 때는 숨 쉬거나(idle 그림이 있으면) 신나게 흔든다.
            let motion = min(1, abs(pal.velocity) / cruise)
            let step = sin(pal.stride)
            let isIdling = !pal.walking && motion < 0.15
            let hasActionIdle = isIdling && pal.spriteSet?.idle != nil
            let dance = hasActionIdle ? CGFloat(sin(pal.animClock * 6.5)) * (1 - motion) : 0
            let hop = 2.2 * abs(step) * motion + (hasActionIdle ? 1.4 * abs(dance) : 0)
            let breath = 0.025 * CGFloat(sin(pal.animClock * 2.2)) * (1 - motion)
            let stretch = 1 + breath + 0.03 * abs(step) * motion + (hasActionIdle ? 0.025 * abs(dance) : 0)
            let y = baseline(surface, at: x) - pal.snowDepth

            pal.fade = min(1, pal.fade + dt / 0.4)
            pal.layer.isHidden = false
            pal.layer.opacity = Float(pal.fade)
            pal.layer.position = CGPoint(x: x, y: size.height - y - 1 + hop)
            var transform = CATransform3DMakeScale(pal.turn * (2 - stretch) * palScale, stretch * palScale, 1)
            transform = CATransform3DRotate(transform, 0.06 * step * motion + 0.05 * dance, 0, 0, 1)
            pal.layer.transform = transform
            if let set = pal.spriteSet {
                let wantIdle = isIdling && set.idle != nil
                if wantIdle != pal.showingIdle {
                    pal.showingIdle = wantIdle
                    let image = wantIdle ? (set.idle ?? set.walk) : set.walk
                    pal.layer.bounds = Self.bounds(for: image)
                    pal.layer.contents = image
                }
            } else {
                let pose: PalPose = motion < 0.15 ? .stand : (step > 0 ? .walkA : .walkB)
                pal.layer.contents = palImages[pal.kind]?[pose]
            }
        }
    }

    // MARK: - 눈 더미 윤곽 및 창 바깥 마스크

    /// 모든 열려 있는 창과 하단 Dock 영역을 제외한 "창 바깥" 영역만 채우는 비중첩 사각형 경로(CALayer 좌표계).
    /// 창들이 서로 겹쳐 있어도 뚫리지 않도록 수평 띠 단위로 구간을 빼서 만든다.
    private func buildOutsideWindowsPath() -> CGPath {
        let path = CGMutablePath()
        let yMin = max(0, min(size.height, bottomInset))
        let layerRects: [CGRect] = windowRects.compactMap { rect in
            let y0 = max(yMin, size.height - rect.maxY)
            let y1 = min(size.height, size.height - rect.minY)
            let x0 = max(0, rect.minX)
            let x1 = min(size.width, rect.maxX)
            guard x1 > x0, y1 > y0 else { return nil }
            return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        }
        if layerRects.isEmpty {
            if size.height > yMin {
                path.addRect(CGRect(x: 0, y: yMin, width: size.width, height: size.height - yMin))
            }
            return path
        }
        var ys: [CGFloat] = [yMin, size.height]
        ys.reserveCapacity(layerRects.count * 2 + 2)
        for r in layerRects {
            ys.append(r.minY)
            ys.append(r.maxY)
        }
        ys.sort()
        var uniqueY: [CGFloat] = []
        for y in ys {
            if let last = uniqueY.last, y - last < 0.5 { continue }
            uniqueY.append(y)
        }
        for idx in 0..<(uniqueY.count - 1) {
            let y0 = uniqueY[idx]
            let y1 = uniqueY[idx + 1]
            let midY = (y0 + y1) * 0.5
            var visible: [ClosedRange<CGFloat>] = [0...size.width]
            for r in layerRects where r.minY <= midY && r.maxY >= midY {
                visible = Self.subtract(r.minX...r.maxX, from: visible)
                if visible.isEmpty { break }
            }
            for seg in visible {
                path.addRect(CGRect(x: seg.lowerBound, y: y0, width: seg.upperBound - seg.lowerBound, height: y1 - y0))
            }
        }
        return path
    }

    private func buildPilePath(for targetSurfaces: [Surface]) -> CGPath {
        let path = CGMutablePath()
        for surface in targetSurfaces {
            for segment in surface.segments {
                // 눈이 있는 연속 구간마다 닫힌 도형 하나를 만든다. 아랫변은 지붕 선(모서리 곡선 포함)을 따라간다.
                var top: [CGPoint] = []
                var bottom: [CGPoint] = []
                func flush() {
                    if top.count >= 3 {
                        path.move(to: bottom[0])
                        for p in top { path.addLine(to: p) }
                        for p in bottom.reversed() { path.addLine(to: p) }
                        path.closeSubpath()
                    }
                    top.removeAll(keepingCapacity: true)
                    bottom.removeAll(keepingCapacity: true)
                }
                var x = segment.lowerBound
                while true {
                    let base = size.height - baseline(surface, at: x)
                    let h = fluffyHeight(surface, segment, at: x)
                    if h > 0 || !top.isEmpty {
                        bottom.append(CGPoint(x: x, y: base - 0.5))
                        top.append(CGPoint(x: x, y: base + h))
                    }
                    if h <= 0 { flush() }
                    if x >= segment.upperBound { break }
                    x = min(x + 2, segment.upperBound)
                }
                flush()
            }
        }
        return path
    }

    // MARK: - 바닥 눈굴 (개미굴 클릭·드래그 굴착 & 지하 탐험)

    private func floorHeightAt(_ x: CGFloat) -> CGFloat {
        guard let floorSurface = surfaces.first(where: { $0.key == Self.floorKey }),
              let seg = segment(of: floorSurface, containing: x) else { return 0 }
        return fluffyHeight(floorSurface, seg, at: x)
    }

    /// 마우스 커서(시뮬레이션 좌표)가 창 바깥의 바닥 눈 더미 안에 있는지 판정한다.
    func isPointInFloorSnow(_ point: CGPoint) -> Bool {
        guard burrowEnabled, !suspended else { return false }
        guard point.x >= 0, point.x <= size.width, point.y >= 0, point.y <= floorY else { return false }
        // Dock 자동 숨김 상태(bottomInset == 0)에서는 화면 맨 아래 가장자리를 비워 두어 Dock 호출을 방해하지 않는다.
        if bottomInset < 4 && point.y >= size.height - 8 { return false }
        if windowRects.contains(where: { $0.contains(point) }) { return false }
        let h = floorHeightAt(point.x)
        guard h >= 14 else { return false }
        return point.y >= floorY - h - 6
    }

    private func clampedToFloorSnow(_ point: CGPoint) -> CGPoint? {
        let x = max(6, min(size.width - 6, point.x))
        let h = floorHeightAt(x)
        guard h >= 10 else { return nil }
        let topY = floorY - h + min(14, h * 0.35)
        let botY = floorY - min(14, h * 0.35)
        let y = max(topY, min(botY, point.y))
        return CGPoint(x: x, y: y)
    }

    func burrowMouseDown(at point: CGPoint) {
        guard isPointInFloorSnow(point) else {
            burrowPressPoint = nil
            burrowDragging = false
            return
        }
        burrowPressPoint = point
        burrowDragging = false
        activeDragNodeId = nil
        activeDragDigger = nil
    }

    func burrowMouseDragged(at point: CGPoint) {
        guard burrowEnabled, !suspended, let press = burrowPressPoint else { return }
        if windowRects.contains(where: { $0.contains(point) }) { return }

        if !burrowDragging {
            if hypot(point.x - press.x, point.y - press.y) < 7 { return }
            burrowDragging = true
            pendingBurrowTargets.removeAll()
            guard let startClamped = clampedToFloorSnow(press) else { return }
            let anchorId = attachStartNode(for: startClamped, preferLastTip: false)
            let startNodeId = addBurrowNode(at: startClamped)
            if hypot(nodePosition(anchorId)!.x - startClamped.x,
                     nodePosition(anchorId)!.y - startClamped.y) > 2 {
                burrowEdges.append(BurrowEdge(from: anchorId, to: startNodeId, progress: 1))
            }
            activeDragNodeId = startNodeId
            lastBurrowTipNodeId = startNodeId
            let digger = acquireDigger(near: startClamped)
            digger.diggingEdgeIndex = nil
            digger.currentNodeId = startNodeId
            digger.targetNodeId = nil
            digger.pos = startClamped
            digger.walking = true
            digger.fade = 1
            activeDragDigger = digger
            burrowDirty = true
        }

        guard let prevId = activeDragNodeId,
              let prevPos = nodePosition(prevId),
              let clamped = clampedToFloorSnow(point) else { return }
        let dist = hypot(clamped.x - prevPos.x, clamped.y - prevPos.y)
        guard dist >= 14 else { return }

        let newId = addBurrowNode(at: clamped)
        burrowEdges.append(BurrowEdge(from: prevId, to: newId, progress: 1))
        activeDragNodeId = newId
        lastBurrowTipNodeId = newId
        burrowDirty = true

        if let digger = activeDragDigger {
            let dx = clamped.x - prevPos.x
            let dy = clamped.y - prevPos.y
            if abs(dx) > 1 { digger.facing = dx >= 0 ? 1 : -1 }
            digger.pos = clamped
            digger.currentNodeId = newId
            digger.stride += dist * 0.25
            digger.slopeAngle = max(-0.38, min(0.38, atan2(dy, max(12, abs(dx))) * digger.facing * 0.6))
            for _ in 0..<2 {
                spawnSweepSpray(x: clamped.x, y: clamped.y, facing: -digger.facing)
            }
        }
    }

    func burrowMouseUp(at point: CGPoint) {
        defer {
            burrowPressPoint = nil
            burrowDragging = false
            activeDragNodeId = nil
            activeDragDigger = nil
        }
        guard burrowEnabled, !suspended else { return }
        if burrowDragging {
            if let digger = activeDragDigger {
                digger.walking = false
                digger.stateTimer = .random(in: 2.0...4.0)
            }
            return
        }
        guard let press = burrowPressPoint else { return }
        let targetRaw = isPointInFloorSnow(point) ? point : press
        guard let target = clampedToFloorSnow(targetRaw) else { return }
        startClickDig(to: target)
    }

    private func startClickDig(to target: CGPoint, forcedDigger: BurrowDigger? = nil) {
        if forcedDigger == nil && burrowDiggers.contains(where: { $0.diggingEdgeIndex != nil }) {
            if pendingBurrowTargets.count < 12 {
                pendingBurrowTargets.append(target)
            }
            return
        }

        let startId = attachStartNode(for: target, preferLastTip: true)
        guard let startPos = nodePosition(startId) else { return }
        let dist = hypot(target.x - startPos.x, target.y - startPos.y)
        let targetId = addBurrowNode(at: target)
        lastBurrowTipNodeId = targetId

        if dist < 8 {
            burrowEdges.append(BurrowEdge(from: startId, to: targetId, progress: 1))
            burrowDirty = true
            let digger = forcedDigger ?? acquireDigger(near: target)
            digger.diggingEdgeIndex = nil
            digger.currentNodeId = targetId
            digger.targetNodeId = nil
            digger.pos = target
            digger.walking = false
            digger.stateTimer = .random(in: 2.0...4.0)
            for _ in 0..<4 { spawnSweepSpray(x: target.x, y: target.y, facing: Bool.random() ? 1 : -1) }
            if !pendingBurrowTargets.isEmpty {
                let nextTarget = pendingBurrowTargets.removeFirst()
                startClickDig(to: nextTarget, forcedDigger: digger)
            }
            return
        }

        let edgeIndex = burrowEdges.count
        burrowEdges.append(BurrowEdge(from: startId, to: targetId, progress: 0.02))
        burrowDirty = true

        let digger = forcedDigger ?? acquireDigger(near: startPos)
        digger.diggingEdgeIndex = edgeIndex
        digger.currentNodeId = startId
        digger.targetNodeId = targetId
        digger.pos = startPos
        digger.facing = (target.x >= startPos.x) ? 1 : -1
        digger.turn = digger.facing
        digger.walking = true
        digger.fade = max(digger.fade, 0.4)
    }

    /// 두 지점 사이에 창이나 빈 공간으로 끊기지 않고 바닥 눈이 이어져 있는지 확인한다.
    private func hasContinuousFloorSnow(from a: CGPoint, to b: CGPoint) -> Bool {
        let dist = hypot(b.x - a.x, b.y - a.y)
        let steps = max(2, min(16, Int(dist / 28)))
        for k in 1..<steps {
            let t = CGFloat(k) / CGFloat(steps)
            let sx = a.x + (b.x - a.x) * t
            let sy = a.y + (b.y - a.y) * t
            if floorHeightAt(sx) < 4 { return false }
            let checkPt = CGPoint(x: sx, y: min(sy, floorY - 4))
            if windowRects.contains(where: { $0.contains(checkPt) }) { return false }
        }
        return true
    }

    /// 클릭/드래그 목표 지점에 대해 마지막 굴 끝지점(우선), 기존 눈굴, 또는 눈 표면 입구에 노드를 연결한다.
    private func attachStartNode(for target: CGPoint, preferLastTip: Bool) -> Int {
        // 0. 마지막으로 판 굴의 제일 끝지점이 있고 눈이 이어져 있으면 그 끝지점에서 바로 뻗어나간다.
        if let tipId = lastBurrowTipNodeId, let tipPos = nodePosition(tipId),
           hasContinuousFloorSnow(from: tipPos, to: target) {
            if preferLastTip || hypot(tipPos.x - target.x, tipPos.y - target.y) <= 220 {
                return tipId
            }
        }

        // 1. 가장 가까운 눈 표면 입구 탐색
        var bestSurfacePt = CGPoint(x: target.x, y: floorY - floorHeightAt(target.x) - 2)
        var bestSurfaceDist = hypot(bestSurfacePt.x - target.x, bestSurfacePt.y - target.y)
        let searchRadius: CGFloat = 120
        var sx = max(6, target.x - searchRadius)
        let endX = min(size.width - 6, target.x + searchRadius)
        while sx <= endX {
            let h = floorHeightAt(sx)
            if h >= 12 {
                let candidate = CGPoint(x: sx, y: floorY - h - 2)
                let d = hypot(candidate.x - target.x, candidate.y - target.y)
                if d < bestSurfaceDist {
                    bestSurfaceDist = d
                    bestSurfacePt = candidate
                }
            }
            sx += 12
        }

        // 2. 기존 눈굴(완료된 간선) 중 가장 가까운 점 탐색
        var bestExistingDist = CGFloat.infinity
        var bestExistingPt: CGPoint?
        var bestExistingEdgeIdx: Int?
        var bestExistingT: CGFloat = 0

        for (idx, edge) in burrowEdges.enumerated() where edge.progress >= 0.95 {
            guard let a = nodePosition(edge.from), let b = nodePosition(edge.to) else { continue }
            let abx = b.x - a.x, aby = b.y - a.y
            let lenSq = abx * abx + aby * aby
            let t: CGFloat = lenSq > 1 ? max(0, min(1, ((target.x - a.x) * abx + (target.y - a.y) * aby) / lenSq)) : 0
            let proj = CGPoint(x: a.x + abx * t, y: a.y + aby * t)
            let d = hypot(proj.x - target.x, proj.y - target.y)
            if d < bestExistingDist {
                bestExistingDist = d
                bestExistingPt = proj
                bestExistingEdgeIdx = idx
                bestExistingT = t
            }
        }

        // 기존 굴이 표면보다 비슷하거나 더 가까우면 개미굴처럼 기존 굴에서 분기한다.
        if let existingPt = bestExistingPt, let edgeIdx = bestExistingEdgeIdx,
           bestExistingDist <= bestSurfaceDist * 1.25 {
            let edge = burrowEdges[edgeIdx]
            if bestExistingT < 0.08 { return edge.from }
            if bestExistingT > 0.92 { return edge.to }
            let splitId = addBurrowNode(at: existingPt)
            burrowEdges[edgeIdx] = BurrowEdge(from: edge.from, to: splitId, progress: 1)
            burrowEdges.append(BurrowEdge(from: splitId, to: edge.to, progress: 1))
            return splitId
        }

        return addBurrowNode(at: bestSurfacePt)
    }

    private func addBurrowNode(at pos: CGPoint) -> Int {
        let id = nextBurrowNodeId
        nextBurrowNodeId += 1
        burrowNodes.append(BurrowNode(id: id, pos: pos))
        return id
    }

    private func nodePosition(_ id: Int) -> CGPoint? {
        burrowNodes.first(where: { $0.id == id })?.pos
    }

    private func neighborNodes(of nodeId: Int) -> [Int] {
        var result: [Int] = []
        for edge in burrowEdges where edge.progress >= 0.95 {
            if edge.from == nodeId { result.append(edge.to) }
            else if edge.to == nodeId { result.append(edge.from) }
        }
        return result
    }

    private func acquireDigger(near point: CGPoint) -> BurrowDigger {
        // 쉬거나 탐험 중인 캐릭터 중 가장 가까운 녀석을 우선 투입; 부족하면 최대 3마리까지 추가
        let idleDiggers = burrowDiggers.filter { $0.diggingEdgeIndex == nil && $0 !== activeDragDigger }
        if burrowDiggers.count < 3 && (idleDiggers.isEmpty || burrowEdges.count >= burrowDiggers.count * 3) {
            let digger = BurrowDigger()
            digger.layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            digger.layer.contentsScale = scale
            digger.layer.contentsGravity = .resizeAspect
            digger.layer.isHidden = true
            burrowPalHost.addSublayer(digger.layer)
            burrowDiggers.append(digger)
            skinBurrowDiggers()
            return digger
        }
        if let nearest = idleDiggers.min(by: {
            hypot($0.pos.x - point.x, $0.pos.y - point.y) < hypot($1.pos.x - point.x, $1.pos.y - point.y)
        }) {
            return nearest
        }
        return burrowDiggers[0]
    }

    private static func burrowBounds(for image: CGImage) -> CGRect {
        let aspect = CGFloat(image.width) / CGFloat(max(1, image.height))
        let baseHeight: CGFloat = aspect < 0.75 ? 40 : 35
        let height = min(baseHeight, 52 / max(0.2, aspect))
        return CGRect(x: 0, y: 0, width: height * aspect, height: height)
    }

    private func skinBurrowDiggers() {
        for (idx, digger) in burrowDiggers.enumerated() {
            if spriteSets.isEmpty {
                digger.spriteSet = nil
                digger.showingIdle = false
                digger.kind = PalKind(rawValue: idx % PalKind.allCases.count)!
                digger.layer.bounds = CGRect(x: 0, y: 0, width: Sprites.canvas.width * 0.82, height: Sprites.canvas.height * 0.82)
            } else {
                let set = spriteSets[(idx + 2) % spriteSets.count]
                digger.spriteSet = set
                digger.showingIdle = false
                digger.layer.bounds = Self.burrowBounds(for: set.walk)
                digger.layer.contents = set.walk
            }
        }
    }

    private func clearBurrows() {
        burrowNodes.removeAll()
        burrowEdges.removeAll()
        lastBurrowTipNodeId = nil
        pendingBurrowTargets.removeAll()
        for d in burrowDiggers { d.layer.removeFromSuperlayer() }
        burrowDiggers.removeAll()
        burrowPressPoint = nil
        burrowDragging = false
        activeDragNodeId = nil
        activeDragDigger = nil
        burrowRimLayer.path = nil
        burrowInteriorLayer.path = nil
        burrowDirty = false
    }

    private func pruneBurrowsInClearedSnow() {
        guard !burrowEdges.isEmpty else { return }
        var keptEdges: [BurrowEdge] = []
        var changed = false
        for edge in burrowEdges {
            guard let a = nodePosition(edge.from), let b = nodePosition(edge.to) else {
                changed = true
                continue
            }
            let midX = (a.x + b.x) * 0.5
            let keep = floorHeightAt(a.x) >= 6 || floorHeightAt(b.x) >= 6 || floorHeightAt(midX) >= 6
            if keep {
                keptEdges.append(edge)
            } else {
                changed = true
            }
        }
        guard changed else { return }
        burrowEdges = keptEdges
        let usedIds = Set(burrowEdges.flatMap { [$0.from, $0.to] })
        burrowNodes.removeAll { !usedIds.contains($0.id) }
        if let tip = lastBurrowTipNodeId, !usedIds.contains(tip) {
            lastBurrowTipNodeId = burrowNodes.last?.id
        }
        burrowDirty = true
        if burrowEdges.isEmpty {
            lastBurrowTipNodeId = nil
            pendingBurrowTargets.removeAll()
            for d in burrowDiggers { d.layer.removeFromSuperlayer() }
            burrowDiggers.removeAll()
        } else {
            for d in burrowDiggers {
                d.diggingEdgeIndex = nil
                if let cur = d.currentNodeId, !usedIds.contains(cur), let first = burrowNodes.first {
                    d.currentNodeId = first.id
                    d.targetNodeId = nil
                    d.pos = first.pos
                }
            }
        }
    }

    private func buildBurrowPath() -> CGPath {
        let path = CGMutablePath()
        for edge in burrowEdges where edge.progress > 0.005 {
            guard let a = nodePosition(edge.from), let b = nodePosition(edge.to) else { continue }
            let endX = a.x + (b.x - a.x) * edge.progress
            let endY = a.y + (b.y - a.y) * edge.progress
            path.move(to: CGPoint(x: a.x, y: size.height - a.y))
            path.addLine(to: CGPoint(x: endX, y: size.height - endY))
        }
        return path
    }

    private func stepBurrowDiggers(_ dt: TimeInterval) {
        guard !burrowDiggers.isEmpty else { return }
        let digSpeed: CGFloat = 125
        let wanderSpeed: CGFloat = 30

        for digger in burrowDiggers {
            digger.animClock += dt
            digger.sprayCooldown = max(0, digger.sprayCooldown - dt)
            digger.fade = min(1, digger.fade + dt / 0.25)

            if digger === activeDragDigger && burrowDragging {
                // 드래그 중에는 커서 위치를 따라가며 통통 뛴다.
                digger.turn += (digger.facing - digger.turn) * CGFloat(min(1, 14 * dt))
                let hop = 2.4 * abs(sin(digger.stride))
                digger.layer.isHidden = false
                digger.layer.opacity = Float(digger.fade)
                digger.layer.position = CGPoint(x: digger.pos.x, y: size.height - digger.pos.y + hop)
                var tf = CATransform3DMakeScale(digger.turn, 1, 1)
                tf = CATransform3DRotate(tf, digger.slopeAngle, 0, 0, 1)
                digger.layer.transform = tf
                updateDiggerSprite(digger, isIdling: false, step: sin(digger.stride))
                continue
            }

            if let edgeIdx = digger.diggingEdgeIndex, burrowEdges.indices.contains(edgeIdx) {
                var edge = burrowEdges[edgeIdx]
                guard let a = nodePosition(edge.from), let b = nodePosition(edge.to) else {
                    digger.diggingEdgeIndex = nil
                    continue
                }
                let dx = b.x - a.x, dy = b.y - a.y
                let length = max(1, hypot(dx, dy))
                edge.progress = min(1, edge.progress + (digSpeed * CGFloat(dt)) / length)
                burrowEdges[edgeIdx] = edge
                burrowDirty = true

                let curPos = CGPoint(x: a.x + dx * edge.progress, y: a.y + dy * edge.progress)
                digger.pos = curPos
                if abs(dx) > 1 { digger.facing = dx >= 0 ? 1 : -1 }
                digger.turn += (digger.facing - digger.turn) * CGFloat(min(1, 14 * dt))
                digger.stride += digSpeed * CGFloat(dt) * 0.24
                digger.slopeAngle = max(-0.42, min(0.42, atan2(dy, max(12, abs(dx))) * digger.facing * 0.65))

                if digger.sprayCooldown <= 0 {
                    digger.sprayCooldown = 0.055
                    spawnSweepSpray(x: curPos.x, y: curPos.y, facing: -digger.facing)
                }

                let wiggle = CGFloat(sin(digger.animClock * 18))
                let hop = 2.6 * abs(wiggle)
                let stretch = 1 + 0.05 * abs(wiggle)
                digger.layer.isHidden = false
                digger.layer.opacity = Float(digger.fade)
                digger.layer.position = CGPoint(x: curPos.x, y: size.height - curPos.y + hop)
                var tf = CATransform3DMakeScale(digger.turn * (2 - stretch), stretch, 1)
                tf = CATransform3DRotate(tf, digger.slopeAngle + 0.11 * wiggle, 0, 0, 1)
                digger.layer.transform = tf
                updateDiggerSprite(digger, isIdling: false, step: wiggle)

                if edge.progress >= 1 {
                    digger.diggingEdgeIndex = nil
                    digger.currentNodeId = edge.to
                    digger.targetNodeId = nil
                    digger.walking = false
                    digger.stateTimer = .random(in: 2.2...4.5)
                    digger.slopeAngle = 0
                    lastBurrowTipNodeId = edge.to
                    if !pendingBurrowTargets.isEmpty {
                        let nextTarget = pendingBurrowTargets.removeFirst()
                        startClickDig(to: nextTarget, forcedDigger: digger)
                    }
                }
                continue
            }

            // 굴착 완료 후: 파 놓은 개미굴 안에서 쉬고 돌아다니기
            guard let curId = digger.currentNodeId, let curNodePos = nodePosition(curId) else {
                digger.layer.isHidden = true
                continue
            }

            if !digger.walking {
                digger.stateTimer -= dt
                digger.slopeAngle += (0 - digger.slopeAngle) * CGFloat(min(1, 8 * dt))
                if digger.stateTimer <= 0 {
                    let neighbors = neighborNodes(of: curId)
                    if let next = neighbors.randomElement() {
                        digger.targetNodeId = next
                        digger.edgeProgress = 0
                        digger.walking = true
                    } else {
                        digger.stateTimer = .random(in: 2.0...4.0)
                    }
                }
                let dance = digger.spriteSet?.idle != nil ? CGFloat(sin(digger.animClock * 6.0)) : 0
                let hop = 1.3 * abs(dance)
                let breath = 0.025 * CGFloat(sin(digger.animClock * 2.4))
                let stretch = 1 + breath + 0.025 * abs(dance)
                digger.layer.isHidden = false
                digger.layer.opacity = Float(digger.fade)
                digger.layer.position = CGPoint(x: digger.pos.x, y: size.height - digger.pos.y + hop)
                var tf = CATransform3DMakeScale(digger.turn * (2 - stretch), stretch, 1)
                tf = CATransform3DRotate(tf, 0.05 * dance, 0, 0, 1)
                digger.layer.transform = tf
                updateDiggerSprite(digger, isIdling: true, step: 0)
            } else {
                guard let targetId = digger.targetNodeId, let targetPos = nodePosition(targetId) else {
                    digger.walking = false
                    digger.stateTimer = .random(in: 1.5...3.5)
                    continue
                }
                let dx = targetPos.x - curNodePos.x
                let dy = targetPos.y - curNodePos.y
                let length = max(1, hypot(dx, dy))
                digger.edgeProgress += (wanderSpeed * CGFloat(dt)) / length
                if abs(dx) > 1 { digger.facing = dx >= 0 ? 1 : -1 }
                digger.turn += (digger.facing - digger.turn) * CGFloat(min(1, 10 * dt))
                digger.stride += wanderSpeed * CGFloat(dt) * 0.3
                let desiredSlope = max(-0.32, min(0.32, atan2(dy, max(12, abs(dx))) * digger.facing * 0.55))
                digger.slopeAngle += (desiredSlope - digger.slopeAngle) * CGFloat(min(1, 8 * dt))

                if digger.edgeProgress >= 1 {
                    let prevId = curId
                    digger.currentNodeId = targetId
                    digger.pos = targetPos
                    digger.edgeProgress = 0
                    // 45% 확률로 잠깐 쉬고, 아니면 다음 연결 통로로 계속 탐험!
                    let neighbors = neighborNodes(of: targetId)
                    let forwardChoices = neighbors.filter { $0 != prevId }
                    if Double.random(in: 0...1) < 0.45 || neighbors.isEmpty {
                        digger.walking = false
                        digger.targetNodeId = nil
                        digger.stateTimer = .random(in: 2.0...4.8)
                    } else {
                        digger.targetNodeId = (forwardChoices.isEmpty ? neighbors : forwardChoices).randomElement()
                    }
                } else {
                    digger.pos = CGPoint(x: curNodePos.x + dx * digger.edgeProgress,
                                         y: curNodePos.y + dy * digger.edgeProgress)
                }

                let step = sin(digger.stride)
                let hop = 2.0 * abs(step)
                let stretch = 1 + 0.03 * abs(step)
                digger.layer.isHidden = false
                digger.layer.opacity = Float(digger.fade)
                digger.layer.position = CGPoint(x: digger.pos.x, y: size.height - digger.pos.y + hop)
                var tf = CATransform3DMakeScale(digger.turn * (2 - stretch), stretch, 1)
                tf = CATransform3DRotate(tf, digger.slopeAngle + 0.06 * step, 0, 0, 1)
                digger.layer.transform = tf
                updateDiggerSprite(digger, isIdling: false, step: step)
            }
        }
    }

    private func updateDiggerSprite(_ digger: BurrowDigger, isIdling: Bool, step: CGFloat) {
        if let set = digger.spriteSet {
            let wantIdle = isIdling && set.idle != nil
            if wantIdle != digger.showingIdle {
                digger.showingIdle = wantIdle
                let image = wantIdle ? (set.idle ?? set.walk) : set.walk
                digger.layer.bounds = Self.burrowBounds(for: image)
                digger.layer.contents = image
            }
        } else {
            let pose: PalPose = isIdling ? .stand : (step > 0 ? .walkA : .walkB)
            digger.layer.contents = palImages[digger.kind]?[pose]
        }
    }
}
