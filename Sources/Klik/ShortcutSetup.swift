import AppKit
import ServiceManagement

@MainActor
final class ShortcutSetup: NSWindowController, NSWindowDelegate {
    private enum Step { case practice, review, settings }

    private let firstRun: Bool
    private let currentShortcut: CaptureShortcut
    private let startPractice: (ShortcutSetup) -> Void
    private let save: (CaptureShortcut) throws -> Void
    private let changeLanguage: (LanguagePreference) -> Void
    private let changeHistoryLimit: (Int) throws -> Void
    private let didClose: () -> Void
    private var step: Step
    private var selected: CaptureShortcut
    private var issue: Error?
    private var recordingMonitor: Any?
    private var language: LanguagePreference
    private var strings: AppStrings
    private var historyLimit: Int
    private var isCheckingUpdates = false
    private var isDownloadingUpdate = false
    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    init(shortcut: CaptureShortcut, firstRun: Bool, issue: Error?,
         language: LanguagePreference, changeLanguage: @escaping (LanguagePreference) -> Void,
         historyLimit: Int, changeHistoryLimit: @escaping (Int) throws -> Void,
         startPractice: @escaping (ShortcutSetup) -> Void,
         save: @escaping (CaptureShortcut) throws -> Void, didClose: @escaping () -> Void) {
        self.firstRun = firstRun
        self.currentShortcut = shortcut
        self.startPractice = startPractice
        self.save = save
        self.changeLanguage = changeLanguage
        self.historyLimit = historyLimit
        self.changeHistoryLimit = changeHistoryLimit
        self.didClose = didClose
        self.step = firstRun ? .practice : .settings
        self.selected = shortcut
        self.issue = issue
        self.language = language
        self.strings = AppStrings(language: language.resolve())
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 544, height: firstRun ? 620 : 630),
                              styleMask: [.titled, .closable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.backgroundColor = KlikTheme.window
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace]
        super.init(window: window)
        window.delegate = self
        render()
        window.center()
    }

    required init?(coder: NSCoder) { nil }

    func present() {
        if strings.language != language.resolve() {
            strings = AppStrings(language: language.resolve())
            render()
        }
        NSApp.activate()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func showSettings() {
        stopRecording()
        step = .settings
        render()
        present()
    }

    @objc private func toggleLogin(_ sender: ForestSwitch) {
        do {
            if sender.state == .on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            issue = nil
        } catch {
            issue = LoginSettingError()
        }
        render()
    }

    @objc private func openLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }

    @objc private func chooseHistoryLimit(_ sender: NSSlider) {
        let choices = KlikPreferences.historyLimits
        let index = sender.integerValue
        guard choices.indices.contains(index) else { return }
        do {
            try changeHistoryLimit(choices[index])
            historyLimit = choices[index]
            issue = nil
        } catch {
            issue = HistorySettingError()
        }
        render()
    }

    @objc private func chooseSaveLocation() {
        guard let window else { return }
        let location = ScreenshotLocation()
        let panel = NSOpenPanel()
        panel.appearance = window.effectiveAppearance
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = strings(.chooseSaveLocation)
        panel.message = strings(.saveLocation)
        panel.directoryURL = try? location.resolve()
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let folder = panel.url else { return }
            do {
                try location.select(folder)
                self.issue = nil
            } catch {
                self.issue = SaveLocationSettingError()
            }
            self.render()
        }
    }

    @objc private func resetSaveLocation() {
        ScreenshotLocation().reset()
        issue = nil
        render()
    }

    @objc private func checkForUpdates() {
        guard !isCheckingUpdates && !isDownloadingUpdate else { return }
        isCheckingUpdates = true
        render()
        let version = appVersion
        Task { @MainActor [weak self] in
            let result = await UpdateChecker.check(currentVersion: version)
            guard let self else { return }
            self.isCheckingUpdates = false
            guard let window = self.window, window.isVisible else { return }
            self.render()
            let alert = NSAlert()
            switch result {
            case .upToDate:
                alert.messageText = self.strings(.updateCurrentTitle)
                alert.informativeText = self.strings(.updateCurrentBody)
                alert.addButton(withTitle: self.strings(.ok))
            case .available(let version, let downloadURL):
                alert.messageText = self.strings(.updateAvailableTitle)
                alert.informativeText = self.strings(downloadURL == nil ? .updateAvailableFallbackBody : .updateAvailableBody, version)
                alert.addButton(withTitle: self.strings(downloadURL == nil ? .openReleases : .downloadUpdate))
                alert.addButton(withTitle: self.strings(.cancel))
            case .unavailable:
                alert.messageText = self.strings(.updateErrorTitle)
                alert.informativeText = self.strings(.updateErrorBody)
                alert.addButton(withTitle: self.strings(.ok))
                alert.addButton(withTitle: self.strings(.openReleases))
            }
            KlikTheme.styleAlert(alert, in: window)
            alert.beginSheetModal(for: window) { response in
                switch (result, response) {
                case (.available(let version, let asset), .alertFirstButtonReturn):
                    if let asset { self.installUpdate(asset, version: version) }
                    else { NSWorkspace.shared.open(UpdateChecker.releasePage) }
                case (.unavailable, .alertSecondButtonReturn):
                    NSWorkspace.shared.open(UpdateChecker.releasePage)
                default: break
                }
            }
        }
    }

    private func installUpdate(_ asset: UpdateChecker.Asset, version: String) {
        guard !isDownloadingUpdate else { return }
        isDownloadingUpdate = true
        render()
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let app = Bundle.main.bundleURL.standardizedFileURL
                let prepared = try await Task.detached {
                    try await UpdateInstaller.prepare(asset, version: version, app: app)
                }.value
                do {
                    try UpdateInstaller.installAfterExit(prepared)
                } catch {
                    try? FileManager.default.removeItem(at: prepared.staged)
                    throw error
                }
                NSApp.terminate(nil)
            } catch {
                self.isDownloadingUpdate = false
                self.render()
                guard let window = self.window, window.isVisible else { return }
                let alert = NSAlert()
                alert.messageText = self.strings(.updateDownloadErrorTitle)
                alert.informativeText = self.strings(.updateDownloadErrorBody)
                alert.addButton(withTitle: self.strings(.ok))
                alert.addButton(withTitle: self.strings(.openReleases))
                KlikTheme.styleAlert(alert, in: window)
                alert.beginSheetModal(for: window) { response in
                    if response == .alertSecondButtonReturn { NSWorkspace.shared.open(UpdateChecker.releasePage) }
                }
            }
        }
    }

    // An already registered shortcut arrives through Carbon.
    func handleRegisteredShortcut(_ shortcut: CaptureShortcut) -> Bool {
        if step == .practice {
            startPractice(self)
            return true
        }
        guard window?.isKeyWindow == true, recordingMonitor != nil else { return false }
        accept(shortcut)
        return true
    }

    func windowWillClose(_ notification: Notification) {
        stopRecording()
        didClose()
    }

    func returnFromPractice(_ outcome: CapturePanel.Outcome) {
        if outcome == .exported {
            step = .review
            selected = currentShortcut
            render()
        }
        present()
    }

    @objc private func openPractice() {
        step = .practice
        render()
    }

    @objc private func startPracticeFromButton() { startPractice(self) }

    @objc private func chooseAnotherShortcut() {
        step = .review
        render()
    }

    @objc private func returnToSettings() {
        step = .settings
        render()
    }

    @objc private func chooseLanguage(_ sender: NSPopUpButton) {
        let choices = LanguagePreference.allCases
        guard choices.indices.contains(sender.indexOfSelectedItem) else { return }
        let selected = choices[sender.indexOfSelectedItem]
        guard selected != language else { return }
        stopRecording()
        language = selected
        changeLanguage(selected)
        strings = AppStrings(language: selected.resolve())
        render()
    }

    @objc private func restoreDefault() { accept(.defaultShortcut) }

    @objc private func beginRecording() {
        guard recordingMonitor == nil else { return }
        issue = nil
        recordingMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.window?.isKeyWindow == true else { return event }
            if !event.isARepeat {
                if CaptureShortcut.isCancelKey(event) {
                    self.cancelRecording()
                } else {
                    do {
                        self.accept(try CaptureShortcut(recording: event))
                    } catch {
                        self.issue = error
                        self.render()
                    }
                }
            }
            return nil
        }
        render()
    }

    @objc private func cancelRecording() {
        stopRecording()
        issue = nil
        render()
    }

    private func stopRecording() {
        guard let recordingMonitor else { return }
        NSEvent.removeMonitor(recordingMonitor)
        self.recordingMonitor = nil
    }

    private func accept(_ shortcut: CaptureShortcut) {
        stopRecording()
        issue = nil
        selected = shortcut
        render()
    }

    @objc private func finish() {
        do {
            try save(selected)
            close()
        } catch {
            issue = error
            render()
        }
    }

    private func render() {
        window?.title = "Klik. · " + strings(step == .settings ? .settingsTitle : .setupTitle)
        let root = SetupSurface(color: KlikTheme.window, cornerRadius: 0)
        let content = stack(.vertical, spacing: 10)
        let footer = stack(.horizontal, spacing: 8)
        let margin: CGFloat = 28
        let topInset: CGFloat = 40
        let bottomInset: CGFloat = 24
        let footerGap: CGFloat = 20
        root.addSubview(content)
        root.addSubview(footer)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: margin),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -margin),
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: topInset),
            content.bottomAnchor.constraint(lessThanOrEqualTo: footer.topAnchor, constant: -footerGap),
            footer.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            footer.leadingAnchor.constraint(greaterThanOrEqualTo: content.leadingAnchor),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -bottomInset)
        ])

        let header = header()
        content.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        content.setCustomSpacing(18, after: header)

        if step == .practice {
            addGuide(to: content, footer: footer)
        } else {
            addShortcut(to: content, footer: footer)
        }
        guard let window else { return }
        window.contentView = root
        root.layoutSubtreeIfNeeded()
        let fittedHeight = ceil(topInset + content.fittingSize.height + footerGap + footer.fittingSize.height + bottomInset)
        let minimumHeight: CGFloat = step == .settings ? 520 : 440
        let contentSize = CGSize(width: root.bounds.width, height: max(minimumHeight, fittedHeight))
        let oldFrame = window.frame
        var newFrame = window.frameRect(forContentRect: CGRect(origin: oldFrame.origin, size: contentSize))
        newFrame.origin.x = oldFrame.minX
        newFrame.origin.y = oldFrame.maxY - newFrame.height
        if let visible = window.screen?.visibleFrame {
            newFrame.origin.y = max(visible.minY, newFrame.origin.y)
        }
        window.setFrame(newFrame, display: window.isVisible)
    }

    private func header() -> NSStackView {
        let row = stack(.horizontal, spacing: 8)
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 36).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 36).isActive = true
        row.addArrangedSubview(icon)

        let words = stack(.vertical, spacing: 3)
        words.addArrangedSubview(label("Klik.", size: 17, weight: .bold))
        if step != .settings {
            let stepLabel = step == .practice ? "01 / 02" : "02 / 02"
            words.addArrangedSubview(label("\(strings(.setupTitle))  ·  \(stepLabel)",
                                           size: 11, weight: .medium, color: KlikTheme.mutedInk))
        }
        row.addArrangedSubview(words)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(spacer)
        if step != .settings { row.addArrangedSubview(languagePicker()) }
        return row
    }

    private func addGuide(to content: NSStackView, footer: NSStackView) {
        content.addArrangedSubview(label(strings(.guideTitle), size: 30, weight: .bold))
        content.addArrangedSubview(label(strings(.guideIntro), color: KlikTheme.mutedInk))
        let keys = stack(.vertical, spacing: 6)
        keys.addArrangedSubview(label(strings(.practicePress), size: 12, weight: .semibold, color: KlikTheme.mutedInk))
        keys.addArrangedSubview(label(currentShortcut.title(using: strings), size: 42, weight: .bold))
        let card = SetupSurface(color: KlikTheme.keycap, cornerRadius: KlikTheme.cornerRadius, content: keys, inset: 18)
        content.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        content.addArrangedSubview(label(strings(.guidePermission), size: 12, color: KlikTheme.mutedInk))
        if issue != nil {
            content.addArrangedSubview(label(strings(.practiceShortcutFallback, currentShortcut.title(using: strings)),
                                             size: 12, color: KlikTheme.danger))
            footer.addArrangedSubview(button(strings(.chooseAnotherShortcut), #selector(chooseAnotherShortcut)))
        }
        if !firstRun {
            footer.addArrangedSubview(iconButton("chevron-left", fallback: "chevron.left",
                label: .back, action: #selector(returnToSettings)))
        }
        footer.addArrangedSubview(button(strings(.practiceStart), #selector(startPracticeFromButton), primary: true))
    }

    private func addShortcut(to content: NSStackView, footer: NSStackView) {
        let recording = recordingMonitor != nil
        let reviewing = step == .review
        let title = reviewing ? strings(.shortcutPrompt) : strings(.settingsTitle)
        content.addArrangedSubview(label(title, size: 28, weight: .bold))
        if reviewing {
            content.addArrangedSubview(label(strings(.shortcutIntro), color: KlikTheme.mutedInk))
        }

        let settingsRows = stack(.vertical, spacing: 10)
        let settingsControlWidth: CGFloat = 146
        if !reviewing {
            let row = stack(.horizontal, spacing: 10)
            let words = stack(.vertical, spacing: 4)
            words.addArrangedSubview(label(strings(.language), weight: .semibold))
            words.addArrangedSubview(label(strings(.interfaceLanguage), size: 12, color: KlikTheme.mutedInk))
            row.addArrangedSubview(words)
            let spacer = NSView()
            spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            row.addArrangedSubview(spacer)
            let languageControl = languagePicker()
            languageControl.widthAnchor.constraint(equalToConstant: settingsControlWidth).isActive = true
            languageControl.heightAnchor.constraint(equalToConstant: KlikTheme.controlHeight).isActive = true
            row.addArrangedSubview(languageControl)
            settingsRows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: settingsRows.widthAnchor).isActive = true

            let loginRow = stack(.horizontal, spacing: 10)
            loginRow.addArrangedSubview(label(strings(.loginAtStartup), weight: .semibold))
            let loginSpacer = NSView()
            loginSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            loginRow.addArrangedSubview(loginSpacer)
            let login = ForestSwitch()
            login.target = self
            login.action = #selector(toggleLogin(_:))
            login.setAccessibilityLabel(strings(.loginAtStartup))
            let loginStatus = SMAppService.mainApp.status
            login.state = loginStatus == .enabled || loginStatus == .requiresApproval ? .on : .off
            loginRow.addArrangedSubview(login)
            settingsRows.addArrangedSubview(loginRow)
            loginRow.widthAnchor.constraint(equalTo: settingsRows.widthAnchor).isActive = true
            if loginStatus == .requiresApproval {
                settingsRows.addArrangedSubview(label(strings(.loginApproval), size: 12, color: KlikTheme.mutedInk))
                settingsRows.addArrangedSubview(button(strings(.openSystemSettings), #selector(openLoginItems)))
            }

            let historyRow = stack(.horizontal, spacing: 10)
            let historyWords = stack(.vertical, spacing: 4)
            historyWords.addArrangedSubview(label(strings(.historyLimit), weight: .semibold))
            let historyNote = label(strings(historyLimit == 0 ? .historyOffNote : .historyStorageNote), size: 12, color: KlikTheme.mutedInk)
            historyNote.preferredMaxLayoutWidth = 280
            historyWords.addArrangedSubview(historyNote)
            historyWords.widthAnchor.constraint(lessThanOrEqualToConstant: 280).isActive = true
            historyRow.addArrangedSubview(historyWords)
            let historySpacer = NSView()
            historySpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            historyRow.addArrangedSubview(historySpacer)
            let sliderContent = stack(.vertical, spacing: 1)
            sliderContent.alignment = .centerX
            let slider = NSSlider()
            let sliderCell = ForestSliderCell()
            slider.cell = sliderCell
            slider.minValue = 0
            slider.maxValue = Double(KlikPreferences.historyLimits.count - 1)
            slider.doubleValue = Double(KlikPreferences.historyLimits.firstIndex(of: historyLimit) ?? 2)
            slider.target = self
            slider.action = #selector(chooseHistoryLimit(_:))
            slider.numberOfTickMarks = KlikPreferences.historyLimits.count
            slider.allowsTickMarkValuesOnly = true
            slider.isContinuous = false
            slider.setAccessibilityLabel(strings(.historyLimit))
            slider.setAccessibilityValue(historyLimit == 0 ? strings(.historyOff) : strings(.historyLimitCount, historyLimit))
            slider.widthAnchor.constraint(equalToConstant: settingsControlWidth).isActive = true
            sliderContent.addArrangedSubview(slider)
            let ticks = NSView()
            ticks.translatesAutoresizingMaskIntoConstraints = false
            ticks.widthAnchor.constraint(equalToConstant: settingsControlWidth).isActive = true
            ticks.heightAnchor.constraint(equalToConstant: 14).isActive = true
            // The knob's centre stops half a knob width short of either edge.
            let travel = settingsControlWidth - sliderCell.knobThickness
            let step = travel / CGFloat(max(1, slider.numberOfTickMarks - 1))
            for (index, limit) in KlikPreferences.historyLimits.enumerated() {
                let tick = label(limit == 0 ? strings(.historyOff) : String(limit), size: 10, color: KlikTheme.mutedInk)
                tick.alignment = .center
                let centre = sliderCell.knobThickness / 2 + CGFloat(index) * step
                tick.frame = CGRect(x: centre - 15, y: 0, width: 30, height: 14)
                ticks.addSubview(tick)
            }
            sliderContent.addArrangedSubview(ticks)
            historyRow.addArrangedSubview(sliderContent)
            settingsRows.addArrangedSubview(historyRow)
            historyRow.widthAnchor.constraint(equalTo: settingsRows.widthAnchor).isActive = true

            let locationRow = stack(.horizontal, spacing: 10)
            let locationWords = stack(.vertical, spacing: 4)
            locationWords.addArrangedSubview(label(strings(.saveLocation), weight: .semibold))
            let location = ScreenshotLocation()
            let path = (try? location.resolve().path) ?? location.lastKnownPath ?? "—"
            let pathLabel = label(path, size: 12, color: KlikTheme.mutedInk)
            pathLabel.lineBreakMode = .byTruncatingMiddle
            pathLabel.maximumNumberOfLines = 1
            pathLabel.toolTip = path
            locationWords.addArrangedSubview(pathLabel)
            locationWords.widthAnchor.constraint(lessThanOrEqualToConstant: 280).isActive = true
            locationRow.addArrangedSubview(locationWords)
            let locationSpacer = NSView()
            locationSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            locationRow.addArrangedSubview(locationSpacer)
            let locationActions = stack(.vertical, spacing: 5)
            locationActions.alignment = .trailing
            let choose = button(strings(.chooseSaveLocation), #selector(chooseSaveLocation))
            choose.widthAnchor.constraint(equalToConstant: settingsControlWidth).isActive = true
            locationActions.addArrangedSubview(choose)
            if location.isCustom {
                let reset = button(strings(.resetSaveLocation), #selector(resetSaveLocation))
                reset.widthAnchor.constraint(equalToConstant: settingsControlWidth).isActive = true
                locationActions.addArrangedSubview(reset)
            }
            locationRow.addArrangedSubview(locationActions)
            settingsRows.addArrangedSubview(locationRow)
            locationRow.widthAnchor.constraint(equalTo: settingsRows.widthAnchor).isActive = true

        }

        let keys = stack(.vertical, spacing: 5)
        keys.addArrangedSubview(label(strings(.shortcut), size: reviewing ? 11 : 14, weight: .semibold,
                                     color: reviewing ? KlikTheme.mutedInk : KlikTheme.ink))
        let value = recording ? strings(.recording) : selected.title(using: strings)
        keys.addArrangedSubview(label(value, size: reviewing ? (recording ? 23 : 30) : 16, weight: .semibold))
        let keyContent: NSView
        if reviewing {
            keyContent = keys
        } else {
            let row = stack(.horizontal, spacing: 12)
            row.addArrangedSubview(keys)
            let spacer = NSView()
            spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            row.addArrangedSubview(spacer)
            let actions = stack(.vertical, spacing: 5)
            actions.alignment = .trailing
            if recording {
                actions.addArrangedSubview(button(strings(.cancelRecording), #selector(cancelRecording)))
            } else {
                actions.addArrangedSubview(button(strings(.recordShortcut), #selector(beginRecording)))
                if !selected.matches(.defaultShortcut) {
                    actions.addArrangedSubview(button(strings(.restoreDefault), #selector(restoreDefault)))
                }
            }
            for control in actions.arrangedSubviews {
                control.widthAnchor.constraint(equalToConstant: settingsControlWidth).isActive = true
            }
            row.addArrangedSubview(actions)
            keyContent = row
        }
        let card: SetupSurface
        if reviewing {
            card = SetupSurface(color: KlikTheme.keycap, cornerRadius: KlikTheme.cornerRadius, content: keyContent)
        } else {
            settingsRows.addArrangedSubview(keyContent)
            keyContent.widthAnchor.constraint(equalTo: settingsRows.widthAnchor).isActive = true
            card = SetupSurface(color: KlikTheme.card, cornerRadius: KlikTheme.cornerRadius, content: settingsRows, inset: 16)
        }
        if !reviewing {
            let versionRow = stack(.horizontal, spacing: 10)
            let versionWords = stack(.vertical, spacing: 5)
            versionWords.addArrangedSubview(label(strings(.appVersion), weight: .semibold))
            versionWords.addArrangedSubview(label(appVersion, size: 13, color: KlikTheme.mutedInk))
            versionRow.addArrangedSubview(versionWords)
            let spacer = NSView()
            spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            versionRow.addArrangedSubview(spacer)
            let update = button(strings(isDownloadingUpdate ? .downloadingUpdate : (isCheckingUpdates ? .checkingUpdates : .checkForUpdates)), #selector(checkForUpdates))
            update.isEnabled = !isCheckingUpdates && !isDownloadingUpdate
            update.widthAnchor.constraint(equalToConstant: settingsControlWidth).isActive = true
            versionRow.addArrangedSubview(update)
            settingsRows.addArrangedSubview(versionRow)
            versionRow.widthAnchor.constraint(equalTo: settingsRows.widthAnchor).isActive = true
        }
        content.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        if let issue {
            content.addArrangedSubview(label(strings.message(for: issue, fallback: .shortcutUnavailable),
                                             size: 12, color: KlikTheme.danger))
        } else if recording {
            content.addArrangedSubview(label(strings(.recordingHint), size: 12, color: KlikTheme.mutedInk))
        } else if reviewing {
            content.addArrangedSubview(label(strings(.reopenHint), size: 12, color: KlikTheme.mutedInk))
        }

        if reviewing {
            if recording {
                footer.addArrangedSubview(iconButton("x", fallback: "xmark",
                    label: .cancelRecording, action: #selector(cancelRecording)))
            } else {
                if !selected.matches(.defaultShortcut) {
                    footer.addArrangedSubview(button(strings(.restoreDefault), #selector(restoreDefault)))
                }
                footer.addArrangedSubview(button(strings(.recordShortcut), #selector(beginRecording)))
                let action: UIKey = selected.matches(.defaultShortcut) ? .useDefault : .useShortcut
                footer.addArrangedSubview(button(strings(action), #selector(finish), primary: true))
            }
        } else if !recording {
            footer.addArrangedSubview(button(strings(.done), #selector(finish), primary: true))
        }
    }

    private func languagePicker() -> NSPopUpButton {
        let picker = ForestPicker(frame: .zero, pullsDown: false)
        let choices = LanguagePreference.allCases
        picker.addItems(withTitles: choices.map { $0.title(using: strings) })
        picker.selectItem(at: choices.firstIndex(of: language) ?? 0)
        picker.target = self
        picker.action = #selector(chooseLanguage(_:))
        picker.setAccessibilityLabel(strings(.language))
        picker.bezelColor = KlikTheme.keycap
        return picker
    }

    private func stack(_ orientation: NSUserInterfaceLayoutOrientation, spacing: CGFloat) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = orientation
        stack.alignment = orientation == .vertical ? .leading : .centerY
        if orientation == .vertical { stack.setHuggingPriority(.required, for: .vertical) }
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    private func label(_ text: String, size: CGFloat = 14, weight: NSFont.Weight = .regular,
                       color: NSColor = KlikTheme.ink) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.preferredMaxLayoutWidth = 484
        return field
    }

    private func button(_ title: String, _ action: Selector, primary: Bool = false) -> NSButton {
        let button = ForestButton(title: title, target: self, action: action)
        if primary {
            button.isPrimary = true
            button.keyEquivalent = "\r"
        }
        return button
    }

    private func iconButton(_ symbol: String, fallback: String, label: UIKey, action: Selector) -> NSButton {
        let button = HoverButton()
        MarkupToolbarLayout.configureButton(button, symbol: symbol, fallback: fallback,
            label: strings(label), target: self, action: action)
        button.contentTintColor = symbol == "x" ? KlikTheme.danger : KlikTheme.ink
        button.refusesFirstResponder = false
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: MarkupToolbarLayout.buttonWidth),
            button.heightAnchor.constraint(equalToConstant: KlikTheme.controlHeight)
        ])
        return button
    }
}

// A native button-backed toggle gives the login setting a consistent accent,
// while retaining keyboard and accessibility activation.
private final class ForestSwitch: NSButton {
    override init(frame: NSRect) {
        super.init(frame: frame)
        title = ""
        setButtonType(.pushOnPushOff)
        isBordered = false
        focusRingType = .exterior
        setAccessibilityRole(.checkBox)
        setAccessibilitySubrole(NSAccessibility.Subrole(rawValue: "AXSwitch"))
    }

    required init?(coder: NSCoder) { nil }
    override var intrinsicContentSize: NSSize { NSSize(width: 40, height: 24) }
    override var state: NSControl.StateValue {
        didSet { needsDisplay = true }
    }

    override var focusRingMaskBounds: NSRect { trackRect }

    private var trackRect: CGRect {
        CGRect(x: bounds.midX - 20, y: bounds.midY - 10, width: 40, height: 20)
    }

    private var trackPath: NSBezierPath {
        let radius = trackRect.height / 2
        return NSBezierPath(roundedRect: trackRect, xRadius: radius, yRadius: radius)
    }

    override func drawFocusRingMask() { trackPath.fill() }

    override func draw(_ dirtyRect: NSRect) {
        let track = trackRect
        (state == .on ? KlikTheme.action : KlikTheme.outline).setFill()
        trackPath.fill()
        let inset: CGFloat = 2
        let diameter = track.height - 2 * inset
        let knobX = state == .on ? track.maxX - inset - diameter : track.minX + inset
        let knob = CGRect(x: knobX, y: track.minY + inset, width: diameter, height: diameter)
        (state == .on ? KlikTheme.actionInk : KlikTheme.card).setFill()
        NSBezierPath(ovalIn: knob).fill()
    }
}

private struct LoginSettingError: KlikLocalizedError {
    func message(using strings: AppStrings) -> String { strings(.loginError) }
}

private struct HistorySettingError: KlikLocalizedError {
    func message(using strings: AppStrings) -> String { strings(.historyErrorBody) }
}

private final class SetupSurface: NSView {
    private let color: NSColor

    init(color: NSColor, cornerRadius: CGFloat, content: NSView? = nil,
         inset: CGFloat = 14) {
        self.color = color
        super.init(frame: .zero)
        wantsLayer = true
        KlikTheme.round(layer, radius: cornerRadius, clips: cornerRadius > 0)
        updateColors()
        guard let content else { return }
        addSubview(content)
        content.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
            content.topAnchor.constraint(equalTo: topAnchor, constant: inset),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset)
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = color.cgColor
        }
    }
}

private struct SaveLocationSettingError: KlikLocalizedError {
    func message(using strings: AppStrings) -> String { strings(.saveLocationError) }
}
