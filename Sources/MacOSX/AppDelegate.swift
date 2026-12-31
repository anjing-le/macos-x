import MacOSXCore
import AppKit
import OSLog

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate {
    private let updates = UpdateController()
    private let modules = ModuleCoordinator()
    private var client: ToolboxWindowController?
    private var about: AboutWindowController?
    private let termination = ApplicationTermination()
    private let lifecycle = Logger(subsystem: "cc.anjing.macos-x", category: "lifecycle")
    private var appUpdateItem: NSMenuItem?
    private var appUpdateIntent = UpdateMenuIntent()
    private lazy var menuBar = MenuBarController(
        onOpen: { [weak self] in self?.modules.dismissMenuBarDrawer(); self?.showClient() },
        onCheckUpdates: { [weak self] intent in self?.updates.activateUpdate(allowRestart: intent) },
        canCheckUpdates: { [weak self] in self?.updates.canCheckForUpdates ?? false },
        onQuit: { [weak self] in self?.quitApplication() }
    )

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        menuBar.onAbout = { [weak self] in self?.showAbout() }
        menuBar.start()
        modules.onFileActionsFeedbackChanged = { [weak self] in self?.menuBar.updateFileActions($0) }
        menuBar.onCancelFileActions = { [weak self] in self?.modules.cancelFileAction() }
        menuBar.onRevealFileActions = { [weak self] in self?.modules.revealFileActionResult() }
        modules.menuBarAnchor = { [weak self] in self?.menuBar.screenFrame }
        modules.repairMenuBarApple = { [weak self] in self?.menuBar.repairApple() ?? false }
        modules.onNearbyOpen = { [weak self] in self?.client?.window?.orderOut(nil) }
        modules.onNearbySettings = { [weak self] in
            self?.showClient(); self?.client?.showSettings(.nearbyTransfer)
        }
        modules.menuBarCoveredEvent = { [weak self] in self?.menuBar.handleClick($0, now: $0.timestamp) }
        menuBar.onHover = { [weak self] frame, inside in self?.modules.menuBarHover(frame, inside: inside) }
        menuBar.onSingleClick = { [weak self] in self?.modules.menuBarClick() }
        updates.onStatusChanged = { [weak self] status in
            self?.client?.setUpdateStatus(status); self?.menuBar.setUpdateStatus(status)
            self?.appUpdateIntent.receive(status); self?.refreshAppUpdateCommand()
        }
        updates.restartBlockReason = { [weak self] in self?.updateRestartBlockReason }
        updates.presentationWindow = { [weak self] in self?.client?.window }
        updates.start()
        prepareClient()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !termination.isPending else { lifecycle.notice("Reopen ignored while terminating"); return false }
        showClient()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) { menuBar.stop(); modules.stop() }

    private var updateRestartBlockReason: String? {
        if let identifier = Bundle.main.bundleIdentifier, !ApplicationInstance.otherProcesses(identifier: identifier).isEmpty {
            return AppLanguage.text("另一个 macos-x 仍在运行，请先退出重复实例再更新。")
        }
        return modules.updateRestartBlockReason
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        lifecycle.info("Quit requested pid=\(getpid()) pending=\(self.termination.isPending)")
        let start = ProcessInfo.processInfo.systemUptime
        return termination.request(sender, canBegin: { [self] in
            if updates.installationApproved, let reason = updateRestartBlockReason {
                updates.showBlockedRestart(reason); return false
            }
            return true
        }, prepare: { [self] reply in
            lifecycle.info("Quit updater cleanup begin")
            updates.prepareForApplicationQuit { [self] allowed in
                lifecycle.info("Quit updater cleanup end allowed=\(allowed)"); reply(allowed)
            }
        }, cleanup: modules.prepareToTerminate, didReply: { [self] allowed in
            lifecycle.info("Quit reply allowed=\(allowed) elapsed=\(ProcessInfo.processInfo.systemUptime - start)")
        })
    }

    private func prepareClient() {
        if client == nil {
            client = ToolboxWindowController(
                modules: modules,
                onCheckUpdates: { [weak self] in self?.updates.activateUpdate(allowRestart: true) },
                canCheckUpdates: { [weak self] in self?.updates.canCheckForUpdates ?? false }
            )
        }
    }

    private func showClient() {
        prepareClient()
        client?.setUpdateStatus(updates.status)
        client?.present()
    }

    private func buildMenu() {
        let menuBar = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "macos-x"); appMenu.delegate = self
        let about = NSMenuItem(title: AppLanguage.text("关于 macos-x"), action: #selector(showAbout), keyEquivalent: "")
        about.target = self; appMenu.addItem(about)
        appMenu.addItem(.separator())
        let update = NSMenuItem(title: AppLanguage.text("检查更新…"), action: #selector(checkUpdates), keyEquivalent: "")
        update.target = self; appUpdateItem = update
        appMenu.addItem(update)
        appMenu.addItem(.separator())
        let quit = NSMenuItem(title: AppLanguage.text("退出 macos-x"), action: #selector(quitApplication), keyEquivalent: "q")
        quit.target = self
        appMenu.addItem(quit)
        appItem.submenu = appMenu
        menuBar.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: AppLanguage.text("编辑"))
        for (title, selector, key) in [(AppLanguage.text("撤销"), "undo:", "z"), (AppLanguage.text("剪切"), "cut:", "x"),
            (AppLanguage.text("复制"), "copy:", "c"), (AppLanguage.text("粘贴"), "paste:", "v"), (AppLanguage.text("全选"), "selectAll:", "a")] {
            edit.addItem(NSMenuItem(title: title, action: Selector(selector), keyEquivalent: key))
        }
        let redo = NSMenuItem(title: AppLanguage.text("重做"), action: NSSelectorFromString("redo:"), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]; edit.insertItem(redo, at: 1)
        editItem.submenu = edit; menuBar.addItem(editItem)
        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: AppLanguage.text("窗口"))
        // Nil targets use AppKit's responder chain: operate on the active
        // window and respect panels that deliberately disallow closing.
        windowMenu.addItem(NSMenuItem(title: AppLanguage.text("关闭"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        windowItem.submenu = windowMenu; menuBar.addItem(windowItem)
        NSApp.windowsMenu = windowMenu
        NSApp.mainMenu = menuBar
    }

    @objc private func showAbout() {
        if about == nil { about = AboutWindowController() }
        about?.present()
    }

    @objc private func quitApplication() {
        // Do not enter AppKit's terminateLater nested loop from a main-dispatch
        // block: cleanup callbacks also need the main dispatch queue to run.
        RunLoop.main.perform(inModes: [.default, .modalPanel, .eventTracking]) { NSApp.terminate(nil) }
    }

    private func refreshAppUpdateCommand() {
        appUpdateItem?.title = appUpdateIntent.displayStatus.menuTitle
        appUpdateItem?.menu?.update()
    }
    func menuWillOpen(_ menu: NSMenu) { appUpdateIntent.beginTracking(); refreshAppUpdateCommand() }
    func menuDidClose(_ menu: NSMenu) { appUpdateIntent.endTracking(); refreshAppUpdateCommand() }
    @objc private func checkUpdates() { guard appUpdateIntent.canActivate else { return }; updates.activateUpdate(allowRestart: appUpdateIntent.allowsRestart) }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.action == #selector(checkUpdates) ? (appUpdateIntent.canActivate && updates.canCheckForUpdates) : true
    }
}
