import AppKit
import ServiceManagement

/// 포커스를 빼앗지 않고 바닥 눈 클릭·드래그만 받는 투명 오버레이 창.
private final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class OverlayContentView: NSView {
    weak var scene: SnowScene?
    var isDraggingBurrow = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func simPoint(from event: NSEvent) -> CGPoint {
        let loc = convert(event.locationInWindow, from: nil)
        return CGPoint(x: loc.x, y: bounds.height - loc.y)
    }

    override func mouseDown(with event: NSEvent) {
        let pt = simPoint(from: event)
        isDraggingBurrow = true
        scene?.burrowMouseDown(at: pt)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDraggingBurrow else { return }
        scene?.burrowMouseDragged(at: simPoint(from: event))
    }

    override func mouseUp(with event: NSEvent) {
        guard isDraggingBurrow else { return }
        isDraggingBurrow = false
        scene?.burrowMouseUp(at: simPoint(from: event))
    }
}

/// 모니터 한 대를 덮는 투명 창과 그 안의 SnowScene.
final class Overlay {
    let displayID: CGDirectDisplayID
    let window: NSWindow
    let scene: SnowScene
    let origin: CGPoint   // 이 화면 좌상단의 CG 전역 좌표
    private let contentView: OverlayContentView

    var isDraggingBurrow: Bool { contentView.isDraggingBurrow }

    static func displayID(of screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    init(screen: NSScreen, primaryHeight: CGFloat) {
        let frame = screen.frame
        origin = CGPoint(x: frame.minX, y: primaryHeight - frame.maxY)
        displayID = Self.displayID(of: screen)
        let physicalMM = CGDisplayScreenSize(displayID)
        let rawPtPerCm = physicalMM.height > 10 ? frame.height / (physicalMM.height / 10.0) : 38.0
        let pointsPerCm = max(28, min(65, rawPtPerCm))
        scene = SnowScene(size: frame.size,
                          leftInset: screen.visibleFrame.minX - frame.minX,
                          rightInset: frame.maxX - screen.visibleFrame.maxX,
                          topInset: frame.maxY - screen.visibleFrame.maxY,
                          bottomInset: screen.visibleFrame.minY - frame.minY,
                          scale: screen.backingScaleFactor,
                          pointsPerCm: pointsPerCm)
        window = OverlayWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true      // 평소에는 클릭이 전부 아래 창으로 지나간다.
        window.isReleasedWhenClosed = false
        // 일반·플로팅 창보다는 위, Dock과 메뉴 막대보다는 아래에 두어 하단 Dock이 눈 뒤에 가려지지 않게 한다.
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) - 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        let view = OverlayContentView(frame: CGRect(origin: .zero, size: frame.size))
        view.scene = scene
        view.layer = scene.rootLayer
        view.wantsLayer = true
        contentView = view
        window.contentView = view
        window.setFrame(frame, display: true)
        window.orderFrontRegardless()
    }

    func syncVisibleFrame(from screen: NSScreen) {
        let frame = screen.frame
        scene.updateInsets(
            left: screen.visibleFrame.minX - frame.minX,
            right: frame.maxX - screen.visibleFrame.maxX,
            top: frame.maxY - screen.visibleFrame.maxY,
            bottom: screen.visibleFrame.minY - frame.minY
        )
    }
}

private enum CharacterTheme: String, CaseIterable {
    case chiikawa
    case twinkle
    case pokemon
    case custom
    case classic

    var title: String {
        switch self {
        case .chiikawa: return "치이카와"
        case .twinkle: return "트윙클트윙클"
        case .pokemon: return "포켓몬"
        case .custom: return "사용자 폴더"
        case .classic: return "기본 도형 (펭귄·여우·눈사람)"
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var overlays: [Overlay] = []
    private var statusItem: NSStatusItem!
    private var menuPopover: MenuPopoverController?
    private var timer: Timer?
    private var lastTick = CACurrentMediaTime()
    private var tickCount = 0
    private var lastFrames: [CGRect] = []
    private var windowsMovedAt: CFTimeInterval = 0
    private var isUpdating = false
    private var availableRelease: LatestRelease?
    private var updateCheckTimer: Timer?
    private var updateWindow: UpdateWindowController?
    private let defaults = UserDefaults.standard

    private var snowing: Bool {
        get { defaults.object(forKey: "snowing") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "snowing") }
    }
    private var intensity: Double {
        get { defaults.object(forKey: "intensity") as? Double ?? 1 }
        set { defaults.set(newValue, forKey: "intensity") }
    }
    private var sweeperEnabled: Bool {
        get { defaults.object(forKey: "sweeperEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "sweeperEnabled") }
    }
    private var burrowEnabled: Bool {
        get { defaults.object(forKey: "burrowEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "burrowEnabled") }
    }
    private var palCount: Int {
        get { defaults.object(forKey: "palCount") as? Int ?? 3 }
        set { defaults.set(newValue, forKey: "palCount") }
    }
    private var palScale: Double {
        get { min(2, max(0.6, defaults.object(forKey: "palScale") as? Double ?? 1)) }
        set { defaults.set(newValue, forKey: "palScale") }
    }
    private func hasBundledTheme(_ theme: CharacterTheme) -> Bool {
        let folder: String
        switch theme {
        case .chiikawa: folder = "Themes/chiikawa"
        case .twinkle: folder = "Themes/twinkle"
        case .pokemon: folder = "Themes/pokemon"
        case .custom, .classic: return true
        }
        guard let dir = Bundle.main.resourceURL?.appendingPathComponent(folder, isDirectory: true) else { return false }
        return !Self.loadSpriteSets(from: dir).isEmpty
    }

    private var theme: CharacterTheme {
        get {
            if let saved = defaults.string(forKey: "characterTheme").flatMap(CharacterTheme.init),
               hasBundledTheme(saved) {
                return saved
            }
            return hasBundledTheme(.chiikawa) ? .chiikawa : .classic
        }
        set { defaults.set(newValue.rawValue, forKey: "characterTheme") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = statusBarIcon()
        statusItem.button?.imageScaling = .scaleProportionallyDown
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePopover)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])

        menuPopover = MenuPopoverController(actions: MenuPopoverActions(
            onToggleSnowing: { [weak self] on in
                self?.snowing = on
                self?.applySettings()
            },
            onSelectIntensity: { [weak self] val in
                self?.intensity = val
                self?.applySettings()
            },
            onToggleSweeper: { [weak self] on in
                self?.sweeperEnabled = on
                self?.applySettings()
            },
            onToggleBurrow: { [weak self] on in
                self?.burrowEnabled = on
                self?.applySettings()
            },
            onSelectTheme: { [weak self] raw in
                guard let self, let selected = CharacterTheme(rawValue: raw) else { return }
                self.theme = selected
                if selected == .custom && Self.loadSpriteSets(from: self.characterFolder).isEmpty {
                    self.menuPopover?.close()
                    self.openCharacterFolder()
                }
                self.applySettings()
            },
            onSelectPalCount: { [weak self] count in
                self?.palCount = count
                self?.applySettings()
            },
            onSelectPalScale: { [weak self] scale in
                // 슬라이더를 끄는 동안 계속 불리므로 그림을 다시 읽는 applySettings를 거치지 않고 크기만 바꾼다.
                guard let self else { return }
                self.palScale = scale
                self.overlays.forEach { $0.scene.palScale = CGFloat(scale) }
            },
            onClearSnow: { [weak self] in
                self?.clearSnow()
            },
            onOpenCharacterFolder: { [weak self] in
                self?.openCharacterFolder()
            },
            onReloadCharacters: { [weak self] in
                self?.applySettings()
            },
            onOpenUpdater: { [weak self] in
                self?.openUpdater()
            },
            onToggleLaunchAtLogin: { [weak self] _ in
                self?.toggleLoginItem()
                self?.refreshPopoverIfShown()
            },
            onQuit: {
                NSApplication.shared.terminate(nil)
            }
        ))

        rebuildOverlays()
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(spaceChanged),
                                                          name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            self?.checkForUpdatesSilently()
        }
        let checkTimer = Timer(timeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            self?.checkForUpdatesSilently()
        }
        RunLoop.main.add(checkTimer, forMode: .common)
        self.updateCheckTimer = checkTimer
    }

    private func checkForUpdatesSilently() {
        ReleaseChecker.fetchLatest { [weak self] result in
            guard let self, case .success(let release) = result else { return }
            if ReleaseChecker.isNewer(release.version, than: ReleaseChecker.currentVersion), release.dmgURL != nil {
                self.availableRelease = release
            } else {
                self.availableRelease = nil
            }
            self.refreshPopoverIfShown()
        }
    }

    @objc private func screensChanged() {
        let screens = NSScreen.screens
        if screens.count == overlays.count && zip(screens, overlays).allSatisfy({
            Overlay.displayID(of: $0.0) == $0.1.displayID && $0.0.frame == $0.1.window.frame
        }) {
            for (screen, overlay) in zip(screens, overlays) {
                overlay.syncVisibleFrame(from: screen)
            }
            return
        }
        rebuildOverlays()
    }

    @objc private func spaceChanged() { windowsMovedAt = CACurrentMediaTime() }

    private func rebuildOverlays() {
        overlays.forEach { $0.window.close() }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        overlays = NSScreen.screens.map { Overlay(screen: $0, primaryHeight: primaryHeight) }
        applySettings()
    }

    /// 사용자가 자기 그림(PNG 등)을 넣는 폴더. 그림이 있으면 번들 캐릭터 대신 쓴다.
    private var characterFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SnowPals/Characters", isDirectory: true)
    }

    private static func loadSpriteSets(from directory: URL) -> [PalSpriteSet] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                                  options: [.skipsHiddenFiles])) ?? []
        var order: [String] = []
        var grouped: [String: (walk: CGImage?, idle: CGImage?)] = [:]
        for url in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard let image = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                continue
            }
            let stem = url.deletingPathExtension().lastPathComponent
            let key: String
            let isIdle: Bool
            if stem.hasSuffix("_walk") {
                key = String(stem.dropLast(5))
                isIdle = false
            } else if stem.hasSuffix("_idle") {
                key = String(stem.dropLast(5))
                isIdle = true
            } else {
                key = url.lastPathComponent
                isIdle = false
            }
            if grouped[key] == nil { order.append(key) }
            var entry = grouped[key] ?? (nil, nil)
            if isIdle { entry.idle = image } else { entry.walk = image }
            grouped[key] = entry
        }
        var sets: [PalSpriteSet] = []
        for key in order {
            guard let entry = grouped[key], let primary = entry.walk ?? entry.idle else { continue }
            sets.append(PalSpriteSet(walk: primary, idle: entry.walk != nil ? entry.idle : nil))
            if sets.count == 20 { break }
        }
        return sets
    }

    private func loadSpriteSets(for theme: CharacterTheme) -> [PalSpriteSet] {
        switch theme {
        case .chiikawa:
            guard let dir = Bundle.main.resourceURL?.appendingPathComponent("Themes/chiikawa", isDirectory: true) else {
                return []
            }
            return Self.loadSpriteSets(from: dir)
        case .twinkle:
            guard let dir = Bundle.main.resourceURL?.appendingPathComponent("Themes/twinkle", isDirectory: true) else {
                return []
            }
            return Self.loadSpriteSets(from: dir)
        case .pokemon:
            guard let dir = Bundle.main.resourceURL?.appendingPathComponent("Themes/pokemon", isDirectory: true) else {
                return []
            }
            return Self.loadSpriteSets(from: dir)
        case .custom:
            return Self.loadSpriteSets(from: characterFolder)
        case .classic:
            return []
        }
    }

    private func loadBundledCGImage(_ relativePath: String) -> CGImage? {
        let url = Bundle.main.resourceURL?.appendingPathComponent(relativePath)
        return url.flatMap { NSImage(contentsOf: $0)?.cgImage(forProposedRect: nil, context: nil, hints: nil) }
    }

    private func loadSweeperImage(for theme: CharacterTheme, spriteSets: [PalSpriteSet]) -> CGImage? {
        let fallback = Sprites.palImage(.snowman, .stand, scale: 2)
        switch theme {
        case .chiikawa:
            return loadBundledCGImage("Sweeper/usagi_broom.png") ?? fallback
        case .twinkle:
            return loadBundledCGImage("Themes/twinkle/06_snowman.png") ?? spriteSets.first?.walk ?? fallback
        case .pokemon:
            return loadBundledCGImage("Themes/pokemon/01_pikachu.png") ?? spriteSets.first?.walk ?? fallback
        case .custom:
            return spriteSets.first?.walk ?? loadBundledCGImage("Sweeper/usagi_broom.png") ?? fallback
        case .classic:
            return fallback
        }
    }

    private func applySettings() {
        let currentTheme = theme
        let spriteSets = loadSpriteSets(for: currentTheme)
        let sweeperImage = loadSweeperImage(for: currentTheme, spriteSets: spriteSets)
        if !isUpdating {
            statusItem?.button?.image = statusBarIcon()
        }
        for overlay in overlays {
            let assigned = (spriteSets.count > 1 && palCount < spriteSets.count) ? spriteSets.shuffled() : spriteSets
            overlay.scene.setSpriteSets(assigned)
            overlay.scene.setSweeperImage(sweeperImage)
            overlay.scene.sweeperEnabled = sweeperEnabled
            overlay.scene.burrowEnabled = burrowEnabled
            overlay.scene.snowing = snowing
            overlay.scene.intensity = intensity
            overlay.scene.setPalCount(palCount)
            overlay.scene.palScale = CGFloat(palScale)
            if !burrowEnabled && !overlay.isDraggingBurrow {
                overlay.window.ignoresMouseEvents = true
            }
        }
        refreshPopoverIfShown()
    }

    private func tick() {
        let now = CACurrentMediaTime()
        let dt = min(now - lastTick, 0.05)
        lastTick = now
        tickCount += 1
        // 창 목록은 평소 1초에 10번 조회한다. 시작 직후나 창이 움직인 뒤 1초 동안은 매 프레임 조회해 바로 반영한다.
        var windows: [TrackedWindow]?
        if tickCount == 1 || tickCount % 6 == 0 || now - windowsMovedAt < 1 {
            let current = WindowTracker.visibleWindows()
            let frames = current.map(\.frame)
            if frames != lastFrames {
                lastFrames = frames
                windowsMovedAt = now
            }
            windows = current
        }
        // Dock 크기 변경·자동 숨김 토글·모니터 이동 시에도 눈을 지우지 않고 바닥선을 맞춰 준다.
        if tickCount % 60 == 0 {
            let screensByID = Dictionary(uniqueKeysWithValues: NSScreen.screens.map { (Overlay.displayID(of: $0), $0) })
            for overlay in overlays {
                if let screen = screensByID[overlay.displayID] {
                    overlay.syncVisibleFrame(from: screen)
                }
            }
        }
        let mouse = NSEvent.mouseLocation
        let popoverOpen = menuPopover?.isShown ?? false
        for overlay in overlays {
            if let windows {
                overlay.scene.updateWindows(windows.map {
                    (id: $0.id, pid: $0.pid, rect: $0.frame.offsetBy(dx: -overlay.origin.x, dy: -overlay.origin.y))
                })
            }
            overlay.scene.step(dt)

            // 권한 없이 현재 커서 위치만 확인해, 바닥 눈 위(창 바깥)일 때만 클릭·드래그를 받는다.
            let shouldCapture: Bool
            if overlay.isDraggingBurrow {
                shouldCapture = true
            } else if burrowEnabled && !popoverOpen && overlay.window.frame.contains(mouse) {
                let simPt = CGPoint(x: mouse.x - overlay.window.frame.minX,
                                    y: overlay.window.frame.maxY - mouse.y)
                shouldCapture = overlay.scene.isPointInFloorSnow(simPt)
            } else {
                shouldCapture = false
            }
            let wantIgnore = !shouldCapture
            if overlay.window.ignoresMouseEvents != wantIgnore {
                overlay.window.ignoresMouseEvents = wantIgnore
            }
        }
    }

    // MARK: - 상단바 팝오버

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        menuPopover?.toggle(relativeTo: button, state: buildPopoverState())
    }

    private func refreshPopoverIfShown() {
        guard let popover = menuPopover, popover.isShown else { return }
        popover.apply(state: buildPopoverState())
    }

    private func makeNSImage(_ cgImage: CGImage?, height: CGFloat) -> NSImage? {
        guard let cgImage else { return nil }
        let aspect = CGFloat(cgImage.width) / CGFloat(max(1, cgImage.height))
        let img = NSImage(cgImage: cgImage, size: NSSize(width: height * aspect, height: height))
        img.isTemplate = false
        return img
    }

    private func buildPopoverState() -> MenuPopoverState {
        let currentTheme = theme
        let spriteSets = loadSpriteSets(for: currentTheme)
        let sweeperCG = loadSweeperImage(for: currentTheme, spriteSets: spriteSets)

        var themeOptions: [ThemeOptionViewData] = []
        if hasBundledTheme(.chiikawa) {
            let count = loadSpriteSets(for: .chiikawa).count
            themeOptions.append(ThemeOptionViewData(
                rawValue: CharacterTheme.chiikawa.rawValue,
                title: "치이카와",
                subtitle: "\(count)종",
                previewImage: makeNSImage(loadBundledCGImage("Themes/chiikawa/01_chiikawa_idle.png"), height: 28)
            ))
        }
        if hasBundledTheme(.twinkle) {
            let count = loadSpriteSets(for: .twinkle).count
            themeOptions.append(ThemeOptionViewData(
                rawValue: CharacterTheme.twinkle.rawValue,
                title: "트윙클트윙클",
                subtitle: "\(count)종",
                previewImage: makeNSImage(loadBundledCGImage("Themes/twinkle/07_rainbow_pom.png"), height: 28)
            ))
        }
        if hasBundledTheme(.pokemon) {
            let count = loadSpriteSets(for: .pokemon).count
            themeOptions.append(ThemeOptionViewData(
                rawValue: CharacterTheme.pokemon.rawValue,
                title: "포켓몬",
                subtitle: "\(count)종",
                previewImage: makeNSImage(loadBundledCGImage("Themes/pokemon/01_pikachu.png"), height: 28)
            ))
        }
        let customSets = Self.loadSpriteSets(from: characterFolder)
        themeOptions.append(ThemeOptionViewData(
            rawValue: CharacterTheme.custom.rawValue,
            title: "사용자 폴더",
            subtitle: customSets.isEmpty ? "PNG 넣기" : "\(customSets.count)종",
            previewImage: makeNSImage(customSets.first?.walk, height: 28)
                ?? NSImage(systemSymbolName: "photo.on.rectangle.angled", accessibilityDescription: nil)
        ))
        themeOptions.append(ThemeOptionViewData(
            rawValue: CharacterTheme.classic.rawValue,
            title: "기본 도형",
            subtitle: "펭귄·여우·눈사람",
            previewImage: makeNSImage(Sprites.palImage(.snowman, .stand, scale: 2), height: 28)
        ))

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let versionText = version.isEmpty ? "" : "v\(version)"

        return MenuPopoverState(
            snowing: snowing,
            intensity: intensity,
            sweeperEnabled: sweeperEnabled,
            burrowEnabled: burrowEnabled,
            selectedThemeRaw: currentTheme.rawValue,
            themes: themeOptions,
            palCount: palCount,
            palScale: palScale,
            launchAtLogin: SMAppService.mainApp.status == .enabled,
            isUpdating: isUpdating,
            availableUpdateTag: availableRelease?.tagName,
            versionText: versionText,
            headerIcon: statusBarIcon(),
            sweeperIcon: makeNSImage(sweeperCG, height: 28)
        )
    }

    @objc private func openCharacterFolder() {
        try? FileManager.default.createDirectory(at: characterFolder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(characterFolder)
    }

    @objc private func clearSnow() { overlays.forEach { $0.scene.clearSnow() } }

    private func statusBarIcon() -> NSImage {
        let cgImage: CGImage?
        switch theme {
        case .chiikawa:
            cgImage = loadBundledCGImage("Themes/chiikawa/01_chiikawa_idle.png")
        case .twinkle:
            cgImage = loadBundledCGImage("Themes/twinkle/07_rainbow_pom.png")
        case .pokemon:
            cgImage = loadBundledCGImage("Themes/pokemon/01_pikachu.png")
        case .custom:
            cgImage = Self.loadSpriteSets(from: characterFolder).first?.walk
                ?? loadBundledCGImage("Themes/chiikawa/01_chiikawa_idle.png")
        case .classic:
            cgImage = nil
        }
        if let cgImage {
            let aspect = CGFloat(cgImage.width) / CGFloat(max(1, cgImage.height))
            let height: CGFloat = 20
            let image = NSImage(cgImage: cgImage, size: NSSize(width: height * aspect, height: height))
            image.isTemplate = false
            return image
        }
        return NSImage(systemSymbolName: "snowflake", accessibilityDescription: "눈친구")!
    }

    @objc private func openUpdater() {
        if updateWindow == nil {
            updateWindow = UpdateWindowController(
                onBusyChanged: { [weak self] busy in
                    guard let self else { return }
                    self.isUpdating = busy
                    if busy {
                        self.statusItem.button?.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath",
                                                                accessibilityDescription: "업데이트 중")
                    } else {
                        self.statusItem.button?.image = self.statusBarIcon()
                    }
                    self.refreshPopoverIfShown()
                },
                onReleaseFound: { [weak self] release in
                    self?.availableRelease = release
                    self?.refreshPopoverIfShown()
                }
            )
        }
        updateWindow?.show(prefetchedRelease: availableRelease)
    }

    @objc private func toggleLoginItem() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "로그인 항목을 바꾸지 못했습니다."
            alert.informativeText = "앱을 응용 프로그램 폴더로 옮긴 뒤 다시 시도해주세요.\n\(error.localizedDescription)"
            alert.runModal()
        }
    }
}

// 빌드 스크립트 전용: 그림을 PNG로 저장하고 끝낸다.
let arguments = CommandLine.arguments
if arguments.count >= 3, arguments[1] == "--dump-art" {
    let directory = URL(fileURLWithPath: arguments[2], isDirectory: true)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let iconURL = Bundle.main.resourceURL?.appendingPathComponent("Themes/chiikawa/01_chiikawa_idle.png")
    let iconChar = iconURL.flatMap { NSImage(contentsOf: $0)?.cgImage(forProposedRect: nil, context: nil, hints: nil) }
    Sprites.writePNG(Sprites.iconImage(size: 1024, character: iconChar), to: directory.appendingPathComponent("icon.png"))
    let sheet = Sprites.makeContext(width: Int(Sprites.canvas.width) * PalPose.allCases.count * 4,
                                    height: Int(Sprites.canvas.height) * PalKind.allCases.count * 4)
    sheet.setFillColor(CGColor(red: 0.75, green: 0.82, blue: 0.9, alpha: 1))
    sheet.fill(CGRect(x: 0, y: 0, width: sheet.width, height: sheet.height))
    for kind in PalKind.allCases {
        for pose in PalPose.allCases {
            sheet.draw(Sprites.palImage(kind, pose, scale: 4),
                       in: CGRect(x: CGFloat(pose.rawValue) * Sprites.canvas.width * 4,
                                  y: CGFloat(kind.rawValue) * Sprites.canvas.height * 4,
                                  width: Sprites.canvas.width * 4, height: Sprites.canvas.height * 4))
        }
    }
    Sprites.writePNG(sheet.makeImage()!, to: directory.appendingPathComponent("sprites.png"))
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
