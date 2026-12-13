import AppKit

struct ThemeOptionViewData {
    let rawValue: String
    let title: String
    let subtitle: String
    let previewImage: NSImage?
}

struct MenuPopoverState {
    let snowing: Bool
    let intensity: Double
    let sweeperEnabled: Bool
    let burrowEnabled: Bool
    let selectedThemeRaw: String
    let themes: [ThemeOptionViewData]
    let palCount: Int
    let palScale: Double
    let launchAtLogin: Bool
    let isUpdating: Bool
    let availableUpdateTag: String?
    let versionText: String
    let headerIcon: NSImage?
    let sweeperIcon: NSImage?
}

struct MenuPopoverActions {
    let onToggleSnowing: (Bool) -> Void
    let onSelectIntensity: (Double) -> Void
    let onToggleSweeper: (Bool) -> Void
    let onToggleBurrow: (Bool) -> Void
    let onSelectTheme: (String) -> Void
    let onSelectPalCount: (Int) -> Void
    let onSelectPalScale: (Double) -> Void
    let onClearSnow: () -> Void
    let onOpenCharacterFolder: () -> Void
    let onReloadCharacters: () -> Void
    let onOpenUpdater: () -> Void
    let onToggleLaunchAtLogin: (Bool) -> Void
    let onQuit: () -> Void
}

private enum Palette {
    static let sky = NSColor(calibratedRed: 0.369, green: 0.710, blue: 0.969, alpha: 1.0) // #5EB5F7
    static let skySoft = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(calibratedRed: 0.369, green: 0.710, blue: 0.969, alpha: 0.22)
            : NSColor(calibratedRed: 0.639, green: 0.847, blue: 1.000, alpha: 0.28)
    }
    static let cardFill = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1.0, alpha: 0.06)
            : NSColor(calibratedRed: 0.941, green: 0.973, blue: 1.000, alpha: 0.85)
    }
    static let cardBorder = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1.0, alpha: 0.11)
            : NSColor(calibratedRed: 0.537, green: 0.812, blue: 0.941, alpha: 0.42)
    }
    static let chipFill = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1.0, alpha: 0.07)
            : NSColor(white: 1.0, alpha: 0.92)
    }
    static let hoverFill = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1.0, alpha: 0.13)
            : NSColor(calibratedRed: 0.880, green: 0.945, blue: 1.000, alpha: 0.95)
    }
}

/// 둥근 카드 컨테이너 (라이트/다크 모드 전환 시 레이어 색상 자동 갱신)
private final class CardView: NSView {
    var cornerRadius: CGFloat = 14 { didSet { layer?.cornerRadius = cornerRadius } }
    var fillColor: NSColor = Palette.cardFill { didSet { refreshColors() } }
    var borderColor: NSColor = Palette.cardBorder { didSet { refreshColors() } }
    var borderWidth: CGFloat = 1 { didSet { layer?.borderWidth = borderWidth } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.borderWidth = borderWidth
        refreshColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColors()
    }

    private func refreshColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = fillColor.cgColor
            layer?.borderColor = borderColor.cgColor
        }
    }
}

/// 클릭 가능한 둥근 버튼 (알약 세그먼트·테마 카드·빠른 작업 공용)
private final class PillButton: NSControl {
    var isSelectedState = false { didSet { updateStyle() } }
    var isHighlightedAccent = false { didSet { updateStyle() } }
    var cornerRadius: CGFloat = 10 { didSet { layer?.cornerRadius = cornerRadius } }
    var onClick: (() -> Void)?

    private var isHovered = false
    private var trackingArea: NSTrackingArea?
    private let titleField = NSTextField(labelWithString: "")
    private let subField = NSTextField(labelWithString: "")
    private let iconView = NSImageView()

    init(title: String, subtitle: String? = nil, image: NSImage? = nil, iconSize: CGFloat = 15,
         horizontal: Bool = true, fontSize: CGFloat = 12, weight: NSFont.Weight = .semibold) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.borderWidth = 1

        titleField.stringValue = title
        titleField.font = .systemFont(ofSize: fontSize, weight: weight)
        titleField.alignment = horizontal ? .center : .center
        titleField.lineBreakMode = .byTruncatingTail

        subField.stringValue = subtitle ?? ""
        subField.font = .systemFont(ofSize: 10, weight: .regular)
        subField.textColor = .secondaryLabelColor
        subField.alignment = .center
        subField.isHidden = (subtitle == nil || subtitle?.isEmpty == true)

        iconView.image = image
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.isHidden = (image == nil)

        let stack = NSStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.alignment = .centerY
        stack.distribution = .gravityAreas
        if horizontal {
            stack.orientation = .horizontal
            stack.spacing = 6
            if image != nil {
                stack.addArrangedSubview(iconView)
                NSLayoutConstraint.activate([
                    iconView.widthAnchor.constraint(equalToConstant: iconSize),
                    iconView.heightAnchor.constraint(equalToConstant: iconSize),
                ])
            }
            stack.addArrangedSubview(titleField)
        } else {
            stack.orientation = .vertical
            stack.alignment = .centerX
            stack.spacing = 4
            if image != nil {
                stack.addArrangedSubview(iconView)
                NSLayoutConstraint.activate([
                    iconView.widthAnchor.constraint(equalToConstant: iconSize),
                    iconView.heightAnchor.constraint(equalToConstant: iconSize),
                ])
            }
            stack.addArrangedSubview(titleField)
            if !subField.isHidden { stack.addArrangedSubview(subField) }
        }

        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
        ])
        updateStyle()
    }

    required init?(coder: NSCoder) { fatalError() }

    func setTitle(_ text: String) { titleField.stringValue = text }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true; updateStyle() }
    override func mouseExited(with event: NSEvent) { isHovered = false; updateStyle() }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        layer?.opacity = 0.78
    }

    override func mouseUp(with event: NSEvent) {
        layer?.opacity = 1.0
        guard isEnabled else { return }
        let loc = convert(event.locationInWindow, from: nil)
        if bounds.contains(loc) { onClick?() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateStyle()
    }

    private func updateStyle() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isSelectedState {
                layer?.backgroundColor = Palette.sky.cgColor
                layer?.borderColor = Palette.sky.cgColor
                layer?.borderWidth = 1.5
                titleField.textColor = .white
                subField.textColor = NSColor.white.withAlphaComponent(0.85)
                iconView.contentTintColor = .white
            } else if isHighlightedAccent {
                layer?.backgroundColor = Palette.skySoft.cgColor
                layer?.borderColor = Palette.sky.cgColor
                layer?.borderWidth = 1.5
                titleField.textColor = Palette.sky
                subField.textColor = .secondaryLabelColor
                iconView.contentTintColor = Palette.sky
            } else {
                layer?.backgroundColor = (isHovered ? Palette.hoverFill : Palette.chipFill).cgColor
                layer?.borderColor = Palette.cardBorder.cgColor
                layer?.borderWidth = 1
                titleField.textColor = .labelColor
                subField.textColor = .secondaryLabelColor
                iconView.contentTintColor = .labelColor
            }
        }
    }
}

/// 테마 전용 비주얼 카드 (실제 캐릭터 썸네일 + 선택 하이라이트)
private final class ThemeCardButton: NSControl {
    var isSelectedState = false { didSet { updateStyle() } }
    var onClick: (() -> Void)?

    private var isHovered = false
    private var trackingArea: NSTrackingArea?
    private let titleField = NSTextField(labelWithString: "")
    private let subField = NSTextField(labelWithString: "")
    private let checkDot = NSImageView()

    init(option: ThemeOptionViewData) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 13

        let imgView = NSImageView()
        imgView.image = option.previewImage ?? NSImage(systemSymbolName: "snowflake", accessibilityDescription: nil)
        imgView.imageScaling = .scaleProportionallyUpOrDown
        imgView.translatesAutoresizingMaskIntoConstraints = false

        titleField.stringValue = option.title
        titleField.font = .systemFont(ofSize: 12, weight: .semibold)
        titleField.lineBreakMode = .byTruncatingTail

        subField.stringValue = option.subtitle
        subField.font = .systemFont(ofSize: 10, weight: .regular)
        subField.textColor = .secondaryLabelColor
        subField.lineBreakMode = .byTruncatingTail

        checkDot.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)
        checkDot.contentTintColor = Palette.sky
        checkDot.translatesAutoresizingMaskIntoConstraints = false

        let textStack = NSStackView(views: [titleField, subField])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1

        let row = NSStackView(views: [imgView, textStack])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false

        addSubview(row)
        addSubview(checkDot)
        NSLayoutConstraint.activate([
            imgView.widthAnchor.constraint(equalToConstant: 28),
            imgView.heightAnchor.constraint(equalToConstant: 28),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            row.trailingAnchor.constraint(lessThanOrEqualTo: checkDot.leadingAnchor, constant: -4),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            checkDot.widthAnchor.constraint(equalToConstant: 14),
            checkDot.heightAnchor.constraint(equalToConstant: 14),
            checkDot.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            checkDot.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            heightAnchor.constraint(equalToConstant: 48),
        ])
        updateStyle()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true; updateStyle() }
    override func mouseExited(with event: NSEvent) { isHovered = false; updateStyle() }
    override func mouseDown(with event: NSEvent) { layer?.opacity = 0.82 }
    override func mouseUp(with event: NSEvent) {
        layer?.opacity = 1.0
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateStyle()
    }

    private func updateStyle() {
        checkDot.isHidden = !isSelectedState
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isSelectedState {
                layer?.backgroundColor = Palette.skySoft.cgColor
                layer?.borderColor = Palette.sky.cgColor
                layer?.borderWidth = 1.8
            } else {
                layer?.backgroundColor = (isHovered ? Palette.hoverFill : Palette.chipFill).cgColor
                layer?.borderColor = Palette.cardBorder.cgColor
                layer?.borderWidth = 1
            }
        }
    }
}

/// 메뉴 막대 클릭 시 표시되는 비주얼 컨트롤 팝오버.
final class MenuPopoverController: NSViewController {
    private let popover = NSPopover()
    private let actions: MenuPopoverActions
    private var currentState: MenuPopoverState?

    private let headerIconView = NSImageView()
    private let versionBadge = NSTextField(labelWithString: "")
    private let snowSwitch = NSSwitch()

    private var intensityButtons: [(value: Double, button: PillButton)] = []

    private let sweeperIconView = NSImageView()
    private let sweeperSubLabel = NSTextField(labelWithString: "")
    private let sweeperSwitch = NSSwitch()

    private let burrowSubLabel = NSTextField(labelWithString: "")
    private let burrowSwitch = NSSwitch()

    private let themeGridStack = NSStackView()
    private var themeButtons: [(raw: String, button: ThemeCardButton)] = []

    private let palCountBadge = NSTextField(labelWithString: "")
    private var palCountButtons: [(count: Int, button: PillButton)] = []
    private let palScaleBadge = NSTextField(labelWithString: "")
    private let palScaleSlider = NSSlider(value: 1, minValue: 0.6, maxValue: 2, target: nil, action: nil)

    private var updateButton: PillButton!
    private let loginCheck = NSButton(checkboxWithTitle: "로그인 시 자동 실행", target: nil, action: nil)

    init(actions: MenuPopoverActions) {
        self.actions = actions
        super.init(nibName: nil, bundle: nil)
        popover.contentViewController = self
        popover.behavior = .transient
        popover.animates = true
    }

    required init?(coder: NSCoder) { fatalError() }

    var isShown: Bool { popover.isShown }

    func close() { popover.performClose(nil) }

    func toggle(relativeTo button: NSStatusBarButton, state: MenuPopoverState) {
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        _ = view
        apply(state: state)
        NSApplication.shared.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    override func loadView() {
        let width: CGFloat = 320
        let effect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: 480))
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active

        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 10
        root.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(root)

        // 1. Header Card (아이콘 + 제목 + 버전 + 눈 내리기 스위치)
        let headerCard = CardView()
        headerCard.translatesAutoresizingMaskIntoConstraints = false

        let avatarBg = CardView()
        avatarBg.cornerRadius = 11
        avatarBg.fillColor = Palette.skySoft
        avatarBg.translatesAutoresizingMaskIntoConstraints = false
        headerIconView.imageScaling = .scaleProportionallyUpOrDown
        headerIconView.translatesAutoresizingMaskIntoConstraints = false
        avatarBg.addSubview(headerIconView)

        let appTitle = NSTextField(labelWithString: "눈친구")
        appTitle.font = .systemFont(ofSize: 15, weight: .bold)

        versionBadge.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        versionBadge.textColor = .secondaryLabelColor

        let titleCol = NSStackView(views: [appTitle, versionBadge])
        titleCol.orientation = .vertical
        titleCol.alignment = .leading
        titleCol.spacing = 1

        let snowLabel = NSTextField(labelWithString: "눈 내리기")
        snowLabel.font = .systemFont(ofSize: 11, weight: .medium)
        snowLabel.textColor = .secondaryLabelColor

        snowSwitch.controlSize = .small
        snowSwitch.target = self
        snowSwitch.action = #selector(snowSwitchChanged)

        let snowCol = NSStackView(views: [snowLabel, snowSwitch])
        snowCol.orientation = .horizontal
        snowCol.alignment = .centerY
        snowCol.spacing = 6

        let headerSpacer = NSView()
        headerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let headerRow = NSStackView(views: [avatarBg, titleCol, headerSpacer, snowCol])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 10
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerCard.addSubview(headerRow)

        NSLayoutConstraint.activate([
            avatarBg.widthAnchor.constraint(equalToConstant: 36),
            avatarBg.heightAnchor.constraint(equalToConstant: 36),
            headerIconView.widthAnchor.constraint(equalToConstant: 26),
            headerIconView.heightAnchor.constraint(equalToConstant: 26),
            headerIconView.centerXAnchor.constraint(equalTo: avatarBg.centerXAnchor),
            headerIconView.centerYAnchor.constraint(equalTo: avatarBg.centerYAnchor),
            headerRow.topAnchor.constraint(equalTo: headerCard.topAnchor, constant: 10),
            headerRow.bottomAnchor.constraint(equalTo: headerCard.bottomAnchor, constant: -10),
            headerRow.leadingAnchor.constraint(equalTo: headerCard.leadingAnchor, constant: 11),
            headerRow.trailingAnchor.constraint(equalTo: headerCard.trailingAnchor, constant: -11),
        ])
        root.addArrangedSubview(headerCard)

        // 2. 눈 양 (적게 · 보통 · 많이)
        let amountCard = CardView()
        amountCard.translatesAutoresizingMaskIntoConstraints = false
        let amountTitle = makeSectionLabel("눈 양")
        let amountRow = NSStackView()
        amountRow.orientation = .horizontal
        amountRow.distribution = .fillEqually
        amountRow.spacing = 6
        for (label, val) in [("적게", 0.5), ("보통", 1.0), ("많이", 2.0)] {
            let btn = PillButton(title: label, fontSize: 12, weight: .semibold)
            btn.cornerRadius = 9
            btn.heightAnchor.constraint(equalToConstant: 28).isActive = true
            btn.onClick = { [weak self] in self?.actions.onSelectIntensity(val) }
            amountRow.addArrangedSubview(btn)
            intensityButtons.append((val, btn))
        }
        let amountStack = NSStackView(views: [amountTitle, amountRow])
        amountStack.orientation = .vertical
        amountStack.alignment = .leading
        amountStack.spacing = 7
        amountStack.translatesAutoresizingMaskIntoConstraints = false
        amountCard.addSubview(amountStack)
        NSLayoutConstraint.activate([
            amountStack.topAnchor.constraint(equalTo: amountCard.topAnchor, constant: 10),
            amountStack.bottomAnchor.constraint(equalTo: amountCard.bottomAnchor, constant: -10),
            amountStack.leadingAnchor.constraint(equalTo: amountCard.leadingAnchor, constant: 11),
            amountStack.trailingAnchor.constraint(equalTo: amountCard.trailingAnchor, constant: -11),
            amountRow.widthAnchor.constraint(equalTo: amountStack.widthAnchor),
        ])
        root.addArrangedSubview(amountCard)

        // 3. 바닥 눈 청소부 + 눈굴 파기 통합 카드
        let floorCard = CardView()
        floorCard.translatesAutoresizingMaskIntoConstraints = false

        sweeperIconView.imageScaling = .scaleProportionallyUpOrDown
        sweeperIconView.translatesAutoresizingMaskIntoConstraints = false

        let sweeperTitle = NSTextField(labelWithString: "바닥 눈 청소부")
        sweeperTitle.font = .systemFont(ofSize: 12.5, weight: .semibold)

        sweeperSubLabel.font = .systemFont(ofSize: 10.5, weight: .regular)
        sweeperSubLabel.textColor = .secondaryLabelColor
        sweeperSubLabel.lineBreakMode = .byTruncatingTail

        let sweeperText = NSStackView(views: [sweeperTitle, sweeperSubLabel])
        sweeperText.orientation = .vertical
        sweeperText.alignment = .leading
        sweeperText.spacing = 2

        let sweeperSpacer = NSView()
        sweeperSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        sweeperSwitch.controlSize = .small
        sweeperSwitch.target = self
        sweeperSwitch.action = #selector(sweeperSwitchChanged)

        let sweeperRow = NSStackView(views: [sweeperIconView, sweeperText, sweeperSpacer, sweeperSwitch])
        sweeperRow.orientation = .horizontal
        sweeperRow.alignment = .centerY
        sweeperRow.spacing = 9

        let floorDivider = NSBox()
        floorDivider.boxType = .separator

        let burrowIcon = NSImageView()
        burrowIcon.image = NSImage(systemSymbolName: "pawprint.fill", accessibilityDescription: nil)
        burrowIcon.contentTintColor = Palette.sky
        burrowIcon.imageScaling = .scaleProportionallyUpOrDown
        burrowIcon.translatesAutoresizingMaskIntoConstraints = false

        let burrowTitle = NSTextField(labelWithString: "바닥 눈굴 파기")
        burrowTitle.font = .systemFont(ofSize: 12.5, weight: .semibold)

        burrowSubLabel.font = .systemFont(ofSize: 10.5, weight: .regular)
        burrowSubLabel.textColor = .secondaryLabelColor
        burrowSubLabel.lineBreakMode = .byTruncatingTail

        let burrowText = NSStackView(views: [burrowTitle, burrowSubLabel])
        burrowText.orientation = .vertical
        burrowText.alignment = .leading
        burrowText.spacing = 2

        let burrowSpacer = NSView()
        burrowSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        burrowSwitch.controlSize = .small
        burrowSwitch.target = self
        burrowSwitch.action = #selector(burrowSwitchChanged)

        let burrowRow = NSStackView(views: [burrowIcon, burrowText, burrowSpacer, burrowSwitch])
        burrowRow.orientation = .horizontal
        burrowRow.alignment = .centerY
        burrowRow.spacing = 9

        let floorStack = NSStackView(views: [sweeperRow, floorDivider, burrowRow])
        floorStack.orientation = .vertical
        floorStack.alignment = .leading
        floorStack.spacing = 8
        floorStack.translatesAutoresizingMaskIntoConstraints = false
        floorCard.addSubview(floorStack)
        NSLayoutConstraint.activate([
            sweeperIconView.widthAnchor.constraint(equalToConstant: 26),
            sweeperIconView.heightAnchor.constraint(equalToConstant: 26),
            burrowIcon.widthAnchor.constraint(equalToConstant: 22),
            burrowIcon.heightAnchor.constraint(equalToConstant: 22),
            floorStack.topAnchor.constraint(equalTo: floorCard.topAnchor, constant: 10),
            floorStack.bottomAnchor.constraint(equalTo: floorCard.bottomAnchor, constant: -10),
            floorStack.leadingAnchor.constraint(equalTo: floorCard.leadingAnchor, constant: 11),
            floorStack.trailingAnchor.constraint(equalTo: floorCard.trailingAnchor, constant: -11),
            sweeperRow.widthAnchor.constraint(equalTo: floorStack.widthAnchor),
            floorDivider.widthAnchor.constraint(equalTo: floorStack.widthAnchor),
            burrowRow.widthAnchor.constraint(equalTo: floorStack.widthAnchor),
        ])
        root.addArrangedSubview(floorCard)

        // 4. 캐릭터 테마 (비주얼 카드 그리드)
        let themeCard = CardView()
        themeCard.translatesAutoresizingMaskIntoConstraints = false
        let themeTitle = makeSectionLabel("캐릭터 테마")
        themeGridStack.orientation = .vertical
        themeGridStack.alignment = .leading
        themeGridStack.spacing = 6
        let themeStack = NSStackView(views: [themeTitle, themeGridStack])
        themeStack.orientation = .vertical
        themeStack.alignment = .leading
        themeStack.spacing = 7
        themeStack.translatesAutoresizingMaskIntoConstraints = false
        themeCard.addSubview(themeStack)
        NSLayoutConstraint.activate([
            themeStack.topAnchor.constraint(equalTo: themeCard.topAnchor, constant: 10),
            themeStack.bottomAnchor.constraint(equalTo: themeCard.bottomAnchor, constant: -10),
            themeStack.leadingAnchor.constraint(equalTo: themeCard.leadingAnchor, constant: 11),
            themeStack.trailingAnchor.constraint(equalTo: themeCard.trailingAnchor, constant: -11),
            themeGridStack.widthAnchor.constraint(equalTo: themeStack.widthAnchor),
        ])
        root.addArrangedSubview(themeCard)

        // 5. 친구 수 (모니터당)
        let palCard = CardView()
        palCard.translatesAutoresizingMaskIntoConstraints = false
        let palTitle = makeSectionLabel("친구 수 (모니터당)")
        palCountBadge.font = .monospacedDigitSystemFont(ofSize: 11, weight: .bold)
        palCountBadge.textColor = Palette.sky
        let palSpacer = NSView()
        palSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let palHeader = NSStackView(views: [palTitle, palSpacer, palCountBadge])
        palHeader.orientation = .horizontal
        palHeader.alignment = .centerY

        let palRow = NSStackView()
        palRow.orientation = .horizontal
        palRow.distribution = .fillEqually
        palRow.spacing = 5
        for count in [0, 1, 3, 5, 7, 8, 10] {
            let btn = PillButton(title: "\(count)", fontSize: 11.5, weight: .bold)
            btn.cornerRadius = 8
            btn.heightAnchor.constraint(equalToConstant: 26).isActive = true
            btn.onClick = { [weak self] in self?.actions.onSelectPalCount(count) }
            palRow.addArrangedSubview(btn)
            palCountButtons.append((count, btn))
        }
        // 캐릭터 크기 (창 위를 걷는 캐릭터)
        let scaleTitle = makeSectionLabel("캐릭터 크기")
        palScaleBadge.font = .monospacedDigitSystemFont(ofSize: 11, weight: .bold)
        palScaleBadge.textColor = Palette.sky
        let scaleSpacer = NSView()
        scaleSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let scaleHeader = NSStackView(views: [scaleTitle, scaleSpacer, palScaleBadge])
        scaleHeader.orientation = .horizontal
        scaleHeader.alignment = .centerY

        // 60%~200% 사이를 끄는 대로 바로 반영하는 슬라이더. 양 끝의 작은·큰 아이콘은 방향 표시다.
        palScaleSlider.isContinuous = true
        palScaleSlider.controlSize = .small
        palScaleSlider.target = self
        palScaleSlider.action = #selector(palScaleSliderChanged(_:))
        let smallIcon = NSImageView(image: NSImage(systemSymbolName: "figure.walk", accessibilityDescription: "작게") ?? NSImage())
        smallIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        smallIcon.contentTintColor = .secondaryLabelColor
        let largeIcon = NSImageView(image: NSImage(systemSymbolName: "figure.walk", accessibilityDescription: "크게") ?? NSImage())
        largeIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        largeIcon.contentTintColor = .secondaryLabelColor
        smallIcon.setContentHuggingPriority(.required, for: .horizontal)
        largeIcon.setContentHuggingPriority(.required, for: .horizontal)
        let scaleRow = NSStackView(views: [smallIcon, palScaleSlider, largeIcon])
        scaleRow.orientation = .horizontal
        scaleRow.alignment = .centerY
        scaleRow.spacing = 7

        let palStack = NSStackView(views: [palHeader, palRow, scaleHeader, scaleRow])
        palStack.orientation = .vertical
        palStack.alignment = .leading
        palStack.spacing = 7
        palStack.translatesAutoresizingMaskIntoConstraints = false
        palCard.addSubview(palStack)
        NSLayoutConstraint.activate([
            palStack.topAnchor.constraint(equalTo: palCard.topAnchor, constant: 10),
            palStack.bottomAnchor.constraint(equalTo: palCard.bottomAnchor, constant: -10),
            palStack.leadingAnchor.constraint(equalTo: palCard.leadingAnchor, constant: 11),
            palStack.trailingAnchor.constraint(equalTo: palCard.trailingAnchor, constant: -11),
            palHeader.widthAnchor.constraint(equalTo: palStack.widthAnchor),
            palRow.widthAnchor.constraint(equalTo: palStack.widthAnchor),
            scaleHeader.widthAnchor.constraint(equalTo: palStack.widthAnchor),
            scaleRow.widthAnchor.constraint(equalTo: palStack.widthAnchor),
        ])
        root.addArrangedSubview(palCard)

        // 6. 빠른 작업 (2x2 버튼 그리드)
        let clearBtn = PillButton(title: "쌓인 눈 치우기",
                                  image: NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil),
                                  iconSize: 13, fontSize: 11.5, weight: .semibold)
        clearBtn.heightAnchor.constraint(equalToConstant: 32).isActive = true
        clearBtn.onClick = { [weak self] in self?.actions.onClearSnow() }

        let folderBtn = PillButton(title: "캐릭터 폴더",
                                   image: NSImage(systemSymbolName: "folder", accessibilityDescription: nil),
                                   iconSize: 13, fontSize: 11.5, weight: .semibold)
        folderBtn.heightAnchor.constraint(equalToConstant: 32).isActive = true
        folderBtn.onClick = { [weak self] in
            self?.close()
            self?.actions.onOpenCharacterFolder()
        }

        let reloadBtn = PillButton(title: "캐릭터 새로고침",
                                   image: NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil),
                                   iconSize: 13, fontSize: 11.5, weight: .semibold)
        reloadBtn.heightAnchor.constraint(equalToConstant: 32).isActive = true
        reloadBtn.onClick = { [weak self] in self?.actions.onReloadCharacters() }

        updateButton = PillButton(title: "업데이트…",
                                  image: NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: nil),
                                  iconSize: 13, fontSize: 11.5, weight: .semibold)
        updateButton.heightAnchor.constraint(equalToConstant: 32).isActive = true
        updateButton.onClick = { [weak self] in
            self?.close()
            self?.actions.onOpenUpdater()
        }

        let actionRow1 = NSStackView(views: [clearBtn, folderBtn])
        actionRow1.orientation = .horizontal
        actionRow1.distribution = .fillEqually
        actionRow1.spacing = 6

        let actionRow2 = NSStackView(views: [reloadBtn, updateButton])
        actionRow2.orientation = .horizontal
        actionRow2.distribution = .fillEqually
        actionRow2.spacing = 6

        root.addArrangedSubview(actionRow1)
        root.addArrangedSubview(actionRow2)

        // 7. 하단: 로그인 시 자동 실행 + 종료
        loginCheck.font = .systemFont(ofSize: 11.5)
        loginCheck.controlSize = .small
        loginCheck.target = self
        loginCheck.action = #selector(loginCheckChanged)

        let quitBtn = NSButton(title: "종료", target: self, action: #selector(quitClicked))
        quitBtn.bezelStyle = .inline
        quitBtn.font = .systemFont(ofSize: 11.5, weight: .medium)
        quitBtn.contentTintColor = .secondaryLabelColor

        let footerSpacer = NSView()
        footerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let footerRow = NSStackView(views: [loginCheck, footerSpacer, quitBtn])
        footerRow.orientation = .horizontal
        footerRow.alignment = .centerY
        root.addArrangedSubview(footerRow)

        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: effect.topAnchor, constant: 12),
            root.bottomAnchor.constraint(equalTo: effect.bottomAnchor, constant: -12),
            root.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 12),
            root.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -12),
            effect.widthAnchor.constraint(equalToConstant: width),
            headerCard.widthAnchor.constraint(equalTo: root.widthAnchor),
            amountCard.widthAnchor.constraint(equalTo: root.widthAnchor),
            floorCard.widthAnchor.constraint(equalTo: root.widthAnchor),
            themeCard.widthAnchor.constraint(equalTo: root.widthAnchor),
            palCard.widthAnchor.constraint(equalTo: root.widthAnchor),
            actionRow1.widthAnchor.constraint(equalTo: root.widthAnchor),
            actionRow2.widthAnchor.constraint(equalTo: root.widthAnchor),
            footerRow.widthAnchor.constraint(equalTo: root.widthAnchor),
        ])

        self.view = effect
    }

    func apply(state: MenuPopoverState) {
        currentState = state
        headerIconView.image = state.headerIcon ?? NSImage(systemSymbolName: "snowflake", accessibilityDescription: nil)
        versionBadge.stringValue = state.versionText
        snowSwitch.state = state.snowing ? .on : .off

        for item in intensityButtons {
            item.button.isSelectedState = abs(item.value - state.intensity) < 0.01
        }

        sweeperIconView.image = state.sweeperIcon ?? NSImage(systemSymbolName: "wind", accessibilityDescription: nil)
        sweeperSwitch.state = state.sweeperEnabled ? .on : .off
        sweeperSubLabel.stringValue = state.sweeperEnabled
            ? "1cm 쌓이면 자동으로 쓸어 치워요"
            : "꺼짐 · 바닥에 눈이 끝없이 쌓여요"

        burrowSwitch.state = state.burrowEnabled ? .on : .off
        burrowSubLabel.stringValue = state.burrowEnabled
            ? "바닥 눈을 클릭·드래그해 눈굴을 파요"
            : "꺼짐 · 바닥 눈도 클릭이 통과해요"

        rebuildThemesIfNeeded(state.themes, selectedRaw: state.selectedThemeRaw)

        palCountBadge.stringValue = "\(state.palCount)마리"
        for item in palCountButtons {
            item.button.isSelectedState = (item.count == state.palCount)
        }
        palScaleBadge.stringValue = "\(Int((state.palScale * 100).rounded()))%"
        palScaleSlider.doubleValue = state.palScale

        if state.isUpdating {
            updateButton.setTitle("업데이트 중…")
            updateButton.isHighlightedAccent = true
        } else if let tag = state.availableUpdateTag {
            updateButton.setTitle("새 버전 \(tag)")
            updateButton.isHighlightedAccent = true
        } else {
            updateButton.setTitle("업데이트…")
            updateButton.isHighlightedAccent = false
        }

        loginCheck.state = state.launchAtLogin ? .on : .off
    }

    @objc private func palScaleSliderChanged(_ sender: NSSlider) {
        // 5% 단위로 맞춘다. 끄는 동안 팝오버 전체를 다시 그리지 않고 숫자만 바꾼다.
        let scale = (sender.doubleValue * 20).rounded() / 20
        palScaleBadge.stringValue = "\(Int((scale * 100).rounded()))%"
        actions.onSelectPalScale(scale)
    }

    private func rebuildThemesIfNeeded(_ themes: [ThemeOptionViewData], selectedRaw: String) {
        let existingKeys = themeButtons.map(\.raw)
        let newKeys = themes.map(\.rawValue)
        if existingKeys != newKeys {
            themeGridStack.arrangedSubviews.forEach {
                themeGridStack.removeArrangedSubview($0)
                $0.removeFromSuperview()
            }
            themeButtons.removeAll()

            var idx = 0
            while idx < themes.count {
                let row = NSStackView()
                row.orientation = .horizontal
                row.distribution = .fillEqually
                row.spacing = 6
                for offset in 0..<2 {
                    let pos = idx + offset
                    if pos < themes.count {
                        let opt = themes[pos]
                        let card = ThemeCardButton(option: opt)
                        card.onClick = { [weak self] in self?.actions.onSelectTheme(opt.rawValue) }
                        row.addArrangedSubview(card)
                        themeButtons.append((opt.rawValue, card))
                    } else {
                        row.addArrangedSubview(NSView())
                    }
                }
                themeGridStack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: themeGridStack.widthAnchor).isActive = true
                idx += 2
            }
        }

        for item in themeButtons {
            item.button.isSelectedState = (item.raw == selectedRaw)
        }
    }

    private func makeSectionLabel(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: 11, weight: .semibold)
        field.textColor = .secondaryLabelColor
        return field
    }

    @objc private func snowSwitchChanged() {
        actions.onToggleSnowing(snowSwitch.state == .on)
    }

    @objc private func sweeperSwitchChanged() {
        actions.onToggleSweeper(sweeperSwitch.state == .on)
    }

    @objc private func burrowSwitchChanged() {
        actions.onToggleBurrow(burrowSwitch.state == .on)
    }

    @objc private func loginCheckChanged() {
        actions.onToggleLaunchAtLogin(loginCheck.state == .on)
    }

    @objc private func quitClicked() {
        actions.onQuit()
    }
}
