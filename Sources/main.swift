import AppKit
import ServiceManagement

/// 모니터 한 대를 덮는 투명 창과 그 안의 SnowScene.
final class Overlay {
    let window: NSWindow
    let scene: SnowScene
    let origin: CGPoint   // 이 화면 좌상단의 CG 전역 좌표

    init(screen: NSScreen, primaryHeight: CGFloat) {
        let frame = screen.frame
        origin = CGPoint(x: frame.minX, y: primaryHeight - frame.maxY)
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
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
        window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true      // 클릭은 전부 아래 창으로 지나간다.
        window.isReleasedWhenClosed = false
        // 일반 창과 Dock보다 위, 메뉴 막대보다 아래. 전체 화면 Space(.fullScreenAuxiliary)에는 표시하지 않는다.
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) - 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        view.layer = scene.rootLayer
        view.wantsLayer = true
        window.contentView = view
        window.setFrame(frame, display: true)
        window.orderFrontRegardless()
    }
}

private enum CharacterTheme: String, CaseIterable {
    case chiikawa
    case twinkle
    case custom
    case classic

    var title: String {
        switch self {
        case .chiikawa: return "치이카와"
        case .twinkle: return "트윙클트윙클"
        case .custom: return "사용자 폴더"
        case .classic: return "기본 도형 (펭귄·여우·눈사람)"
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var overlays: [Overlay] = []
    private var statusItem: NSStatusItem!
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
    private var palCount: Int {
        get { defaults.object(forKey: "palCount") as? Int ?? 3 }
        set { defaults.set(newValue, forKey: "palCount") }
    }
    private func hasBundledTheme(_ theme: CharacterTheme) -> Bool {
        let folder: String
        switch theme {
        case .chiikawa: folder = "Themes/chiikawa"
        case .twinkle: folder = "Themes/twinkle"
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
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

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
        }
    }

    @objc private func screensChanged() { rebuildOverlays() }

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
            overlay.scene.snowing = snowing
            overlay.scene.intensity = intensity
            overlay.scene.setPalCount(palCount)
        }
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
        for overlay in overlays {
            if let windows {
                overlay.scene.updateWindows(windows.map {
                    (id: $0.id, pid: $0.pid, rect: $0.frame.offsetBy(dx: -overlay.origin.x, dy: -overlay.origin.y))
                })
            }
            overlay.scene.step(dt)
        }
    }

    // MARK: - 메뉴

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let snowItem = menu.addItem(withTitle: "눈 내리기", action: #selector(toggleSnow), keyEquivalent: "")
        snowItem.state = snowing ? .on : .off

        let amountMenu = NSMenu()
        for (title, value) in [("적게", 0.5), ("보통", 1.0), ("많이", 2.0)] {
            let item = amountMenu.addItem(withTitle: title, action: #selector(chooseIntensity(_:)), keyEquivalent: "")
            item.representedObject = value
            item.state = intensity == value ? .on : .off
        }
        menu.addItem(withTitle: "눈 양", action: nil, keyEquivalent: "").submenu = amountMenu

        let themeMenu = NSMenu()
        let bundledThemes = [CharacterTheme.chiikawa, .twinkle].filter { hasBundledTheme($0) }
        for option in bundledThemes {
            let item = themeMenu.addItem(withTitle: option.title, action: #selector(chooseTheme(_:)), keyEquivalent: "")
            item.representedObject = option.rawValue
            item.state = theme == option ? .on : .off
        }
        if !bundledThemes.isEmpty { themeMenu.addItem(.separator()) }
        for option in [CharacterTheme.custom, .classic] {
            let item = themeMenu.addItem(withTitle: option.title, action: #selector(chooseTheme(_:)), keyEquivalent: "")
            item.representedObject = option.rawValue
            item.state = theme == option ? .on : .off
        }
        menu.addItem(withTitle: "캐릭터", action: nil, keyEquivalent: "").submenu = themeMenu

        let palMenu = NSMenu()
        for count in [0, 1, 3, 5, 7, 8, 10] {
            let item = palMenu.addItem(withTitle: "\(count)마리", action: #selector(choosePalCount(_:)), keyEquivalent: "")
            item.tag = count
            item.state = palCount == count ? .on : .off
        }
        menu.addItem(withTitle: "친구 수 (모니터당)", action: nil, keyEquivalent: "").submenu = palMenu

        menu.addItem(withTitle: "캐릭터 그림 폴더 열기", action: #selector(openCharacterFolder), keyEquivalent: "")
        menu.addItem(withTitle: "캐릭터 그림 다시 불러오기", action: #selector(reloadCharacters), keyEquivalent: "")
        menu.addItem(withTitle: "쌓인 눈 치우기", action: #selector(clearSnow), keyEquivalent: "")
        menu.addItem(.separator())
        let updateTitle: String
        if isUpdating {
            updateTitle = "업데이트 진행 중…"
        } else if let rel = availableRelease {
            updateTitle = "새 버전 업데이트 (\(rel.tagName))…"
        } else {
            updateTitle = "업데이트…"
        }
        menu.addItem(withTitle: updateTitle, action: #selector(openUpdater), keyEquivalent: "u")
        let loginItem = menu.addItem(withTitle: "로그인 시 자동 실행", action: #selector(toggleLoginItem), keyEquivalent: "")
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(.separator())
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let buildTime = Bundle.main.object(forInfoDictionaryKey: "SnowPalsBuildTime") as? String ?? ""
        if !version.isEmpty {
            let label = buildTime.isEmpty ? "눈친구 v\(version)" : "눈친구 v\(version) (\(buildTime))"
            let infoItem = menu.addItem(withTitle: label, action: nil, keyEquivalent: "")
            infoItem.isEnabled = false
        }
        menu.addItem(withTitle: "눈친구 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        for item in menu.items where item.action != nil && item.action != #selector(NSApplication.terminate(_:)) {
            item.target = self
        }
        for item in amountMenu.items + themeMenu.items + palMenu.items { item.target = self }
    }

    @objc private func toggleSnow() { snowing.toggle(); applySettings() }

    @objc private func chooseTheme(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let selected = CharacterTheme(rawValue: raw) else { return }
        theme = selected
        if selected == .custom && Self.loadSpriteSets(from: characterFolder).isEmpty {
            openCharacterFolder()
        }
        applySettings()
    }

    @objc private func chooseIntensity(_ sender: NSMenuItem) {
        intensity = sender.representedObject as? Double ?? 1
        applySettings()
    }

    @objc private func choosePalCount(_ sender: NSMenuItem) {
        palCount = sender.tag
        applySettings()
    }

    @objc private func openCharacterFolder() {
        try? FileManager.default.createDirectory(at: characterFolder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(characterFolder)
    }

    @objc private func reloadCharacters() { applySettings() }

    @objc private func clearSnow() { overlays.forEach { $0.scene.clearSnow() } }

    private func statusBarIcon() -> NSImage {
        let cgImage: CGImage?
        switch theme {
        case .chiikawa:
            cgImage = loadBundledCGImage("Themes/chiikawa/01_chiikawa_idle.png")
        case .twinkle:
            cgImage = loadBundledCGImage("Themes/twinkle/07_rainbow_pom.png")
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
                },
                onReleaseFound: { [weak self] release in
                    self?.availableRelease = release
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
