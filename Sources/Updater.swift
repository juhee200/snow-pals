import AppKit
import UniformTypeIdentifiers

/// 로컬 빌드 또는 .app/.dmg 파일로 SnowPals를 업데이트하는 GUI 창.
final class UpdateWindowController: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let versionLabel = NSTextField(labelWithString: "")
    private let pathField = NSTextField(labelWithString: "")
    private let dmgCheck = NSButton(checkboxWithTitle: "DMG 설치 파일도 함께 생성", target: nil, action: nil)
    private let statusLabel = NSTextField(labelWithString: "업데이트할 준비가 되었습니다.")
    private let progressBar = NSProgressIndicator()
    private let logView = NSTextView()
    private let buildButton = NSButton(title: "지금 빌드 및 업데이트", target: nil, action: nil)
    private let fileButton = NSButton(title: ".app / .dmg로 업데이트…", target: nil, action: nil)
    private let chooseFolderButton = NSButton(title: "폴더 변경…", target: nil, action: nil)
    private let cancelButton = NSButton(title: "닫기", target: nil, action: nil)

    private let defaults = UserDefaults.standard
    private var runningProcess: Process?
    private var isBusy = false
    private let onBusyChanged: (Bool) -> Void

    private var savedSourcePath: String? {
        get { defaults.string(forKey: "sourcePath") }
        set { defaults.set(newValue, forKey: "sourcePath") }
    }

    init(onBusyChanged: @escaping (Bool) -> Void) {
        self.onBusyChanged = onBusyChanged
        let rect = NSRect(x: 0, y: 0, width: 480, height: 390)
        window = NSWindow(contentRect: rect, styleMask: [.titled, .closable, .miniaturizable],
                          backing: .buffered, defer: false)
        window.title = "눈친구 업데이트"
        window.isReleasedWhenClosed = false
        super.init()
        window.delegate = self
        setupUI()
        refreshInfo()
    }

    func show() {
        refreshInfo()
        NSApplication.shared.activate(ignoringOtherApps: true)
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
    }

    private func setupUI() {
        let root = NSView(frame: window.contentView!.bounds)
        root.autoresizingMask = [.width, .height]
        window.contentView = root

        // 상단: 앱 아이콘 + 제목 + 버전
        let iconView = NSImageView()
        iconView.image = NSApplication.shared.applicationIconImage
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = NSTextField(labelWithString: "눈친구 (SnowPals)")
        titleLabel.font = .boldSystemFont(ofSize: 16)

        versionLabel.font = .systemFont(ofSize: 12)
        versionLabel.textColor = .secondaryLabelColor

        let headerText = NSStackView(views: [titleLabel, versionLabel])
        headerText.orientation = .vertical
        headerText.alignment = .leading
        headerText.spacing = 3

        let header = NSStackView(views: [iconView, headerText])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 12

        // 프로젝트 폴더 행
        let folderTitle = NSTextField(labelWithString: "프로젝트 폴더")
        folderTitle.font = .systemFont(ofSize: 12, weight: .medium)
        folderTitle.textColor = .secondaryLabelColor

        pathField.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        pathField.lineBreakMode = .byTruncatingMiddle
        pathField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        chooseFolderButton.target = self
        chooseFolderButton.action = #selector(chooseFolder)
        chooseFolderButton.controlSize = .small

        let pathRow = NSStackView(views: [pathField, chooseFolderButton])
        pathRow.orientation = .horizontal
        pathRow.alignment = .centerY
        pathRow.spacing = 8

        dmgCheck.font = .systemFont(ofSize: 12)
        dmgCheck.state = .off

        // 진행 상태 + 프로그레스 바
        statusLabel.font = .systemFont(ofSize: 12, weight: .medium)
        progressBar.isIndeterminate = false
        progressBar.minValue = 0
        progressBar.maxValue = 100
        progressBar.doubleValue = 0
        progressBar.controlSize = .regular

        // 로그 뷰
        logView.isEditable = false
        logView.isSelectable = true
        logView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        logView.textColor = .labelColor
        logView.backgroundColor = .textBackgroundColor
        logView.textContainerInset = NSSize(width: 6, height: 6)
        logView.autoresizingMask = [.width]

        let scroll = NSScrollView()
        scroll.documentView = logView
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        // 하단 버튼 행
        fileButton.target = self
        fileButton.action = #selector(updateFromFile)

        cancelButton.target = self
        cancelButton.action = #selector(cancelOrClose)

        buildButton.target = self
        buildButton.action = #selector(startBuildUpdate)
        buildButton.keyEquivalent = "\r"
        buildButton.bezelStyle = .rounded

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let buttonRow = NSStackView(views: [fileButton, spacer, cancelButton, buildButton])
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.spacing = 8

        let stack = NSStackView(views: [
            header,
            makeSeparator(),
            folderTitle,
            pathRow,
            dmgCheck,
            makeSeparator(),
            statusLabel,
            progressBar,
            scroll,
            buttonRow,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)

        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 48),
            iconView.heightAnchor.constraint(equalToConstant: 48),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            header.widthAnchor.constraint(equalTo: stack.widthAnchor),
            pathRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            progressBar.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 115),
            buttonRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    private func makeSeparator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        box.translatesAutoresizingMaskIntoConstraints = false
        box.widthAnchor.constraint(equalToConstant: 440).isActive = true
        return box
    }

    private func refreshInfo() {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let buildTime = Bundle.main.object(forInfoDictionaryKey: "SnowPalsBuildTime") as? String ?? ""
        let location = Bundle.main.bundleURL.path
        let buildText = buildTime.isEmpty ? "v\(version)" : "v\(version) · 빌드 \(buildTime)"
        versionLabel.stringValue = "\(buildText)\n\(location)"

        if let dir = currentProjectDirectory() {
            pathField.stringValue = dir.path
            pathField.textColor = .labelColor
        } else {
            pathField.stringValue = "지정되지 않음 (build.sh가 있는 폴더를 선택하세요)"
            pathField.textColor = .secondaryLabelColor
        }
    }

    private func currentProjectDirectory() -> URL? {
        let fm = FileManager.default
        let candidates = [
            savedSourcePath,
            Bundle.main.object(forInfoDictionaryKey: "SnowPalsSourcePath") as? String,
        ].compactMap { $0 }
        for path in candidates {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            if fm.fileExists(atPath: url.appendingPathComponent("build.sh").path) {
                return url
            }
        }
        return nil
    }

    private func setBusy(_ busy: Bool) {
        isBusy = busy
        buildButton.isEnabled = !busy
        fileButton.isEnabled = !busy
        chooseFolderButton.isEnabled = !busy
        dmgCheck.isEnabled = !busy
        cancelButton.title = busy ? "취소" : "닫기"
        onBusyChanged(busy)
    }

    private func appendLog(_ text: String) {
        logView.string += text
        logView.scrollToEndOfDocument(nil)
    }

    private func updateProgress(from chunk: String) {
        for line in chunk.split(separator: "\n").map(String.init) {
            if line.contains("[1/5]") {
                statusLabel.stringValue = "arm64 바이너리 컴파일 중…"
                progressBar.doubleValue = 20
            } else if line.contains("[2/5]") {
                statusLabel.stringValue = "x86_64 바이너리 컴파일 중…"
                progressBar.doubleValue = 45
            } else if line.contains("[3/5]") {
                statusLabel.stringValue = "앱 아이콘 생성 중…"
                progressBar.doubleValue = 68
            } else if line.contains("[4/5]") {
                statusLabel.stringValue = "앱 서명 중…"
                progressBar.doubleValue = 82
            } else if line.contains("[5/5]") {
                statusLabel.stringValue = "DMG 설치 파일 생성 중…"
                progressBar.doubleValue = 92
            }
        }
    }

    // MARK: - 액션

    @objc private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.message = "build.sh가 있는 SnowPals 프로젝트 폴더를 선택해주세요."
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if let current = currentProjectDirectory() {
            panel.directoryURL = current
        }
        guard panel.runModal() == .OK, let selected = panel.url else { return }
        guard FileManager.default.fileExists(atPath: selected.appendingPathComponent("build.sh").path) else {
            showAlert(title: "프로젝트 폴더를 찾지 못했습니다.", detail: "선택한 폴더에 build.sh 파일이 없습니다.")
            return
        }
        savedSourcePath = selected.path
        refreshInfo()
    }

    @objc private func cancelOrClose() {
        if isBusy {
            runningProcess?.terminate()
            runningProcess = nil
            statusLabel.stringValue = "업데이트가 취소되었습니다."
            appendLog("\n[취소됨]\n")
            setBusy(false)
        } else {
            window.close()
        }
    }

    @objc private func startBuildUpdate() {
        guard !isBusy else { return }
        let projectURL: URL
        if let existing = currentProjectDirectory() {
            projectURL = existing
        } else {
            chooseFolder()
            guard let chosen = currentProjectDirectory() else { return }
            projectURL = chosen
        }

        let includeDMG = dmgCheck.state == .on
        setBusy(true)
        logView.string = ""
        progressBar.isIndeterminate = false
        progressBar.doubleValue = 8
        statusLabel.stringValue = "빌드를 시작하는 중…"
        appendLog("$ ./build.sh\(includeDMG ? "" : " --app-only")\n")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = includeDMG ? ["build.sh"] : ["build.sh", "--app-only"]
        process.currentDirectoryURL = projectURL
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        process.environment = env

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        runningProcess = process

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
            DispatchQueue.main.async {
                self?.appendLog(chunk)
                self?.updateProgress(from: chunk)
            }
        }

        process.terminationHandler = { [weak self] proc in
            pipe.fileHandleForReading.readabilityHandler = nil
            let remaining = pipe.fileHandleForReading.readDataToEndOfFile()
            let tailText = String(data: remaining, encoding: .utf8) ?? ""
            DispatchQueue.main.async {
                guard let self, self.isBusy else { return }
                self.runningProcess = nil
                if !tailText.isEmpty { self.appendLog(tailText) }
                guard proc.terminationStatus == 0 else {
                    self.statusLabel.stringValue = "빌드에 실패했습니다. (종료 코드 \(proc.terminationStatus))"
                    self.setBusy(false)
                    return
                }
                let builtApp = projectURL.appendingPathComponent("build/SnowPals.app").standardizedFileURL
                guard FileManager.default.fileExists(atPath: builtApp.path) else {
                    self.statusLabel.stringValue = "빌드된 앱을 찾지 못했습니다."
                    self.setBusy(false)
                    return
                }
                self.progressBar.doubleValue = 100
                self.statusLabel.stringValue = "앱을 교체하고 다시 실행하는 중…"
                self.appendLog("앱 교체 및 재실행 중…\n")
                self.replaceAndRelaunch(sourceApp: builtApp, cleanupTempDir: nil)
            }
        }

        do {
            try process.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            runningProcess = nil
            statusLabel.stringValue = "빌드를 실행하지 못했습니다."
            appendLog("오류: \(error.localizedDescription)\n")
            setBusy(false)
        }
    }

    @objc private func updateFromFile() {
        guard !isBusy else { return }
        let panel = NSOpenPanel()
        panel.message = "업데이트할 SnowPals.app 또는 SnowPals.dmg 파일을 선택해주세요."
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        var types: [UTType] = [.applicationBundle]
        if let dmgType = UTType(filenameExtension: "dmg") { types.append(dmgType) }
        panel.allowedContentTypes = types

        guard panel.runModal() == .OK, let selected = panel.url else { return }
        setBusy(true)
        logView.string = ""
        progressBar.doubleValue = 25

        if selected.pathExtension.lowercased() == "app" {
            let executable = selected.appendingPathComponent("Contents/MacOS/SnowPals")
            guard FileManager.default.fileExists(atPath: executable.path) else {
                statusLabel.stringValue = "올바른 SnowPals.app 번들이 아닙니다."
                setBusy(false)
                return
            }
            appendLog("선택한 앱: \(selected.path)\n")
            progressBar.doubleValue = 90
            statusLabel.stringValue = "앱을 교체하고 다시 실행하는 중…"
            replaceAndRelaunch(sourceApp: selected.standardizedFileURL, cleanupTempDir: nil)
            return
        }

        // .dmg 마운트 후 SnowPals.app 추출
        statusLabel.stringValue = "DMG 이미지를 여는 중…"
        appendLog("DMG 열기: \(selected.path)\n")

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                .appendingPathComponent("SnowPals-update-\(UUID().uuidString)", isDirectory: true)
            let mountDir = tempRoot.appendingPathComponent("mnt", isDirectory: true)
            let extractedApp = tempRoot.appendingPathComponent("SnowPals.app", isDirectory: true)
            let fm = FileManager.default

            do {
                try fm.createDirectory(at: mountDir, withIntermediateDirectories: true)
                let attach = Process()
                attach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
                attach.arguments = ["attach", selected.path, "-nobrowse", "-readonly", "-mountpoint", mountDir.path]
                let pipe = Pipe()
                attach.standardOutput = pipe
                attach.standardError = pipe
                try attach.run()
                let attachOut = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                attach.waitUntilExit()
                guard attach.terminationStatus == 0 else {
                    throw NSError(domain: "SnowPalsUpdater", code: Int(attach.terminationStatus),
                                  userInfo: [NSLocalizedDescriptionKey: "DMG 마운트 실패:\n\(attachOut)"])
                }
                defer {
                    let detach = Process()
                    detach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
                    detach.arguments = ["detach", mountDir.path, "-quiet", "-force"]
                    try? detach.run()
                    detach.waitUntilExit()
                }
                let dmgApp = mountDir.appendingPathComponent("SnowPals.app")
                guard fm.fileExists(atPath: dmgApp.appendingPathComponent("Contents/MacOS/SnowPals").path) else {
                    throw NSError(domain: "SnowPalsUpdater", code: 2,
                                  userInfo: [NSLocalizedDescriptionKey: "DMG 안에서 SnowPals.app을 찾지 못했습니다."])
                }
                DispatchQueue.main.async {
                    self?.progressBar.doubleValue = 70
                    self?.statusLabel.stringValue = "앱 복사 준비 중…"
                    self?.appendLog("SnowPals.app 추출 중…\n")
                }
                try fm.copyItem(at: dmgApp, to: extractedApp)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.progressBar.doubleValue = 100
                    self.statusLabel.stringValue = "앱을 교체하고 다시 실행하는 중…"
                    self.appendLog("앱 교체 및 재실행 중…\n")
                    self.replaceAndRelaunch(sourceApp: extractedApp, cleanupTempDir: tempRoot)
                }
            } catch {
                try? fm.removeItem(at: tempRoot)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.statusLabel.stringValue = "DMG 업데이트에 실패했습니다."
                    self.appendLog("오류: \(error.localizedDescription)\n")
                    self.setBusy(false)
                }
            }
        }
    }

    private func replaceAndRelaunch(sourceApp: URL, cleanupTempDir: URL?) {
        let currentBundle = Bundle.main.bundleURL.standardizedFileURL
        let targetApp: URL
        if currentBundle.path.hasPrefix("/Applications/") || currentBundle == sourceApp {
            targetApp = currentBundle
        } else {
            targetApp = URL(fileURLWithPath: "/Applications/SnowPals.app")
        }

        let script = """
        pid="$1"; src="$2"; dst="$3"; cleanup="$4"
        while kill -0 "$pid" 2>/dev/null; do sleep 0.1; done
        if [ "$src" != "$dst" ]; then
            staging="${dst}.new"
            rm -rf "$staging" && cp -R "$src" "$staging" && rm -rf "$dst" && mv "$staging" "$dst"
        fi
        if [ -n "$cleanup" ]; then rm -rf "$cleanup"; fi
        open "$dst"
        """
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = [
            "-c", script, "_",
            "\(ProcessInfo.processInfo.processIdentifier)",
            sourceApp.path,
            targetApp.path,
            cleanupTempDir?.path ?? "",
        ]
        do {
            try helper.run()
            NSApplication.shared.terminate(nil)
        } catch {
            statusLabel.stringValue = "앱을 교체하고 재실행하지 못했습니다."
            appendLog("오류: \(error.localizedDescription)\n")
            setBusy(false)
        }
    }

    private func showAlert(title: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.beginSheetModal(for: window, completionHandler: nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if isBusy {
            cancelOrClose()
            return false
        }
        return true
    }
}
