import Cocoa
import SwiftUI

class AppDelegate: NSObject, NSApplicationDelegate {

    private let folderManager = RecentFolderManager()
    private let quickJumpPanel = QuickJumpPanel.shared
    private var statusItem: NSStatusItem?
    private var hasShownPermissionAlert = false
    private var previousFrontmostApp: NSRunningApplication?
    private var previousDialogTarget: DialogNavigator.Target?
    private var settingsWindow: NSWindow?
    private var prefsMenuItem: NSMenuItem?
    private var quitMenuItem: NSMenuItem?
    private var preventSleepItem: NSMenuItem?
    private var caffeinateProcess: Process?
    private var cleanMemoryItem: NSMenuItem?
    private var textConverterItem: NSMenuItem?
    private let textConverter = TextConverterWindow()

    // MARK: 生命周期

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        ApplicationMenu.install()
        setupStatusBarItem()
        registerAllShortcuts()
        _ = DiagnosticLogger.shared
        InputSourceManager.shared.start()
        ScrollReverserManager.shared.start()
        LaunchManager.syncWithPreference()
        NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.updateMenuTitles()
        }
        NotificationCenter.default.addObserver(
            forName: .triggerAction, object: nil, queue: .main
        ) { [weak self] n in
            guard let action = n.userInfo?["action"] as? ActionType else { return }
            self?.executeAction(action)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.checkAccessibilityPermission()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        ScrollReverserManager.shared.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return true
    }

    // MARK: 快捷键注册（KeyboardShortcuts 自动处理全局热键）

    private func registerAllShortcuts() {
        KeyboardShortcuts.onKeyDown(for: .quickJump) { [weak self] in
            self?.executeQuickJump()
        }
        KeyboardShortcuts.onKeyDown(for: .fileManager) { [weak self] in
            self?.executeFileManager()
        }
        for action in ActionType.allCases where action.windowAction != nil {
            KeyboardShortcuts.onKeyDown(for: action.name) { [weak self] in
                self?.executeWindowAction(action)
            }
        }
    }

    // MARK: 菜单栏 (Q⌘ 图标)

    private func setupStatusBarItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = statusItem?.button else { return }
        button.image = createMenuBarIcon()

        let menu = NSMenu(title: "QuickKeyJump")
        let prefsItem = NSMenuItem(title: L("偏好设置...", "Preferences..."), action: #selector(openSettingsMenuAction), keyEquivalent: ",")
        prefsItem.target = self; menu.addItem(prefsItem); prefsMenuItem = prefsItem
        menu.addItem(NSMenuItem.separator())

        let sleepItem = NSMenuItem(title: L("防止锁屏", "Prevent Sleep"), action: #selector(togglePreventSleep), keyEquivalent: "")
        sleepItem.target = self
        sleepItem.state = caffeinateProcess != nil ? .on : .off
        menu.addItem(sleepItem)
        preventSleepItem = sleepItem

        let cleanItem = NSMenuItem(title: L("清理内存", "Clean Memory"), action: #selector(cleanMemory), keyEquivalent: "")
        cleanItem.target = self
        menu.addItem(cleanItem)
        cleanMemoryItem = cleanItem

        let converterItem = NSMenuItem(title: L("文本转换粘贴…", "Clipboard Converter…"), action: #selector(openTextConverter), keyEquivalent: "")
        converterItem.target = self
        menu.addItem(converterItem)
        textConverterItem = converterItem

        menu.addItem(NSMenuItem.separator())

        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
        menu.addItem(NSMenuItem(title: L("QuickKeyJump v\(ver)", "QuickKeyJump v\(ver)"), action: nil, keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: L("退出 QuickKeyJump", "Quit QuickKeyJump"), action: #selector(quitApplication), keyEquivalent: "q")
        quitItem.target = self; menu.addItem(quitItem); quitMenuItem = quitItem
        statusItem?.menu = menu
    }

    private func createMenuBarIcon() -> NSImage {
        let size = NSSize(width: 35, height: 20)
        let img = NSImage(size: size)
        img.isTemplate = true
        img.lockFocus()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.black
        ]
        NSAttributedString(string: "Q\u{2318}", attributes: attrs).draw(at: NSPoint(x: 2, y: 2))
        img.unlockFocus()
        return img
    }

    // MARK: 快速跳转

    private func executeQuickJump() {
        if quickJumpPanel.isVisible { quickJumpPanel.close(); return }
        DiagnosticLogger.shared.beginAttempt()
        previousFrontmostApp = NSWorkspace.shared.frontmostApplication
        previousDialogTarget = previousFrontmostApp.flatMap { DialogNavigator.captureTarget(host: $0) }
        quickJumpPanel.show(
            folderManager: folderManager,
            onSelect: { [weak self] f in self?.handleNavigation(to: f) },
            onCancel: { [weak self] in
                self?.previousFrontmostApp = nil
                self?.previousDialogTarget = nil
            }
        )
    }

    private func handleNavigation(to folder: RecentFolder) {
        DiagnosticLogger.shared.log("FOLDER_SELECTED path=\(folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))")
        let app = previousFrontmostApp
        let target = previousDialogTarget
        previousFrontmostApp = nil
        previousDialogTarget = nil
        guard let app else { return }
        if app.bundleIdentifier == "com.apple.finder" {
            app.activate(options: [])
            DiagnosticLogger.shared.log("ROUTE finder_direct")
            FinderWindowNavigator.shared.navigateTo(folder.path)
            return
        }
        // Ordinary document editors have no file picker to navigate. Open the
        // folder through Finder without sending navigation keystrokes to text.
        guard let target else {
            DiagnosticLogger.shared.log("ROUTE finder_open_no_picker")
            let url = URL(fileURLWithPath: folder.path, isDirectory: true)
            if !NSWorkspace.shared.open(url) {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = L("无法打开文件夹", "Could Not Open Folder")
                alert.informativeText = L("目标文件夹不存在或无法访问。", "The folder does not exist or is inaccessible.")
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
            }
            return
        }
        DialogNavigator.navigate(to: folder.path, target: target) { error in
            guard let error else { return }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = L("文件夹跳转未完成", "Folder Navigation Incomplete")
            alert.informativeText = error
            alert.addButton(withTitle: L("好", "OK"))
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    // MARK: 默认浏览器

    private func executeFileManager() {
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: NSHomeDirectory())
    }

    // MARK: 窗口管理（直接下发到 WindowManager）

        func executeAction(_ action: ActionType) {
        switch action {
        case .quickJump:      executeQuickJump()
        case .fileManager:    executeFileManager()
        case .windowLeftHalf, .windowRightHalf, .windowMaximize,
             .windowAlmostMaximize, .windowNextDisplay, .windowReasonableSize:
            executeWindowAction(action)
        }
    }

    private func executeWindowAction(_ type: ActionType) {
        guard let wa = type.windowAction else { return }
        WindowManager.shared.execute(wa)
    }

    // MARK: 设置窗口

    @objc private func openSettingsMenuAction() { openSettings() }

    func openSettings() {
        if let w = settingsWindow {
            w.makeKeyAndOrderFront(nil)
            w.orderFrontRegardless()
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let sv = SettingsView()
        let hv = NSHostingView(rootView: sv)
        hv.frame = NSRect(x: 0, y: 0, width: 480, height: 560)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 560),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = L("QuickKeyJump 偏好设置", "QuickKeyJump Preferences")
        w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 360, height: 400)
        w.level = .floating // 置顶显示：打开后始终浮在其他窗口之上，不会被跳转面板等挤到后面
        w.contentView = hv
        w.center()
        w.makeKeyAndOrderFront(nil)
        w.orderFrontRegardless()
        settingsWindow = w
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
            self?.settingsWindow = nil
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: 菜单


        private func updateMenuTitles() {
        prefsMenuItem?.title = L("偏好设置...", "Preferences...")
        preventSleepItem?.title = L("防止锁屏", "Prevent Sleep")
        cleanMemoryItem?.title = L("清理内存", "Clean Memory")
        textConverterItem?.title = L("文本转换粘贴…", "Clipboard Converter…")
        quitMenuItem?.title = L("退出 QuickKeyJump", "Quit QuickKeyJump")
    }

        @objc private func togglePreventSleep(_ sender: NSMenuItem) {
        if caffeinateProcess != nil {
            caffeinateProcess?.terminate()
            caffeinateProcess = nil
            sender.state = .off
        } else {
            let p = Process()
            p.launchPath = "/usr/bin/caffeinate"
            p.arguments = ["-d", "-i"]
            try? p.run()
            caffeinateProcess = p
            sender.state = .on
        }
    }

    @objc private func openTextConverter() { textConverter.show() }

    @objc private func cleanMemory() {
        // Step 1: 采集清理前数据
        let beforeMem = runCmd("/usr/bin/vm_stat")
        let beforeDisk = runCmd("/bin/df", ["-h", "/"])
        let beforeCache = runCmd("/usr/bin/du", ["-sh", NSHomeDirectory() + "/Library/Caches"])

        // Step 2: 清理用户缓存
        cleanUserCaches()

        // Step 3: sudo purge（弹出系统密码框）
        let task = Process()
        task.launchPath = "/usr/bin/osascript"
        task.arguments = ["-e", "do shell script \"purge\" with administrator privileges"]
        try? task.run()
        task.waitUntilExit()

        // Step 4: 采集清理后数据
        let afterMem = runCmd("/usr/bin/vm_stat")
        let afterDisk = runCmd("/bin/df", ["-h", "/"])
        let afterCache = runCmd("/usr/bin/du", ["-sh", NSHomeDirectory() + "/Library/Caches"])

        // Step 5: 展示结果
        let memBefore = extractMemFree(beforeMem)
        let memAfter = extractMemFree(afterMem)
        let diskBefore = extractDiskAvail(beforeDisk)
        let diskAfter = extractDiskAvail(afterDisk)
        let cacheBefore = extractSize(beforeCache)
        let cacheAfter = extractSize(afterCache)

        let msg = L(
            "清理前\n内存可用: \(memBefore)\n磁盘可用: \(diskBefore)\n缓存大小: \(cacheBefore)\n\n清理后\n内存可用: \(memAfter)\n磁盘可用: \(diskAfter)\n缓存大小: \(cacheAfter)",
            "Before\nMemory free: \(memBefore)\nDisk free: \(diskBefore)\nCache size: \(cacheBefore)\n\nAfter\nMemory free: \(memAfter)\nDisk free: \(diskAfter)\nCache size: \(cacheAfter)"
        )
        let alert = NSAlert()
        alert.messageText = L("清理完成", "Clean Complete")
        alert.informativeText = msg
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private func runCmd(_ path: String, _ args: [String] = []) -> String {
        let p = Process(); p.launchPath = path; p.arguments = args
        let pipe = Pipe(); p.standardOutput = pipe
        try? p.run(); p.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func cleanUserCaches() {
        let fm = FileManager.default
        let cacheDir = NSHomeDirectory() + "/Library/Caches"
        guard let items = try? fm.contentsOfDirectory(atPath: cacheDir) else { return }
        let skip = ["com.apple.", "CloudKit"]
        for item in items {
            if skip.contains(where: { item.hasPrefix($0) }) { continue }
            try? fm.removeItem(atPath: cacheDir + "/" + item)
        }
    }

    private func extractMemFree(_ vmStat: String) -> String {
        let lines = vmStat.components(separatedBy: "\n")
        var free = 0, pageSize = 16384
        for line in lines {
            if line.contains("page size of") {
                if let n = Int(line.components(separatedBy: CharacterSet.decimalDigits.inverted).joined()) { pageSize = n }
            }
            if line.contains("Pages free") || line.contains("pages free") {
                if let n = Int(line.components(separatedBy: CharacterSet.decimalDigits.inverted).joined()) { free = n }
            }
        }
        let mb = free * pageSize / 1048576
        return mb > 1024 ? "\(mb / 1024) GB" : "\(mb) MB"
    }

    private func extractDiskAvail(_ df: String) -> String {
        let lines = df.components(separatedBy: "\n")
        guard lines.count >= 2 else { return "?" }
        let parts = lines[1].components(separatedBy: CharacterSet.whitespaces).filter { !$0.isEmpty }
        return parts.count >= 4 ? parts[3] : "?"
    }

    private func extractSize(_ du: String) -> String {
        let parts = du.components(separatedBy: "\t")
        return parts.first ?? "0B"
    }

    @objc private func quitApplication() {
        ScrollReverserManager.shared.stop()
        caffeinateProcess?.terminate()
        NSApplication.shared.terminate(self)
    }

    // MARK: 权限

    private enum PermissionType { case accessibility, appleEvents }

    private func checkAccessibilityPermission(showAlert: Bool = true) {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: showAlert]
        if !AXIsProcessTrustedWithOptions(opts as CFDictionary), !hasShownPermissionAlert {
            hasShownPermissionAlert = true; showPermissionAlert(for: .accessibility)
        }
    }

    private func showPermissionAlert(for type: PermissionType) {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = L("需要授权才能使用 QuickKeyJump", "Permission Required")
        a.informativeText = type == .accessibility
            ? L("QuickKeyJump 需要「辅助功能」权限。", "QuickKeyJump needs Accessibility permission.")
            : L("QuickKeyJump 需要控制 Finder 的权限。", "QuickKeyJump needs permission to control Finder.")
        a.addButton(withTitle: L("打开设置", "Open Settings"))
        a.addButton(withTitle: L("稍后", "Later"))
        if a.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        }
    }
}
