import AppKit
import UniformTypeIdentifiers

struct LatestRelease: Equatable {
    let tagName: String
    let version: String
    let dmgURL: URL?
    let releasePageURL: URL
}

enum ReleaseChecker {
    private static let repoBase = "https://github.com/juhee200/snow-pals"
    private static let latestWebURL = URL(string: "\(repoBase)/releases/latest")!
    private static let latestAPI = URL(string: "https://api.github.com/repos/juhee200/snow-pals/releases/latest")!

    private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    static func isNewer(_ remote: String, than local: String) -> Bool {
        let parse: (String) -> [Int] = { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let stripped = trimmed.hasPrefix("v") || trimmed.hasPrefix("V") ? String(trimmed.dropFirst()) : trimmed
            return stripped.split(separator: ".").map { part in
                Int(part.prefix(while: \.isNumber)) ?? 0
            }
        }
        let r = parse(remote)
        let l = parse(local)
        let n = max(r.count, l.count)
        for i in 0..<n {
            let rv = i < r.count ? r[i] : 0
            let lv = i < l.count ? l[i] : 0
            if rv != lv { return rv > lv }
        }
        return false
    }

    /// 공용 IP의 GitHub API 시간당 60회 제한(HTTP 403)을 피하기 위해
    /// 먼저 releases/latest 웹 리다이렉트로 최신 태그를 확인하고, 실패 시에만 API로 폴백한다.
    static func fetchLatest(completion: @escaping (Result<LatestRelease, Error>) -> Void) {
        fetchLatestViaRedirect { result in
            switch result {
            case .success(let release):
                DispatchQueue.main.async { completion(.success(release)) }
            case .failure:
                fetchLatestViaAPI(completion: completion)
            }
        }
    }

    private static func extractTag(from urlString: String) -> String? {
        guard let range = urlString.range(of: "/releases/tag/") else { return nil }
        let tail = urlString[range.upperBound...]
        let raw = tail.prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        let tag = String(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        return tag.isEmpty ? nil : tag
    }

    private static func fetchLatestViaRedirect(completion: @escaping (Result<LatestRelease, Error>) -> Void) {
        var req = URLRequest(url: latestWebURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.httpMethod = "HEAD"
        req.setValue("SnowPals/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        let delegate = NoRedirectDelegate()
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        session.dataTask(with: req) { _, response, error in
            defer { session.finishTasksAndInvalidate() }
            if let error {
                completion(.failure(error))
                return
            }
            guard let http = response as? HTTPURLResponse else {
                completion(.failure(NSError(domain: "SnowPalsUpdater", code: -1,
                                            userInfo: [NSLocalizedDescriptionKey: "최신 릴리스 응답을 읽지 못했습니다."])))
                return
            }
            let candidate = http.value(forHTTPHeaderField: "Location") ?? http.url?.absoluteString ?? ""
            guard let tagName = extractTag(from: candidate) else {
                completion(.failure(NSError(domain: "SnowPalsUpdater", code: http.statusCode,
                                            userInfo: [NSLocalizedDescriptionKey: "최신 릴리스 태그를 찾지 못했습니다."])))
                return
            }
            let version = (tagName.hasPrefix("v") || tagName.hasPrefix("V")) ? String(tagName.dropFirst()) : tagName
            let dmgURL = URL(string: "\(repoBase)/releases/download/\(tagName)/SnowPals-\(version).dmg")
            let pageURL = URL(string: "\(repoBase)/releases/tag/\(tagName)") ?? latestWebURL
            completion(.success(LatestRelease(tagName: tagName, version: version, dmgURL: dmgURL, releasePageURL: pageURL)))
        }.resume()
    }

    private static func fetchLatestViaAPI(completion: @escaping (Result<LatestRelease, Error>) -> Void) {
        var req = URLRequest(url: latestAPI, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("SnowPals/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: req) { data, response, error in
            if let error {
                DispatchQueue.main.async { completion(.failure(error)) }
                return
            }
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                let message = http.statusCode == 403
                    ? "GitHub 요청 제한(HTTP 403) · 잠시 후 다시 시도해주세요."
                    : "GitHub 응답 오류 (HTTP \(http.statusCode))"
                let err = NSError(domain: "SnowPalsUpdater", code: http.statusCode,
                                  userInfo: [NSLocalizedDescriptionKey: message])
                DispatchQueue.main.async { completion(.failure(err)) }
                return
            }
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tagName = json["tag_name"] as? String
            else {
                let err = NSError(domain: "SnowPalsUpdater", code: -1,
                                  userInfo: [NSLocalizedDescriptionKey: "최신 릴리스 정보를 읽지 못했습니다."])
                DispatchQueue.main.async { completion(.failure(err)) }
                return
            }

            let version = (tagName.hasPrefix("v") || tagName.hasPrefix("V")) ? String(tagName.dropFirst()) : tagName
            let htmlURL = (json["html_url"] as? String).flatMap(URL.init(string:)) ?? latestWebURL
            let assets = json["assets"] as? [[String: Any]] ?? []
            var dmgURL: URL?
            for asset in assets {
                if let name = asset["name"] as? String, name.lowercased().hasSuffix(".dmg"),
                   let rawURL = asset["browser_download_url"] as? String,
                   let url = URL(string: rawURL) {
                    dmgURL = url
                    break
                }
            }
            let release = LatestRelease(tagName: tagName, version: version, dmgURL: dmgURL, releasePageURL: htmlURL)
            DispatchQueue.main.async { completion(.success(release)) }
        }.resume()
    }
}

/// 온라인(GitHub Releases), 로컬 빌드 또는 .app/.dmg 파일로 SnowPals를 업데이트하는 GUI 창.
final class UpdateWindowController: NSObject, NSWindowDelegate, URLSessionDownloadDelegate, @unchecked Sendable {
    private let window: NSWindow
    private let versionLabel = NSTextField(labelWithString: "")
    private let onlineStatusLabel = NSTextField(labelWithString: "GitHub 최신 버전을 확인해보세요.")
    private let checkOnlineButton = NSButton(title: "버전 확인", target: nil, action: nil)
    private let onlineInstallButton = NSButton(title: "최신 버전 다운로드 및 설치", target: nil, action: nil)

    private let pathField = NSTextField(labelWithString: "")
    private let dmgCheck = NSButton(checkboxWithTitle: "DMG 설치 파일도 함께 생성", target: nil, action: nil)
    private let statusLabel = NSTextField(labelWithString: "업데이트할 준비가 되었습니다.")
    private let progressBar = NSProgressIndicator()
    private let logView = NSTextView()
    private let buildButton = NSButton(title: "로컬 빌드 업데이트", target: nil, action: nil)
    private let fileButton = NSButton(title: ".app / .dmg 파일 선택…", target: nil, action: nil)
    private let chooseFolderButton = NSButton(title: "폴더 변경…", target: nil, action: nil)
    private let cancelButton = NSButton(title: "닫기", target: nil, action: nil)

    private let defaults = UserDefaults.standard
    private var runningProcess: Process?
    private var downloadSession: URLSession?
    private var downloadTask: URLSessionDownloadTask?
    private var latestRelease: LatestRelease?
    private var isBusy = false
    private let onBusyChanged: (Bool) -> Void
    private let onReleaseFound: (LatestRelease?) -> Void

    private var savedSourcePath: String? {
        get { defaults.string(forKey: "sourcePath") }
        set { defaults.set(newValue, forKey: "sourcePath") }
    }

    init(onBusyChanged: @escaping (Bool) -> Void, onReleaseFound: @escaping (LatestRelease?) -> Void = { _ in }) {
        self.onBusyChanged = onBusyChanged
        self.onReleaseFound = onReleaseFound
        let rect = NSRect(x: 0, y: 0, width: 500, height: 460)
        window = NSWindow(contentRect: rect, styleMask: [.titled, .closable, .miniaturizable],
                          backing: .buffered, defer: false)
        window.title = "눈친구 업데이트"
        window.isReleasedWhenClosed = false
        super.init()
        window.delegate = self
        setupUI()
        refreshInfo()
    }

    func show(prefetchedRelease: LatestRelease? = nil) {
        refreshInfo()
        if let prefetchedRelease {
            applyCheckedRelease(prefetchedRelease)
        } else if latestRelease == nil && !isBusy {
            checkOnlineUpdate()
        }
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

        // 온라인 업데이트 섹션 (GitHub Releases)
        let onlineTitle = NSTextField(labelWithString: "온라인 업데이트 (GitHub Releases)")
        onlineTitle.font = .systemFont(ofSize: 12, weight: .semibold)
        onlineTitle.textColor = .secondaryLabelColor

        onlineStatusLabel.font = .systemFont(ofSize: 12)
        onlineStatusLabel.lineBreakMode = .byTruncatingTail
        onlineStatusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        checkOnlineButton.target = self
        checkOnlineButton.action = #selector(checkOnlineUpdate)
        checkOnlineButton.controlSize = .small

        onlineInstallButton.target = self
        onlineInstallButton.action = #selector(startOnlineUpdate)
        onlineInstallButton.bezelStyle = .rounded
        onlineInstallButton.keyEquivalent = "\r"
        onlineInstallButton.isEnabled = false

        let onlineRow = NSStackView(views: [onlineStatusLabel, checkOnlineButton, onlineInstallButton])
        onlineRow.orientation = .horizontal
        onlineRow.alignment = .centerY
        onlineRow.spacing = 8

        // 개발자용 로컬 프로젝트 폴더 섹션
        let folderTitle = NSTextField(labelWithString: "로컬 소스 빌드 (선택)")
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
        buildButton.bezelStyle = .rounded

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let buttonRow = NSStackView(views: [fileButton, buildButton, spacer, cancelButton])
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.spacing = 8

        let stack = NSStackView(views: [
            header,
            makeSeparator(),
            onlineTitle,
            onlineRow,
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
            onlineRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            pathRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            progressBar.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 110),
            buttonRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    private func makeSeparator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        box.translatesAutoresizingMaskIntoConstraints = false
        box.widthAnchor.constraint(equalToConstant: 460).isActive = true
        return box
    }

    private func refreshInfo() {
        let version = ReleaseChecker.currentVersion
        let buildTime = Bundle.main.object(forInfoDictionaryKey: "SnowPalsBuildTime") as? String ?? ""
        let location = Bundle.main.bundleURL.path
        let buildText = buildTime.isEmpty ? "v\(version)" : "v\(version) · 빌드 \(buildTime)"
        versionLabel.stringValue = "\(buildText)\n\(location)"

        if let dir = currentProjectDirectory() {
            pathField.stringValue = dir.path
            pathField.textColor = .labelColor
        } else {
            pathField.stringValue = "지정되지 않음 (로컬 빌드가 필요할 때만 선택)"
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
        checkOnlineButton.isEnabled = !busy
        onlineInstallButton.isEnabled = !busy && (latestRelease?.dmgURL != nil)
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

    private func applyCheckedRelease(_ release: LatestRelease) {
        latestRelease = release
        let current = ReleaseChecker.currentVersion
        if ReleaseChecker.isNewer(release.version, than: current) {
            onlineStatusLabel.stringValue = "새 버전 \(release.tagName) 사용 가능! (현재 v\(current))"
            onlineStatusLabel.textColor = .systemBlue
            onlineInstallButton.title = "\(release.tagName) 다운로드 및 설치"
            onReleaseFound(release)
        } else {
            onlineStatusLabel.stringValue = "최신 버전입니다 (\(release.tagName))"
            onlineStatusLabel.textColor = .secondaryLabelColor
            onlineInstallButton.title = "\(release.tagName) 다시 설치"
            onReleaseFound(nil)
        }
        onlineInstallButton.isEnabled = !isBusy && (release.dmgURL != nil)
    }

    // MARK: - 온라인 업데이트 (GitHub Releases)

    @objc private func checkOnlineUpdate() {
        guard !isBusy else { return }
        checkOnlineButton.isEnabled = false
        onlineStatusLabel.stringValue = "GitHub에서 최신 버전을 확인하는 중…"
        onlineStatusLabel.textColor = .secondaryLabelColor

        ReleaseChecker.fetchLatest { [weak self] result in
            guard let self else { return }
            self.checkOnlineButton.isEnabled = !self.isBusy
            switch result {
            case .success(let release):
                self.applyCheckedRelease(release)
            case .failure(let error):
                self.onlineStatusLabel.stringValue = "확인 실패: \(error.localizedDescription)"
                self.onlineStatusLabel.textColor = .systemRed
            }
        }
    }

    @objc private func startOnlineUpdate() {
        guard !isBusy, let release = latestRelease, let dmgURL = release.dmgURL else { return }
        setBusy(true)
        logView.string = ""
        progressBar.doubleValue = 2
        statusLabel.stringValue = "\(release.tagName) 다운로드 중…"
        appendLog("다운로드 시작: \(dmgURL.absoluteString)\n")

        let config = URLSessionConfiguration.ephemeral
        let session = URLSession(configuration: config, delegate: self, delegateQueue: .main)
        downloadSession = session
        let task = session.downloadTask(with: dmgURL)
        downloadTask = task
        task.resume()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard isBusy else { return }
        if totalBytesExpectedToWrite > 0 {
            let pct = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
            progressBar.doubleValue = 5 + pct * 55
            let doneMB = String(format: "%.1f", Double(totalBytesWritten) / 1_048_576.0)
            let totalMB = String(format: "%.1f", Double(totalBytesExpectedToWrite) / 1_048_576.0)
            statusLabel.stringValue = "다운로드 중… (\(doneMB) / \(totalMB) MB)"
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard isBusy else { return }
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("SnowPals-dl-\(UUID().uuidString)", isDirectory: true)
        let savedDMG = tempDir.appendingPathComponent("SnowPals-update.dmg")
        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: location, to: savedDMG)
        } catch {
            statusLabel.stringValue = "다운로드 파일을 저장하지 못했습니다."
            appendLog("오류: \(error.localizedDescription)\n")
            finishDownloadSession()
            setBusy(false)
            return
        }
        finishDownloadSession()
        appendLog("다운로드 완료. DMG 설치를 시작합니다…\n")
        progressBar.doubleValue = 65
        installFromDMG(dmgURL: savedDMG, extraCleanupDir: tempDir)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        finishDownloadSession()
        guard isBusy else { return }
        let nsErr = error as NSError
        if nsErr.code == NSURLErrorCancelled { return }
        statusLabel.stringValue = "다운로드에 실패했습니다."
        appendLog("오류: \(error.localizedDescription)\n")
        setBusy(false)
    }

    private func finishDownloadSession() {
        downloadTask = nil
        downloadSession?.finishTasksAndInvalidate()
        downloadSession = nil
    }

    // MARK: - 로컬 빌드 / 파일 업데이트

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
            downloadTask?.cancel()
            finishDownloadSession()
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
                self.replaceAndRelaunch(sourceApp: builtApp, cleanupTempDirs: [])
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
            replaceAndRelaunch(sourceApp: selected.standardizedFileURL, cleanupTempDirs: [])
            return
        }

        installFromDMG(dmgURL: selected, extraCleanupDir: nil)
    }

    private func installFromDMG(dmgURL: URL, extraCleanupDir: URL?) {
        statusLabel.stringValue = "DMG 이미지를 여는 중…"
        appendLog("DMG 열기: \(dmgURL.path)\n")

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
                attach.arguments = ["attach", dmgURL.path, "-nobrowse", "-readonly", "-mountpoint", mountDir.path]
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
                    self?.progressBar.doubleValue = 82
                    self?.statusLabel.stringValue = "앱 복사 준비 중…"
                    self?.appendLog("SnowPals.app 추출 중…\n")
                }
                try fm.copyItem(at: dmgApp, to: extractedApp)
                let cleanups = [tempRoot] + (extraCleanupDir.map { [$0] } ?? [])
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.progressBar.doubleValue = 100
                    self.statusLabel.stringValue = "앱을 교체하고 다시 실행하는 중…"
                    self.appendLog("앱 교체 및 재실행 중…\n")
                    self.replaceAndRelaunch(sourceApp: extractedApp, cleanupTempDirs: cleanups)
                }
            } catch {
                try? fm.removeItem(at: tempRoot)
                if let extraCleanupDir { try? fm.removeItem(at: extraCleanupDir) }
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.statusLabel.stringValue = "DMG 업데이트에 실패했습니다."
                    self.appendLog("오류: \(error.localizedDescription)\n")
                    self.setBusy(false)
                }
            }
        }
    }

    private func replaceAndRelaunch(sourceApp: URL, cleanupTempDirs: [URL]) {
        let currentBundle = Bundle.main.bundleURL.standardizedFileURL
        let targetApp: URL
        if currentBundle.path.hasPrefix("/Applications/") || currentBundle == sourceApp {
            targetApp = currentBundle
        } else {
            targetApp = URL(fileURLWithPath: "/Applications/SnowPals.app")
        }

        let script = """
        pid="$1"; src="$2"; dst="$3"; shift 3
        while kill -0 "$pid" 2>/dev/null; do sleep 0.1; done
        if [ "$src" != "$dst" ]; then
            staging="${dst}.new"
            rm -rf "$staging" && cp -R "$src" "$staging" && rm -rf "$dst" && mv "$staging" "$dst"
        fi
        /usr/bin/xattr -dr com.apple.quarantine "$dst" 2>/dev/null || true
        for dir in "$@"; do
            if [ -n "$dir" ]; then rm -rf "$dir"; fi
        done
        open "$dst"
        """
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = [
            "-c", script, "_",
            "\(ProcessInfo.processInfo.processIdentifier)",
            sourceApp.path,
            targetApp.path,
        ] + cleanupTempDirs.map(\.path)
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
