import Cocoa
import SwiftUI
import NearbyShare
import UserNotifications
import Combine
import UniformTypeIdentifiers

@main
class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, MainAppDelegate, UNUserNotificationCenterDelegate {
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    lazy var model = TransferModel()
    private var workspaceWindow: SharingWorkspaceController?
    private var outsideClickMonitor: Any?
    private var localClickMonitor: Any?
    private var updateIdleObserver: AnyCancellable?
    private var workspaceIdleObserver: AnyCancellable?

#if DEBUG
    private var designPreviewWindow: NSWindow?
    private var designPreviewSettings: SettingsWindowController?
#endif

    func applicationDidFinishLaunching(_ notification: Notification) {
#if DEBUG
        if CommandLine.arguments.contains("--test-workspace") {
            Task { @MainActor in
                do { try await WorkspaceVerification.run(); exit(0) }
                catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
            }
            return
        }
        if CommandLine.arguments.contains("--preview-workspace"), PreviewRuntime.isSwiftUIPreviews {
            let fixture = TransferModel.makePreviewFixture(tab: .send, state: .sendFailure)
            let workspace = SharingWorkspaceController(model: fixture)
            workspaceWindow = workspace
            NSApp.setActivationPolicy(.regular)
            workspace.show(.transfers)
            return
        }
        if Bundle.main.object(forInfoDictionaryKey: "NearbyDropDesignPreview") as? Bool == true {
            showDesignPreview(); return
        }
#endif
#if DEBUG
        if let idx = CommandLine.arguments.firstIndex(of: "--generate-screenshots"),
           CommandLine.arguments.count > idx + 1 {
            generateWebsiteScreenshots(to: URL(fileURLWithPath: CommandLine.arguments[idx + 1]))
            exit(0)
        }
#endif
        guard !PreviewRuntime.isSwiftUIPreviews else { return }
        ThemeManager.shared.applyViceNightsEditionIfNeeded(
            Bundle.main.object(forInfoDictionaryKey: "ViceNightsEdition") as? Bool == true
        )
        NearbyConnectionManager.invalidateLegacyTrustedDevices()
        NearbyConnectionManager.cleanupAbandonedPartialFiles()
        TransferNotificationManager.configure()
        UNUserNotificationCenter.current().delegate = self
        model.enableDefaultLaunchAtLoginIfNeeded()
        UsageAnalytics.start()
        AnnouncementService.shared.start()
        AppUpdater.shared.canInstall = { [weak self] in
            guard let model=self?.model else { return false }
            return !model.sending && model.incoming.isEmpty && !model.usb.busy
                && model.queuedSends.isEmpty && !model.preparingQueuedFiles
                && !(self?.workspaceWindow?.hasPendingWork ?? false)
        }
        AppUpdater.shared.canAutomaticallyInstall = { [weak self] in
            guard let model = self?.model else { return false }
            return !model.hasPendingSharingWork && !(self?.workspaceWindow?.hasPendingWork ?? false)
        }
        AppUpdater.shared.onAvailabilityChanged = { [weak self] available in
            self?.statusItem?.button?.title = available ? " •" : ""
            self?.statusItem?.button?.setAccessibilityLabel(available ? "Nearby Drop, update available" : "Nearby Drop")
        }
        updateIdleObserver = model.objectWillChange.merge(with: model.usb.objectWillChange)
            .receive(on: RunLoop.main)
            .sink { _ in AppUpdater.shared.resumeDeferredInstallationIfPossible() }
        model.onConsent = { [weak self] id, accept in self?.consent(id, accept: accept) }
        NSApp.setActivationPolicy(.accessory)
        setupMainMenu()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = ThemeManager.shared.menuBarImage()
        statusItem.button?.target = self
        statusItem.button?.action = #selector(toggleMenu)
        statusItem.button?.setAccessibilityLabel("Nearby Drop")
        if let button = statusItem.button {
            let dropTarget = StatusItemDropTarget(frame: button.bounds)
            dropTarget.autoresizingMask = [.width, .height]
            dropTarget.canReceive = { [weak self] in
                guard let self else { return false }
                return !self.model.sending && !self.model.usb.busy && !self.model.isShowingUtilitySheet
            }
            dropTarget.onReceive = { [weak self] urls in
                guard let self else { return }
                self.model.setFiles(urls)
                self.model.tab = .send
                self.showPopover()
            }
            button.addSubview(dropTarget)
        }
        ThemeManager.shared.onMenuBarIconChanged = { [weak self] in
            self?.statusItem.button?.image = ThemeManager.shared.menuBarImage()
        }

        let popoverHosting = NSHostingController(rootView: MenuView(
            model: model,
            send: { [weak self] in self?.sendFiles(nil) },
            scan: { [weak self] in self?.scanCode(nil) },
            settings: { [weak self] in self?.openSettings(nil) },
            guide: { [weak self] in self?.openGuide(nil) },
            privacy: { [weak self] in self?.openPrivacy(nil) }
        ))
        popoverHosting.sizingOptions = []
        popover.contentViewController = popoverHosting
        popover.contentSize = NSSize(width: NearbyWindowMetrics.menuPopoverWidth, height: MenuView.preferredHeight(for: model))
        popover.behavior = .applicationDefined
        popover.delegate = self

        AppUpdater.shared.start()
        NearbyConnectionManager.shared.mainAppDelegate = self
        NearbyConnectionManager.shared.becomeVisible()

        NotificationCenter.default.addObserver(forName: .didFinishChoosingFiles, object: nil, queue: .main) { [weak self] _ in
            guard let self = self else { return }
            if !self.popover.isShown {
                self.showPopover()
            } else if let window = self.popover.contentViewController?.view.window {
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
            }
        }

        if !UserDefaults.standard.bool(forKey: "hasCompletedOnboarding")
            || !UserDefaults.standard.bool(forKey: "diagnosticsDisclosureSeen") {
            OnboardingWindowController.showOnboarding(onFinished: { [weak self] in
                self?.showPopover()
            })
        }
    }

    func showConnectionDoctor() {
        showWorkspace(.diagnostics)
    }

    func showWorkspace(_ section: WorkspaceSection = .transfers) {
        popover.performClose(nil)
        if workspaceWindow == nil {
            let controller = SharingWorkspaceController(model: model)
            workspaceWindow = controller
            workspaceIdleObserver = controller.state.recipes.objectWillChange.merge(with: controller.state.objectWillChange)
                .receive(on: RunLoop.main).sink { _ in AppUpdater.shared.resumeDeferredInstallationIfPossible() }
        }
        workspaceWindow?.show(section)
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // App Menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "Nearby Drop")
        let aboutItem = NSMenuItem(title: "About Nearby Drop", action: #selector(openAbout(_:)), keyEquivalent: "")
        aboutItem.target = self
        appMenu.addItem(aboutItem)
        let updates = NSMenuItem(title: "Check for Updates…", action: #selector(openUpdates(_:)), keyEquivalent: "")
        updates.target = self
        appMenu.addItem(updates)
        appMenu.addItem(NSMenuItem.separator())
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings(_:)), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        let workspaceItem = NSMenuItem(title: "Open Workspace…", action: #selector(openSharingWorkspace(_:)), keyEquivalent: "0")
        workspaceItem.target = self
        appMenu.addItem(workspaceItem)
        appMenu.addItem(NSMenuItem.separator())
        let servicesItem = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        let servicesMenu = NSMenu(title: "Services")
        servicesItem.submenu = servicesMenu
        NSApp.servicesMenu = servicesMenu
        appMenu.addItem(servicesItem)
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "Hide Nearby Drop", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = NSMenuItem(title: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthers)
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "Quit Nearby Drop", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // File Menu
        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        for (title, action, key) in [
            ("Show Nearby Drop", #selector(showMenu(_:)), "0"),
            ("Send Files…", #selector(sendFiles(_:)), "o"),
            ("Scan QR Code…", #selector(scanCode(_:)), "r"),
            ("Open Downloads", #selector(openDownloads(_:)), "d")
        ] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            fileMenu.addItem(item)
        }
        fileMenu.addItem(NSMenuItem.separator())
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        // Edit Menu
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: #selector(UndoManager.undo), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: "Redo", action: #selector(UndoManager.redo), keyEquivalent: "Z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // View Menu
        let viewMenuItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        let sendTab = NSMenuItem(title: "Send", action: #selector(showSendTab(_:)), keyEquivalent: "1")
        sendTab.target = self
        viewMenu.addItem(sendTab)
        let receiveTab = NSMenuItem(title: "Receive", action: #selector(showReceiveTab(_:)), keyEquivalent: "2")
        receiveTab.target = self
        viewMenu.addItem(receiveTab)
        let historyTab = NSMenuItem(title: "Transfers", action: #selector(showHistoryTab(_:)), keyEquivalent: "3")
        historyTab.target = self
        viewMenu.addItem(historyTab)
        let usbTab = NSMenuItem(title: "USB", action: #selector(showUSBTab(_:)), keyEquivalent: "4")
        usbTab.target = self
        viewMenu.addItem(usbTab)
        viewMenuItem.submenu = viewMenu
        mainMenu.addItem(viewMenuItem)

        // Window Menu
        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(NSMenuItem.separator())
        windowMenu.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)
        NSApp.windowsMenu = windowMenu

        // Help Menu
        let helpMenuItem = NSMenuItem()
        let helpMenu = NSMenu(title: "Help")
        let guideItem = NSMenuItem(title: "Nearby Drop Quick Start Guide", action: #selector(openGuide(_:)), keyEquivalent: "?")
        guideItem.target = self
        helpMenu.addItem(guideItem)
        let reportItem = NSMenuItem(title: "Export Diagnostic Report…", action: #selector(openDiagnosticReport(_:)), keyEquivalent: "")
        reportItem.target = self
        helpMenu.addItem(reportItem)
        let privacyItem = NSMenuItem(title: "Privacy & Security Policy", action: #selector(openPrivacy(_:)), keyEquivalent: "")
        privacyItem.target = self
        helpMenu.addItem(privacyItem)
        helpMenu.addItem(NSMenuItem.separator())
        let githubItem = NSMenuItem(title: "Nearby Drop on GitHub…", action: #selector(openGitHub(_:)), keyEquivalent: "")
        githubItem.target = self
        helpMenu.addItem(githubItem)
        helpMenuItem.submenu = helpMenu
        mainMenu.addItem(helpMenuItem)
        NSApp.helpMenu = helpMenu

        NSApp.mainMenu = mainMenu
    }

    // MARK: - NSPopoverDelegate
    func popoverWillShow(_ notification: Notification) {
        let resolved = ThemeManager.shared.resolvedTheme
        if let scheme = resolved.colorScheme {
            popover.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        } else {
            popover.appearance = nil
        }
        if let palette = resolved.palette, let view = popover.contentViewController?.view {
            view.wantsLayer = true
            view.layer?.backgroundColor = NSColor(palette.background).cgColor
            view.layer?.isOpaque = true
        } else if let view = popover.contentViewController?.view {
            view.layer?.backgroundColor = nil
        }
        if let window = popover.contentViewController?.view.window {
            window.level = .popUpMenu
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        }
        startMonitoringOutsideClicks()
    }

    func popoverDidShow(_ notification: Notification) {
        if let window = popover.contentViewController?.view.window {
            window.level = .popUpMenu
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(nil)
            window.orderFrontRegardless()
        }
    }

    func popoverDidClose(_ notification: Notification) {
        stopMonitoringOutsideClicks()
        model.scanning = false
    }

    func popoverShouldClose(_ popover: NSPopover) -> Bool {
        return !shouldPreventPopoverDismissal()
    }

    private func shouldPreventPopoverDismissal() -> Bool {
        if model.isShowingUtilitySheet || model.scanning || model.isChoosingDirectory || model.isChoosingFiles || model.usb.isChoosingFiles {
            return true
        }
        if NSApp.windows.contains(where: { ($0 is NSOpenPanel || $0 is NSSavePanel) && $0.isVisible }) {
            return true
        }
        return false
    }

    private func startMonitoringOutsideClicks() {
        stopMonitoringOutsideClicks()
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.handleOutsideClick()
        }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            self?.handleLocalClick(event)
            return event
        }
    }

    private func stopMonitoringOutsideClicks() {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
        if let monitor = localClickMonitor {
            NSEvent.removeMonitor(monitor)
            localClickMonitor = nil
        }
    }

    private func handleOutsideClick() {
        guard popover.isShown, !shouldPreventPopoverDismissal() else { return }
        let mouseLocation = NSEvent.mouseLocation
        if let buttonWindow = statusItem.button?.window, buttonWindow.frame.contains(mouseLocation) {
            return
        }
        if let popoverWindow = popover.contentViewController?.view.window, popoverWindow.frame.contains(mouseLocation) {
            return
        }
        popover.performClose(nil)
    }

    private func handleLocalClick(_ event: NSEvent) {
        guard popover.isShown, !shouldPreventPopoverDismissal() else { return }
        guard let popoverWindow = popover.contentViewController?.view.window else { return }
        if event.window === popoverWindow || event.window === statusItem.button?.window {
            return
        }
        popover.performClose(nil)
    }

    @objc private func toggleMenu() {
        if popover.isShown { popover.performClose(nil) }
        else { showPopover() }
    }

    func showPopover() {
        guard let button = statusItem.button else { return }
        if !popover.isShown {
            NSApp.activate(ignoringOtherApps: true)
            popover.contentSize = NSSize(width: NearbyWindowMetrics.menuPopoverWidth, height: MenuView.preferredHeight(for: model))
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            if let window = popover.contentViewController?.view.window {
                window.level = .popUpMenu
                window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
                window.makeKeyAndOrderFront(nil)
                window.orderFrontRegardless()
            }
            startMonitoringOutsideClicks()
        }
    }

    func resizePopover(to height: CGFloat) {
        guard popover.isShown else { return }
        popover.contentSize = NSSize(width: NearbyWindowMetrics.menuPopoverWidth, height: height)
    }
    @objc func showMenu(_ sender: Any?) { showPopover() }
    @objc func openSettings(_ sender: Any?) {
        showWorkspace(.general)
    }
    @objc func openAppearance(_ sender: Any?) {
        showWorkspace(.appearance)
    }
    @objc func openGuide(_ sender: Any?) {
        showWorkspace(.guide)
    }
    @objc func openDiagnosticReport(_ sender: Any?) {
        showWorkspace(.diagnostics)
    }
    @objc func openPrivacy(_ sender: Any?) {
        popover.performClose(nil)
        if let url = URL(string: "https://github.com/arslanbasharat-o-o/NearByDrop#privacy--security") {
            NSWorkspace.shared.open(url)
        }
    }
    @objc func openAbout(_ sender: Any?) {
        showWorkspace(.about)
    }
    @objc func openUpdates(_ sender: Any?) { showWorkspace(.about); AppUpdater.shared.check() }
    @objc func openGitHub(_ sender: Any?) {
        if let url = URL(string: "https://github.com/arslanbasharat-o-o/NearByDrop") {
            NSWorkspace.shared.open(url)
        }
    }
    @objc func showSendTab(_ sender: Any?) {
        model.tab = .send
        showPopover()
    }
    @objc func showReceiveTab(_ sender: Any?) {
        model.tab = .receive
        showPopover()
    }
    @objc func showHistoryTab(_ sender: Any?) {
        model.tab = .history
        showPopover()
    }
    @objc func showUSBTab(_ sender: Any?) {
        model.tab = .usb
        showPopover()
    }
    @MainActor @objc func sendFiles(_ sender: Any?) {
        model.tab = .send
        model.chooseFiles()
    }
    @objc func scanCode(_ sender: Any?) {
        model.tab = .receive
        model.scanning = true
        showPopover()
    }
    @objc func openDownloads(_ sender: Any?) { TransferModel.openDownloads() }
    @objc func openSharingWorkspace(_ sender: Any?) { showWorkspace() }
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPopover()
        return true
    }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        DispatchQueue.main.async { [weak self] in
            switch response.actionIdentifier {
            case "NearbyDrop.OpenAnnouncements":
                self?.showWorkspace(.announcements)
            case TransferNotificationManager.showDownloadsAction:
                TransferModel.openDownloads()
            case TransferNotificationManager.openAppAction, UNNotificationDefaultActionIdentifier:
                if response.notification.request.content.categoryIdentifier == "NearbyDrop.Announcements" {
                    self?.showWorkspace(.announcements)
                } else { self?.showPopover() }
            default:
                break
            }
            completionHandler()
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if AppUpdater.shared.busy && !AppUpdater.shared.canRestart {
            AppUpdater.shared.deferInstallationForTransfer()
            return .terminateCancel
        }
        return .terminateNow
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) {
#if DEBUG
        if Bundle.main.object(forInfoDictionaryKey: "NearbyDropDesignPreview") as? Bool == true { return }
#endif
        model.discardPreparedShares()
    }

    private func consent(_ id: String, accept: Bool) {
        guard model.incoming[id] != nil, !model.accepted.contains(id) else { return }
        if accept { model.acceptIncomingOperation(id) }
        else { model.finishIncomingOperation(id, outcome: .declined) }
        IncomingConsentPresentationState.applyDecision(
            transferID: id,
            accepted: accept,
            incoming: &model.incoming,
            progress: &model.incomingProgress,
            acceptedIDs: &model.accepted
        )
        if accept {
            if model.qrTransferID == id, let info = model.incoming[id] {
                let desc: String
                if let first = info.transfer.files.first {
                    desc = info.transfer.files.count > 1 ? "\(first.name) (+\(info.transfer.files.count - 1))" : first.name
                } else {
                    desc = info.transfer.textDescription ?? "Files"
                }
                model.qrStatus = .downloading(sender: info.device.name, description: desc)
            }
            FeedbackManager.shared.vibrateClick()
        } else {
            if model.qrTransferID == id {
                model.qrTransferID = nil
                model.qrStatus = .idle
            }
            FeedbackManager.shared.vibrateTap()
        }
        NearbyConnectionManager.shared.submitUserConsent(transferID: id, accept: accept)
    }

    func obtainUserConsent(for transfer: TransferMetadata, from device: RemoteDeviceInfo) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.model.incoming.isEmpty { self.model.clearCompletedTransfer() }
            if !self.model.waitingForQR { self.model.qrStatus = .idle }
            self.model.incoming[transfer.id] = TransferInfo(device: device, transfer: transfer)
            self.model.beginIncomingOperation(TransferInfo(device: device, transfer: transfer))
            self.model.tab = .receive
            let scannedTransfer = self.model.waitingForQR && device.id?.hasPrefix("qr:") == true
            if scannedTransfer {
                self.model.qrTransferID = transfer.id
                self.model.stopQRReceive()
                // QR proof authenticates this session, but is not a reusable
                // trusted identity. Show the same approval card as other peers.
                self.model.qrStatus = .idle
            }

            FeedbackManager.shared.playIncoming()
            FeedbackManager.shared.vibrateTap()

            // Automatically open UI so incoming transfer is immediately visible
            self.showPopover()
        }
    }

    func incomingTransfer(id: String, didFinishWith error: Error?) {
        DispatchQueue.main.async {
            // Discovery probes and canceled requests are not user transfers.
            guard let info = self.model.incoming[id] else { return }
            self.model.finishIncomingOperation(id, outcome: error == nil ? .completed : .failed, error: error)
            let fileURL = info.transfer.files.first?.destinationURL
                .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
            let fileName: String
            if let text = info.transfer.textDescription {
                fileName = text
            } else if let first = info.transfer.files.first {
                fileName = info.transfer.files.count > 1 ? "\(first.name) (+\(info.transfer.files.count - 1))" : first.name
            } else {
                fileName = "File"
            }

            if error == nil {
                self.model.lastFailedIncoming = nil
                let receivedURLs = info.transfer.files.compactMap(\.destinationURL)
                self.model.recordIncoming(info: info, fileURLs: receivedURLs)
                FeedbackManager.shared.playSuccess()
                FeedbackManager.shared.vibrateSuccess()

                self.model.lastCompletedTransfer = CompletedTransferInfo(
                    id: id,
                    fileName: fileName,
                    fileCount: info.transfer.files.count,
                    fileURL: fileURL,
                    destinationPath: self.model.downloadDirectoryDisplayPath
                )
                self.model.lastTransferError = nil

                TransferNotificationManager.post(
                    title: "Transfer complete",
                    body: "Received \(fileName) from \(info.device.name).",
                    action: TransferNotificationManager.showDownloadsAction
                )

                if self.model.qrTransferID == id {
                    self.model.qrStatus = .completed(filename: fileName, count: info.transfer.files.count)
                }
            } else if let error {
                self.model.lastFailedIncoming = info
                NearbyLogger.log("[Nearby Drop] Inbound transfer failed")
                FeedbackManager.shared.playError()
                FeedbackManager.shared.vibrateTap()

                self.model.lastCompletedTransfer = nil
                self.model.lastTransferError = TransferModel.errorMessage(error)

                TransferNotificationManager.post(
                    title: "Transfer failed",
                    body: TransferModel.errorMessage(error),
                    action: TransferNotificationManager.openAppAction
                )

                if self.model.qrTransferID == id {
                    self.model.qrStatus = .failed(error: TransferModel.errorMessage(error))
                }
            }
            IncomingConsentPresentationState.finish(
                transferID: id,
                incoming: &self.model.incoming,
                progress: &self.model.incomingProgress,
                acceptedIDs: &self.model.accepted
            )
            self.model.receiveMessage = error.map(TransferModel.errorMessage) ?? "Saved to \(self.model.downloadDirectoryDisplayPath)"
        }
    }

    func incomingTransferProgress(id: String, bytesTransferred: Int64, totalBytes: Int64) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.model.updateIncomingProgress(id: id, bytesTransferred: bytesTransferred, totalBytes: totalBytes)
        }
    }

    func advertisementStateDidChange(_ state: NearbyConnectionManager.AdvertisementState) {
        DispatchQueue.main.async { self.model.setAdvertisementState(state) }
    }

#if DEBUG
    private func showDesignPreview() {
        ThemeManager.shared.currentTheme = .viceNights
        let fixture = TransferModel.makePreviewFixture(tab: .send, state: .sendRecipients)
        let settings = SettingsWindowController(model: fixture)
        designPreviewSettings = settings
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: NearbyWindowMetrics.menuPopoverWidth, height: MenuView.preferredHeight(for: fixture)),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Nearby Drop Upgrade — Preview Data"
        window.contentView = NSHostingView(rootView: MenuView(model: fixture, send: {}, scan: {}, settings: { settings.show() }))
        window.center(); window.makeKeyAndOrderFront(nil)
        designPreviewWindow = window
        NSApp.setActivationPolicy(.regular); NSApp.activate(ignoringOtherApps: true)
    }

    func generateWebsiteScreenshots(to outputDirectory: URL) {
        if CommandLine.arguments.contains("--vice-nights") {
            ThemeManager.shared.screenshotTheme = .viceNights
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
        if CommandLine.arguments.contains("--all-themes") {
            for appearance in AppTheme.allCases {
                ThemeManager.shared.screenshotTheme = appearance
                appearance.apply()
                renderWebsiteScreenshots(to: outputDirectory.appendingPathComponent(appearance.rawValue))
            }
        } else {
            renderWebsiteScreenshots(to: outputDirectory)
        }
    }

    private func renderWebsiteScreenshots(to outputDirectory: URL) {
        let tabs: [(TransferModel.Tab, TransferModel.PreviewState, String)] = [
            (.send, .sendReady, "send.jpg"),
            (.receive, .receiveReady, "receive.jpg"),
            (.history, .historyEmpty, "transfers.jpg"),
            (.usb, .usbEmpty, "usb.jpg"),
            (.send, .empty, "send-empty.jpg"), (.send, .sendSearching, "send-searching.jpg"),
            (.send, .sendRecipients, "recipients.jpg"), (.send, .sendQR, "send-qr.jpg"),
            (.send, .sendProgress, "send-progress.jpg"), (.send, .sendFailure, "send-failure.jpg"),
            (.receive, .receivePaused, "receive-paused.jpg"), (.receive, .receiveConsent, "approval.jpg"),
            (.receive, .receiveProgress, "receive-progress.jpg"), (.receive, .receiveComplete, "success.jpg"),
            (.receive, .receiveFailure, "receive-failure.jpg"), (.receive, .cameraDenied, "camera-denied.jpg"),
            (.history, .historyRecent, "history.jpg"), (.usb, .usbBrowse, "usb-browser.jpg"),
            (.usb, .usbProgress, "usb-progress.jpg"), (.usb, .usbComplete, "usb-success.jpg"), (.usb, .usbFailure, "usb-failure.jpg")
        ]
        
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        
        var scenes: [(AnyView, CGSize, String)] = []
        for (tab, state, filename) in tabs {
            let fixture = TransferModel.makePreviewFixture(tab: tab, state: state)
            let view = MenuView(
                model: fixture,
                send: {},
                scan: {},
                settings: {},
                guide: {},
                privacy: {}
            )
            
            scenes.append((AnyView(view), CGSize(width: NearbyWindowMetrics.menuPopoverWidth,
                                                height: MenuView.preferredHeight(for: fixture)), filename))
        }
        let settingsModel = TransferModel.makePreviewFixture(tab: .receive, state: .receiveReady)
        scenes.append((AnyView(AppearanceSettingsPane().nearbyThemedWindow(usesContainerBackground: false)),
                       SettingsTab.appearance.preferredSize, "appearance.jpg"))

        for step in 0..<7 {
            scenes.append((AnyView(OnboardingView(onFinish: {}, previewStep: step)), NearbyWindowMetrics.onboardingContentSize, "onboarding-\(step + 1).jpg"))
        }
        scenes.append((AnyView(ConnectionDoctorView(model: settingsModel)), CGSize(width: 560, height: 590), "doctor.jpg"))
        scenes.append((AnyView(ConnectionDoctorView(model: settingsModel)), CGSize(width: 440, height: 360), "doctor-compact.jpg"))
        scenes.append((AnyView(ConnectionDoctorView(model: settingsModel)), CGSize(width: 720, height: 700), "doctor-expanded.jpg"))
        scenes.append((AnyView(TextSharingView(onShare: { _,_ in })), CGSize(width: 460, height: 400), "text-share.jpg"))
        scenes.append((AnyView(TextSharingView(onShare: { _,_ in }, embedded: true, onClose: {}).frame(width: NearbyWindowMetrics.menuPopoverWidth, height: 304)), CGSize(width: NearbyWindowMetrics.menuPopoverWidth, height: 304), "popover-text.jpg"))
        scenes.append((AnyView(ScreenshotSharingView(onShare: { _ in })), CGSize(width: 460, height: 280), "screenshot-share.jpg"))
        scenes.append((AnyView(ScreenshotSharingView(onShare: { _ in }, embedded: true, onClose: {}).frame(width: NearbyWindowMetrics.menuPopoverWidth, height: 334)), CGSize(width: NearbyWindowMetrics.menuPopoverWidth, height: 334), "popover-screenshot.jpg"))
        let doctorPausedModel = TransferModel.makePreviewFixture(tab: .receive, state: .receivePaused)
        scenes.append((AnyView(ConnectionDoctorView(model: doctorPausedModel, embedded: true, onClose: {}, onSelectQR: {}, onSelectUSB: {}).frame(width: NearbyWindowMetrics.menuPopoverWidth, height: 394)), CGSize(width: NearbyWindowMetrics.menuPopoverWidth, height: 394), "popover-doctor.jpg"))

        let previewLibrary = WorkspaceLibrary(directory: FileManager.default.temporaryDirectory.appendingPathComponent("NearbyDrop-Preview-" + UUID().uuidString))
        for section in WorkspaceSection.allCases {
            let fixture = TransferModel.makePreviewFixture(tab: .send, state: section == .transfers ? .sendFailure : .empty)
            let state = SharingWorkspaceState(); state.section = section
            let view = SharingWorkspaceView(model: fixture, state: state, usb: fixture.usb, library: previewLibrary)
            let slug = section.id.lowercased().replacingOccurrences(of: " ", with: "-")
            scenes.append((AnyView(view), CGSize(width: 840, height: 560), "workspace-\(slug).jpg"))
            scenes.append((AnyView(view), CGSize(width: 680, height: 460), "workspace-\(slug)-compact.jpg"))
        }

        for (view, size, filename) in scenes {
            let width = size.width
            let height = size.height
            let surfaceBackground = ThemeManager.shared.palette?.background ?? Color(nsColor: .windowBackgroundColor)
            let resolvedScheme = ThemeManager.shared.resolvedTheme.colorScheme
            let isSystemDark = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
            let effectiveScheme: ColorScheme = resolvedScheme ?? (isSystemDark ? .dark : .light)
            let targetAppearance = NSAppearance(named: effectiveScheme == .dark ? .darkAqua : .aqua)
            let hostingView = NSHostingView(
                rootView: view
                    .frame(width: width, height: height)
                    .environment(\.colorScheme, effectiveScheme)
                    .preferredColorScheme(effectiveScheme)
                    .background(surfaceBackground)
            )
            hostingView.frame = NSRect(x: 0, y: 0, width: width, height: height)

            final class PreviewRenderWindow: NSWindow {
                override var canBecomeKey: Bool { true }
                override var canBecomeMain: Bool { true }
            }
            let window = PreviewRenderWindow(
                contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.appearance = targetAppearance
            window.isOpaque = true
            window.backgroundColor = .windowBackgroundColor
            window.contentView = hostingView
            window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
            window.makeKeyAndOrderFront(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            window.layoutIfNeeded()
            hostingView.layoutSubtreeIfNeeded()
            
            let scale: CGFloat = 2.0
            let pixelWidth = Int(width * scale)
            let pixelHeight = Int(height * scale)
            
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pixelWidth,
                pixelsHigh: pixelHeight,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else { continue }
            
            rep.size = NSSize(width: width, height: height)
            
            hostingView.cacheDisplay(in: hostingView.bounds, to: rep)
            window.orderOut(nil)

            if let jpegData = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.92]) {
                let fileURL = outputDirectory.appendingPathComponent(filename)
                try? jpegData.write(to: fileURL)
                print("Generated website screenshot: \(fileURL.path) (\(pixelWidth)x\(pixelHeight))")
            }
        }
    }
#endif
}

struct TransferInfo { let device: RemoteDeviceInfo; let transfer: TransferMetadata }

struct MenuView: View {
    private enum PopoverInlineTool {
        case text
        case screenshot
        case doctor
    }

    @ObservedObject var model: TransferModel
    let send: () -> Void
    let scan: () -> Void
    var settings: (() -> Void)? = nil
    var guide: (() -> Void)? = nil
    var privacy: (() -> Void)? = nil
    @ObservedObject private var theme = ThemeManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDragging = false
    @State private var inlineTool: PopoverInlineTool? = nil
    @State private var showingClearHistoryConfirmation = false
    @ObservedObject private var favorites = FavoriteRecipients.shared

    static func preferredHeight(for model: TransferModel) -> CGFloat {
        let chrome: CGFloat = 136
        let content: CGFloat
        if model.scanning {
            content = 324
        } else {
            switch model.tab {
            case .send:
                if model.sending {
                    let stagedRows = CGFloat(min(model.urls.count, 4)) * 46
                    content = min(stagedRows + 286, 440)
                } else if model.outgoingPhase == .failed || model.error != nil {
                    content = 380
                } else if model.showingQR {
                    content = 330
                } else if model.urls.isEmpty {
                    content = model.selectionNotice == nil ? 248 : 280
                } else if model.choosingRecipient {
                    if model.devices.isEmpty {
                        content = 264
                    } else {
                        let listRows = min(CGFloat(model.devices.count) * 52 + 12, 220)
                        content = listRows + 114
                    }
                } else {
                    let stagedRows = CGFloat(min(model.urls.count, 4)) * 46
                    content = min(stagedRows + 204, 396)
                }
            case .receive:
                if model.qrStatus != .idle {
                    content = 320
                } else if !model.incoming.isEmpty {
                    content = min(CGFloat(model.incoming.count) * 260 + 50, 390)
                } else if model.lastTransferError != nil {
                    content = 380
                } else if model.lastCompletedTransfer != nil {
                    content = 310
                } else if model.receivingPaused {
                    content = 248
                } else {
                    content = 268
                }
            case .history:
                content = model.history.isEmpty ? 236 : 374
            case .usb:
                if model.usb.transferring || model.usb.lastDownloadedURL != nil || model.usb.error != nil {
                    content = 420
                } else if model.usb.deviceName.isEmpty {
                    content = 252
                } else {
                    content = 434
                }
            }
        }
        return chrome + content
    }

    private var preferredHeight: CGFloat {
        switch inlineTool {
        case .text: return 440
        case .screenshot: return 470
        case .doctor: return 530
        case nil: return Self.preferredHeight(for: model)
        }
    }

    private var primaryTint: Color {
        theme.isCustom ? theme.buttonFill : theme.presentationAccent
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image("BrandLogo")
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 32, height: 32)
                    .clipShape(.rect(cornerRadius: 8))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Nearby Drop")
                        .font(.headline)
                    Text(model.deviceName)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(model.deviceName)
                }

                Spacer(minLength: 8)

                HStack(spacing: 5) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 7, height: 7)
                    Text(statusLabel)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            .padding(.horizontal, NearbyWindowMetrics.popoverPadding)
            .padding(.top, 14)
            .padding(.bottom, 10)
            .background {
                if theme.isCustom { NearbyThemeArtwork(appearance: theme.resolvedTheme) }
            }

            Picker("View", selection: $model.tab) {
                ForEach(TransferModel.Tab.allCases, id: \.self) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .tint(primaryTint)
            .labelsHidden()
            .padding(.horizontal, NearbyWindowMetrics.popoverPadding)
            .padding(.bottom, 12)

            Divider()

            Group {
                if let inlineTool {
                    switch inlineTool {
                    case .text:
                        TextSharingView(
                            onShare: { text, isLink in
                                try model.stageSharedContent(ExplicitShareContent.data(text, isLink: isLink), name: isLink ? "Shared link.txt" : "Shared text.txt")
                            },
                            embedded: true,
                            onClose: { self.inlineTool = nil }
                        )
                    case .screenshot:
                        ScreenshotSharingView(
                            onShare: { data in
                                try model.stageSharedContent(data, name: "Screenshot.png")
                            },
                            embedded: true,
                            onClose: { self.inlineTool = nil }
                        )
                    case .doctor:
                        ConnectionDoctorView(
                            model: model,
                            embedded: true,
                            onClose: { self.inlineTool = nil },
                            onSelectQR: {
                                self.inlineTool = nil
                                model.tab = .receive
                                model.scanning = true
                            },
                            onSelectUSB: {
                                self.inlineTool = nil
                                model.tab = .usb
                            }
                        )
                    }
                } else if model.scanning {
#if DEBUG
                    QRScannerView(
                        onCode: model.scan,
                        onCancel: { model.scanning = false },
                        previewState: model.previewScannerState
                    )
#else
                    QRScannerView(
                        onCode: model.scan,
                        onCancel: { model.scanning = false }
                    )
#endif
                } else {
                    switch model.tab {
                    case .send: sendView
                    case .receive: receiveView
                    case .history: historyView
                    case .usb:
                        USBView(
                            usb: model.usb,
                            files: model.urls,
                            chooseFiles: model.chooseFiles,
                            horizontalPadding: NearbyWindowMetrics.popoverPadding,
                            topPadding: NearbyWindowMetrics.popoverPadding,
                            bottomPadding: NearbyWindowMetrics.popoverPadding
                        )
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: model.tab)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: model.scanning)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: inlineTool)
            .transaction { if reduceMotion { $0.animation = nil } }

            Divider()

            HStack(spacing: 10) {
                Button {
                    (NSApp.delegate as? AppDelegate)?.showWorkspace()
                } label: {
                    Label("Workspace", systemImage: "sidebar.left")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(action: TransferModel.openDownloads) {
                    Label("Downloads", systemImage: "folder")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Open Downloads: \(model.downloadDirectoryDisplayPath)")

                if let settings {
                    Button(action: settings) {
                        Label("Settings", systemImage: "gearshape")
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Settings…")
                }

                Spacer(minLength: 0)

                Menu {
                    Button("Projects…") { (NSApp.delegate as? AppDelegate)?.showWorkspace(.projects) }
                    Button("Transfer Recipes…") { (NSApp.delegate as? AppDelegate)?.showWorkspace(.recipes) }
                    Button("Announcements…") { (NSApp.delegate as? AppDelegate)?.showWorkspace(.announcements) }
                    Divider()
                    Button("Connection Doctor…") { inlineTool = .doctor }
                    Button("Export Diagnostic Report…") { (NSApp.delegate as? AppDelegate)?.openDiagnosticReport(nil) }
                    Button("Send Text or Link…") { inlineTool = .text }
                    Button("Screenshot to Device…") { inlineTool = .screenshot }
                    Divider()
                    Button("Change Download Location…") { model.chooseDownloadDirectory() }
                    Divider()
                    if let guide {
                        Button("Quick Start Guide…", action: guide)
                    }
                    if let privacy {
                        Button("Privacy & Security Policy…", action: privacy)
                    }
                    Button("Check for Updates…") {
                        (NSApp.delegate as? AppDelegate)?.openUpdates(nil)
                    }
                    Divider()
                    Button("About Nearby Drop") { (NSApp.delegate as? AppDelegate)?.openAbout(nil) }
                    Divider()
                    Button("Quit Nearby Drop") { NSApp.terminate(nil) }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("More Nearby Drop options")
            }
            .padding(.horizontal, NearbyWindowMetrics.popoverPadding)
            .padding(.vertical, 10)
        }
        .frame(width: NearbyWindowMetrics.menuPopoverWidth, height: preferredHeight)
        .nearbyThemedWindow(usesContainerBackground: false)
        .onChange(of: model.tab) { _, _ in
            inlineTool = nil
        }
        .onChange(of: model.scanning) { _, scanning in
            if scanning { inlineTool = nil }
        }
        .onChange(of: inlineTool != nil || showingClearHistoryConfirmation) { _, active in
            model.isShowingUtilitySheet = active
        }
        .alert("Clear Transfer History?", isPresented: $showingClearHistoryConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Clear History", role: .destructive) { model.clearHistory() }
        } message: {
            Text("This removes the transfer list from this Mac. Your files stay in place.")
        }
        .onDrop(of: [.fileURL], isTargeted: $isDragging) { providers in
            guard !model.sending, !model.usb.busy, !model.isShowingUtilitySheet else { return false }
            let group = DispatchGroup()
            var loadedURLs: [URL] = []
            let lock = NSLock()
            for provider in providers {
                group.enter()
                if provider.canLoadObject(ofClass: URL.self) {
                    _ = provider.loadObject(ofClass: URL.self) { url, _ in
                        if let url {
                            lock.lock(); loadedURLs.append(url); lock.unlock()
                        }
                        group.leave()
                    }
                } else {
                    provider.loadItem(forTypeIdentifier: "public.file-url", options: nil) { item, _ in
                        if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                            lock.lock(); loadedURLs.append(url); lock.unlock()
                        } else if let url = item as? URL {
                            lock.lock(); loadedURLs.append(url); lock.unlock()
                        }
                        group.leave()
                    }
                }
            }
            group.notify(queue: .main) {
                if !loadedURLs.isEmpty {
                    model.setFiles(loadedURLs)
                    model.tab = .send
                    FeedbackManager.shared.vibrateClick()
                }
            }
            return true
        }
        .overlay {
            if isDragging {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: preferredHeight) { _, height in
            (NSApp.delegate as? AppDelegate)?.resizePopover(to: height)
        }
    }

    // MARK: - Send View
    private var stagedFilesCard: some View {
        let files = Array(zip(model.urls, model.displayNames).enumerated()).prefix(4)
        return GroupBox {
            VStack(spacing: 0) {
                ForEach(Array(files), id: \.offset) { indexed in
                    let index = indexed.offset
                    let url = indexed.element.0
                    let name = indexed.element.1
                    HStack(spacing: 9) {
                        Image(nsImage: filePreviewIcon(for: url))
                            .resizable()
                            .scaledToFit()
                            .frame(width: 24, height: 24)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name)
                                .font(.callout.weight(.medium))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(fileSubtitle(for: index, url: url))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Button {
                            model.setFiles(model.urls.enumerated().filter { $0.offset != index }.map(\.element))
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .help("Remove \(name)")
                        .accessibilityLabel("Remove \(name)")
                    }
                    .padding(.vertical, 5)
                    if index < files.count - 1 { Divider() }
                }
                if model.urls.count > 4 {
                    Divider()
                    Text("and \(model.urls.count - 4) more files")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 6)
                }
            }
            .padding(4)
        }
    }

    private func filePreviewIcon(for url: URL) -> NSImage {
        if FileManager.default.fileExists(atPath: url.path) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        if !url.pathExtension.isEmpty, let type = UTType(filenameExtension: url.pathExtension) {
            return NSWorkspace.shared.icon(for: type)
        }
        return NSWorkspace.shared.icon(for: .data)
    }

    private func fileSubtitle(for index: Int, url: URL) -> String {
        if model.selectedFileSizes.indices.contains(index) {
            return TransferModel.formatBytes(model.selectedFileSizes[index])
        }
        return "File"
    }

    private var sendView: some View {
        Group {
            if model.sending {
                CenteredScrollView(alignment: .top, padding: NearbyWindowMetrics.popoverPadding) {
                    outgoingProgressView
                }
            } else if model.outgoingPhase == .failed || model.error != nil {
                CenteredScrollView(alignment: .top, padding: NearbyWindowMetrics.popoverPadding) {
                    outgoingFailureView
                }
            } else if model.showingQR {
                CenteredScrollView(alignment: .center, padding: NearbyWindowMetrics.popoverPadding) {
                    pairingQRView
                }
            } else if model.urls.isEmpty {
                sendLandingView
                    .padding(NearbyWindowMetrics.popoverPadding)
            } else if model.choosingRecipient {
                recipientPickerView
                    .padding(NearbyWindowMetrics.popoverPadding)
            } else {
                CenteredScrollView(alignment: .top, padding: NearbyWindowMetrics.popoverPadding) {
                    readyToSendView
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: model.urls.isEmpty)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: model.sending)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: model.showingQR)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: model.choosingRecipient)
    }

    private var sendLandingView: some View {
        VStack(alignment: .leading, spacing: 12) {
            GroupBox {
                ContentUnavailableView {
                    Label("Send Files", systemImage: "arrow.up.doc")
                } actions: {
                    Button(action: model.chooseFiles) {
                        Label("Choose Files…", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(primaryTint)
                    .controlSize(.large)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 8) {
                Button {
                    inlineTool = .text
                } label: {
                    Label("Text or Link…", systemImage: "text.quote")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .labelStyle(.titleAndIcon)

                Button {
                    inlineTool = .screenshot
                } label: {
                    Label("Screenshot…", systemImage: "camera.viewfinder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .labelStyle(.titleAndIcon)
            }

            if let notice = model.selectionNotice {
                Label(notice, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var readyToSendView: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Ready to Send")
                    .font(.title3.weight(.semibold))
                Text("\(model.urls.count) files · \(TransferModel.formatBytes(model.totalBytes))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            stagedFilesCard

            HStack {
                Button(action: model.addFiles) {
                    Label("Add Files…", systemImage: "plus")
                }
                .buttonStyle(.bordered)
                Spacer()
                Button("Change Files…", action: model.chooseFiles)
                    .buttonStyle(.bordered)
            }

            Spacer(minLength: 0)

            Button {
                model.choosingRecipient = true
                model.startSendingDiscovery()
            } label: {
                Text("Choose Receiver")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(primaryTint)
            .controlSize(.large)
        }
    }

    private var recipientPickerView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Choose a Receiver")
                    .font(.title3.weight(.semibold))
                Spacer()
                if !model.devices.isEmpty {
                    Button {
                        model.stopSendingDiscovery()
                        model.startSendingDiscovery()
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Refresh nearby devices")
                }
            }

            let offlineFavorites = favorites.items.filter { hint in
                !model.devices.contains { hint.matches(name: $0.name, category: FavoriteRecipients.category($0)) }
            }
            if !offlineFavorites.isEmpty {
                GroupBox {
                    VStack(spacing: 4) {
                        ForEach(Array(offlineFavorites.prefix(3))) { hint in
                            HStack {
                                Label(hint.name, systemImage: "star")
                                    .lineLimit(1)
                                Spacer()
                                Text("Not nearby")
                                    .foregroundStyle(.secondary)
                                Button { favorites.remove(hint.id) } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Remove \(hint.name) from favorites")
                            }
                            .font(.caption)
                        }
                    }
                }
            }

            if model.devices.isEmpty {
                ContentUnavailableView {
                    VStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.regular)
                        Text("Looking Nearby…")
                    }
                } actions: {
                    Button("Fix Connection…") {
                        inlineTool = .doctor
                    }
                    .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                HStack(spacing: 8) {
                    Button(role: .cancel) {
                        model.stopSendingDiscovery()
                        model.choosingRecipient = false
                    } label: {
                        Text("Cancel")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)

                    Button(action: model.showQR) {
                        Label("Pairing QR…", systemImage: "qrcode")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
            } else {
                let sortedDevices = model.devices.sorted { a, b in
                    if favorites.contains(a) != favorites.contains(b) { return favorites.contains(a) }
                    return a.name.localizedStandardCompare(b.name) == .orderedAscending
                }
                GroupBox {
                    let deviceRows = VStack(spacing: 0) {
                        ForEach(Array(sortedDevices.enumerated()), id: \.element.id) { index, device in
                            HStack(spacing: 10) {
                                Button {
                                    model.send(to: device)
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: device.type == .computer ? "laptopcomputer" : device.type == .tablet ? "ipad" : "iphone")
                                            .font(.title3)
                                            .foregroundStyle(theme.presentationAccent)
                                            .frame(width: 28)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(device.name)
                                                .font(.body.weight(.medium))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Text(FavoriteRecipients.category(device))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button { favorites.toggle(device) } label: {
                                    Image(systemName: favorites.contains(device) ? "star.fill" : "star")
                                        .foregroundStyle(favorites.contains(device) ? .yellow : .secondary)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(favorites.contains(device) ? "Remove \(device.name) from favorites" : "Favorite \(device.name)")
                            }
                            .padding(.vertical, 6)
                            if index < sortedDevices.count - 1 { Divider() }
                        }
                    }
                    .padding(4)

                    if sortedDevices.count > 4 {
                        ScrollView(showsIndicators: false) {
                            deviceRows
                        }
                        .frame(height: 216)
                    } else {
                        deviceRows
                    }
                }
                Spacer(minLength: 0)

                HStack(spacing: 8) {
                    Button(role: .cancel) {
                        model.stopSendingDiscovery()
                        model.choosingRecipient = false
                    } label: {
                        Text("Back")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)

                    Button(action: model.showQR) {
                        Label("Create Pairing QR", systemImage: "qrcode")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var pairingQRView: some View {
        VStack(spacing: 12) {
            Text("Pair with a QR Code")
                .font(.title3.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            if let image = model.qrImage {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 152, height: 152)
                    .padding(12)
                    .background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                Image(systemName: "qrcode")
                    .font(.system(size: 100, weight: .light))
                    .foregroundStyle(.secondary)
            }
            Text(model.qrTransferStatus)
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Button(role: .cancel, action: model.dismissQR) {
                Text("Cancel Pairing")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        }
    }

    private var outgoingProgressView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Sending to \(model.recipient)")
                .font(.title3.weight(.semibold))
            stagedFilesCard
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("\(Int(model.progress * 100))%")
                            .font(.callout.weight(.semibold))
                            .monospacedDigit()
                        Spacer()
                        Text("\(TransferModel.formatBytes(Int64(Double(model.totalBytes) * model.progress))) of \(TransferModel.formatBytes(model.totalBytes))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    ProgressView(value: model.progress)
                        .progressViewStyle(.linear)
                        .tint(theme.presentationAccent)
                    let details = [model.transferSpeed, model.timeRemaining].filter { !$0.isEmpty }.joined(separator: " · ")
                    if !details.isEmpty {
                        Text(details)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    if !model.sendMessage.isEmpty {
                        Text(model.sendMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 0)
            Button(role: .cancel, action: model.cancelSend) {
                Text("Cancel Transfer")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        }
    }

    private var outgoingFailureView: some View {
        VStack(alignment: .leading, spacing: 12) {
            GroupBox {
                HStack(spacing: 12) {
                    Image(systemName: model.recoveryAdvice.symbol)
                        .font(.title2)
                        .foregroundStyle(theme.errorColor)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.recoveryAdvice.title).font(.headline)
                        Text(model.recoveryAdvice.detail)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            stagedFilesCard

            if let error = model.error {
                DisclosureGroup("Technical Details") {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            if model.recoveryAdvice.reviewFiles {
                Button(action: model.reviewFailedSelection) {
                    Text("Refresh and Review Files")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(primaryTint)
                .controlSize(.large)
            }

            Spacer(minLength: 0)

            HStack(spacing: 8) {
                Button {
                    model.error = nil
                    model.choosingRecipient = true
                    model.startSendingDiscovery()
                } label: {
                    Text("Choose Another Device")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

                Button(action: model.retryFailedOutgoing) {
                    Text("Retry")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(primaryTint)
                .controlSize(.large)
                .disabled(!model.canRetryFailedOutgoing || !model.retryPeerIsNearby)
            }
        }
    }

    // MARK: - Receive View
    private var receiveView: some View {
        VStack(spacing: 10) {
            if let project = model.activeProject {
                Label("Project: \(project.name)", systemImage: "folder.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help("Approved incoming files are saved to \(model.downloadDirectoryDisplayPath)")
            }

            let hasTransfer = !model.incoming.isEmpty || model.lastCompletedTransfer != nil || model.lastTransferError != nil
            if !hasTransfer && model.qrStatus == .idle && !model.receivingPaused {
                GroupBox {
                    LabeledContent {
                        Button("Pause") { model.setReceivingPaused(true) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    } label: {
                        Label("Receiving is On", systemImage: "dot.radiowaves.left.and.right")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(theme.presentationAccent)
                    }
                    .frame(maxWidth: .infinity)
                }
            }

            Group {
                if model.qrStatus != .idle {
                    qrReceiveStatusView
                } else if !model.incoming.isEmpty {
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 10) {
                            ForEach(model.incoming.keys.sorted(), id: \.self) { id in
                                if let item = model.incoming[id] {
                                    if model.accepted.contains(id) {
                                        IncomingTransferReceivingCard(id: id, item: item, model: model)
                                    } else {
                                        incomingApprovalCard(id: id, item: item)
                                    }
                                }
                            }
                        }
                    }
                } else if let completed = model.lastCompletedTransfer {
                    TransferCompletionCard(completed: completed, model: model)
                } else if let error = model.lastTransferError {
                    TransferErrorCard(error: error, model: model)
                } else if model.receivingPaused {
                    pausedReceiveView
                } else {
                    readyReceiveView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(NearbyWindowMetrics.popoverPadding)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.receivingPaused)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.lastCompletedTransfer == nil)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.incoming.isEmpty)
    }

    private var readyReceiveView: some View {
        ContentUnavailableView {
            Label("Ready to Receive", systemImage: "arrow.down.circle")
        } actions: {
            Button(action: scan) {
                Label("Scan Pairing QR…", systemImage: "qrcode.viewfinder")
            }
            .buttonStyle(.borderedProminent)
            .tint(primaryTint)
            .controlSize(.large)
            .disabled(model.receivingPaused)

            Button("Fix Connection…") {
                inlineTool = .doctor
            }
            .buttonStyle(.borderless)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var pausedReceiveView: some View {
        ContentUnavailableView {
            Label("Receiving Is Paused", systemImage: "pause.circle")
        } actions: {
            Button("Resume Receiving") {
                model.setReceivingPaused(false)
            }
            .buttonStyle(.borderedProminent)
            .tint(primaryTint)
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func incomingApprovalCard(id: String, item: TransferInfo) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(item.device.name) wants to share")
                        .font(.headline)
                        .lineLimit(1)
                    Text(item.device.type == .computer ? "Windows" : "Android")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if !item.transfer.files.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(item.transfer.files.prefix(3).enumerated()), id: \.offset) { index, file in
                            HStack(spacing: 8) {
                                Image(systemName: fileIconInfo(for: file.name, isFolder: false).icon)
                                    .foregroundStyle(theme.presentationAccent)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(file.name)
                                        .font(.callout.weight(.medium))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text(TransferModel.formatBytes(file.size))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                                Spacer(minLength: 4)
                            }
                            .padding(.vertical, 4)
                            if index < min(item.transfer.files.count, 3) - 1 { Divider() }
                        }
                        if item.transfer.files.count > 3 {
                            Divider()
                            Text("and \(item.transfer.files.count - 3) more files")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, 4)
                        }
                    }
                } else if let description = item.transfer.textDescription {
                    Text(description)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let pin = item.transfer.pinCode {
                    GroupBox {
                        LabeledContent("Verification PIN") {
                            HStack(spacing: 6) {
                                Text(pin)
                                    .font(.headline.monospaced())
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(theme.presentationAccent)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                }

                Label("Save to \(model.downloadDirectoryDisplayPath)", systemImage: "folder")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    Button(role: .cancel) {
                        model.onConsent?(id, false)
                    } label: {
                        Text("Decline")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)

                    Button {
                        model.onConsent?(id, true)
                    } label: {
                        Text(item.transfer.files.count == 1 ? "Accept File" : "Accept Files")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(primaryTint)
                    .controlSize(.large)
                }
            }
            .padding(4)
        }
    }

    @ViewBuilder
    private var qrReceiveStatusView: some View {
        CenteredScrollView(alignment: .center) {
            VStack(spacing: 12) {
                switch model.qrStatus {
                case .connecting(let sender):
                    Spacer(minLength: 0)
                    ProgressView()
                    Text("Connecting to \(sender ?? "nearby device")")
                        .font(.headline)
                    Spacer(minLength: 0)
                    Button(role: .cancel, action: model.resetQRTransfer) {
                        Text("Cancel")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                case .downloading(let sender, let description):
                    Spacer(minLength: 0)
                    Text("Receiving from \(sender)")
                        .font(.headline)
                    if let description {
                        Text(description)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    if let id = model.qrTransferID, let progress = model.incomingProgress[id], progress.total > 0 {
                        ProgressView(value: Double(progress.bytes) / Double(progress.total))
                            .tint(theme.presentationAccent)
                        Text("\(TransferModel.formatBytes(progress.bytes)) of \(TransferModel.formatBytes(progress.total))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    } else {
                        ProgressView().controlSize(.small)
                    }
                    Spacer(minLength: 0)
                    Button(role: .cancel, action: model.resetQRTransfer) {
                        Text("Cancel Transfer")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                case .completed(let filename, let count):
                    Spacer(minLength: 0)
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(theme.successColor)
                    Text("Transfer Complete")
                        .font(.title3.weight(.semibold))
                    Text(count == 1 ? "Received \(filename)" : "Received \(count) files")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Spacer(minLength: 0)
                    Button(action: TransferModel.openDownloads) {
                        Text("Show in Finder")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(primaryTint)
                    .controlSize(.large)
                    Button(action: model.resetQRTransfer) {
                        Text("Done")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                case .failed(let error):
                    Spacer(minLength: 0)
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 36))
                        .foregroundStyle(theme.errorColor)
                    Text("Couldn’t Save the File")
                        .font(.title3.weight(.semibold))
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Spacer(minLength: 0)
                    Button(action: TransferModel.openDownloads) {
                        Text("Open Downloads")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    Button(action: model.resetQRTransfer) {
                        Text("Done")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(primaryTint)
                    .controlSize(.large)
                case .idle:
                    EmptyView()
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var historyView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Recent Transfers")
                    .font(.headline)
                Spacer()
                if !model.history.isEmpty {
                    Button("Clear", role: .destructive) {
                        showingClearHistoryConfirmation = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            if model.history.isEmpty {
                ContentUnavailableView {
                    Label("No Transfers Yet", systemImage: "clock.arrow.circlepath")
                } actions: {
                    Button("Send Files…", action: send)
                        .buttonStyle(.borderedProminent)
                        .tint(primaryTint)
                        .controlSize(.large)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(showsIndicators: false) {
                    GroupBox {
                        VStack(spacing: 0) {
#if DEBUG
                            if model.previewState == .historyRecent {
                                historyDesignPreviewRows
                            } else {
                                historyCards
                            }
#else
                            historyCards
#endif
                        }
                        .padding(4)
                    }
                }
            }
        }
        .padding(NearbyWindowMetrics.popoverPadding)
    }

    private var historyCards: some View {
        ForEach(Array(model.history.enumerated()), id: \.element.id) { index, item in
            historyRow(
                icon: item.direction == .incoming ? "arrow.down.circle.fill" : "arrow.up.circle.fill",
                title: item.fileName,
                subtitle: "\(item.peerName) · \(item.direction.rawValue)",
                detail: "\(TransferModel.formatBytes(item.fileSize)) · \(TransferModel.formatDate(item.timestamp))",
                fileURL: item.fileURL
            )
            if index < model.history.count - 1 { Divider() }
        }
    }

    private func historyRow(
        icon: String,
        title: String,
        subtitle: String,
        detail: String,
        fileURL: URL?,
        isError: Bool = false
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(isError ? theme.errorColor : theme.presentationAccent)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if let url = fileURL, FileManager.default.fileExists(atPath: url.path) {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.borderless)
                .help("Show in Finder")
                .accessibilityLabel("Show \(title) in Finder")
            }
        }
        .padding(.vertical, 2)
    }

#if DEBUG
    @ViewBuilder
    private var historyDesignPreviewRows: some View {
        let rows: [(String, String, String, String, Bool)] = [
            ("arrow.down.circle.fill", "Trail photos.zip", "Alex’s Pixel 8 · Received", "84 MB · Today, 10:42 AM", false),
            ("arrow.up.circle.fill", "Coast weekend.zip + 1 file", "Alex’s Pixel 8 · Sent", "130.4 MB · Today, 10:38 AM", false),
            ("cable.connector", "IMG_2048.jpg + 1 file", "Alex’s Pixel 8 · USB · Downloaded", "9.6 MB · Today, 10:24 AM", false),
            ("exclamationmark.circle.fill", "Coast weekend.zip + 1 file", "Alex’s Pixel 8 · Failed", "130.4 MB · Yesterday, 4:12 PM", true)
        ]
        ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
            historyDesignPreviewRow(
                icon: row.0, title: row.1,
                subtitle: row.2, detail: row.3, isError: row.4
            )
            if index < rows.count - 1 { Divider() }
        }
    }

    private func historyDesignPreviewRow(
        icon: String,
        title: String,
        subtitle: String,
        detail: String,
        isError: Bool = false
    ) -> some View {
        historyRow(icon: icon, title: title, subtitle: subtitle, detail: detail, fileURL: nil, isError: isError)
    }
#endif

    private var statusLabel: String {
        switch model.advertisement {
        case .published: return "Available"
        case .failed: return "Unavailable"
        case .starting, .idle: return "Connecting"
        case .paused: return "Paused"
        }
    }

    private var statusColor: Color {
        switch model.advertisement {
        case .published: return theme.successColor
        case .failed: return theme.errorColor
        case .starting, .idle: return theme.signalColor
        case .paused: return .secondary
        }
    }
}

#if DEBUG
#Preview("Send · Choose files") {
    FigmaCanvasPreview { MenuView(model: TransferModel.makePreviewFixture(tab: .send, state: .empty), send: {}, scan: {}, settings: {}, guide: {}, privacy: {}) }
}
#Preview("Send · File preparation") {
    FigmaCanvasPreview { MenuView(model: TransferModel.makePreviewFixture(tab: .send, state: .sendReady), send: {}, scan: {}, settings: {}, guide: {}, privacy: {}) }
}
#Preview("Send · Discovery in progress") {
    FigmaCanvasPreview { MenuView(model: TransferModel.makePreviewFixture(tab: .send, state: .sendSearching), send: {}, scan: {}, settings: {}, guide: {}, privacy: {}) }
}
#Preview("Send · Nearby receivers") {
    FigmaCanvasPreview { MenuView(model: TransferModel.makePreviewFixture(tab: .send, state: .sendRecipients), send: {}, scan: {}, settings: {}, guide: {}, privacy: {}) }
}
#Preview("Send · Pairing QR") {
    FigmaCanvasPreview { MenuView(model: TransferModel.makePreviewFixture(tab: .send, state: .sendQR), send: {}, scan: {}, settings: {}, guide: {}, privacy: {}) }
}
#Preview("Send · Transfer in progress") {
    FigmaCanvasPreview { MenuView(model: TransferModel.makePreviewFixture(tab: .send, state: .sendProgress), send: {}, scan: {}, settings: {}, guide: {}, privacy: {}) }
}
#Preview("Send · Transfer failed") {
    FigmaCanvasPreview { MenuView(model: TransferModel.makePreviewFixture(tab: .send, state: .sendFailure), send: {}, scan: {}, settings: {}, guide: {}, privacy: {}) }
}
#Preview("Receive · Ready") {
    FigmaCanvasPreview { MenuView(model: TransferModel.makePreviewFixture(tab: .receive, state: .receiveReady), send: {}, scan: {}, settings: {}, guide: {}, privacy: {}) }
}
#Preview("Receive · Paused") {
    FigmaCanvasPreview { MenuView(model: TransferModel.makePreviewFixture(tab: .receive, state: .receivePaused), send: {}, scan: {}, settings: {}, guide: {}, privacy: {}) }
}
#Preview("Receive · Incoming approval") {
    FigmaCanvasPreview { MenuView(model: TransferModel.makePreviewFixture(tab: .receive, state: .receiveConsent), send: {}, scan: {}, settings: {}, guide: {}, privacy: {}) }
}
#Preview("Receive · Transfer in progress") {
    FigmaCanvasPreview { MenuView(model: TransferModel.makePreviewFixture(tab: .receive, state: .receiveProgress), send: {}, scan: {}, settings: {}, guide: {}, privacy: {}) }
}
#Preview("Receive · Saved to Downloads") {
    FigmaCanvasPreview { MenuView(model: TransferModel.makePreviewFixture(tab: .receive, state: .receiveComplete), send: {}, scan: {}, settings: {}, guide: {}, privacy: {}) }
}
#Preview("Receive · Transfer error") {
    FigmaCanvasPreview { MenuView(model: TransferModel.makePreviewFixture(tab: .receive, state: .receiveFailure), send: {}, scan: {}, settings: {}, guide: {}, privacy: {}) }
}
#Preview("QR · Camera scanner") {
    FigmaCanvasPreview { MenuView(model: TransferModel.makePreviewFixture(tab: .receive, state: .camera), send: {}, scan: {}, settings: {}, guide: {}, privacy: {}) }
}
#Preview("QR · Camera permission denied") {
    FigmaCanvasPreview { MenuView(model: TransferModel.makePreviewFixture(tab: .receive, state: .cameraDenied), send: {}, scan: {}, settings: {}, guide: {}, privacy: {}) }
}
#Preview("Transfers · Recent activity") {
    FigmaCanvasPreview { MenuView(model: TransferModel.makePreviewFixture(tab: .history, state: .historyRecent), send: {}, scan: {}, settings: {}, guide: {}, privacy: {}) }
}
#Preview("Transfers · Empty history") {
    FigmaCanvasPreview { MenuView(model: TransferModel.makePreviewFixture(tab: .history, state: .historyEmpty), send: {}, scan: {}, settings: {}, guide: {}, privacy: {}) }
}
#Preview("USB · Discovering devices") {
    FigmaCanvasPreview { MenuView(model: TransferModel.makePreviewFixture(tab: .usb, state: .usbSearching), send: {}, scan: {}, settings: {}, guide: {}, privacy: {}) }
}
#Preview("USB · No device connected") {
    FigmaCanvasPreview { MenuView(model: TransferModel.makePreviewFixture(tab: .usb, state: .usbEmpty), send: {}, scan: {}, settings: {}, guide: {}, privacy: {}) }
}
#Preview("USB · Browse and select files") {
    FigmaCanvasPreview { MenuView(model: TransferModel.makePreviewFixture(tab: .usb, state: .usbBrowse), send: {}, scan: {}, settings: {}, guide: {}, privacy: {}) }
}
#Preview("USB · Download in progress") {
    FigmaCanvasPreview { MenuView(model: TransferModel.makePreviewFixture(tab: .usb, state: .usbProgress), send: {}, scan: {}, settings: {}, guide: {}, privacy: {}) }
}
#Preview("USB · Download complete") {
    FigmaCanvasPreview { MenuView(model: TransferModel.makePreviewFixture(tab: .usb, state: .usbComplete), send: {}, scan: {}, settings: {}, guide: {}, privacy: {}) }
}
#Preview("USB · Connection error") {
    FigmaCanvasPreview { MenuView(model: TransferModel.makePreviewFixture(tab: .usb, state: .usbFailure), send: {}, scan: {}, settings: {}, guide: {}, privacy: {}) }
}
#endif
