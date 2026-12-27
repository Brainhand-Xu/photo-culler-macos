import Cocoa
import SwiftUI

// MARK: - AppDelegate

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let store = AppStore()
    var window: NSWindow!
    var server: Process?
    var serverLog = ""
    private var quitConfirmed = false

    func applicationDidFinishLaunching(_ note: Notification) {
        store.quitCallback = { [weak self] in
            self?.quitConfirmed = true
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
        buildWindow()
        refreshLanguage()
        startServer()
    }

    // MARK: Window Construction

    func buildWindow() {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let w = min(1380, screen.width - 70)
        let h = min(880, screen.height - 60)

        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: w, height: h),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.minSize = NSSize(width: 980, height: 640)
        // The floating controls occupy the native title bar. Only its explicit blank areas initiate a drag.
        window.isMovable = false
        window.isMovableByWindowBackground = false

        let toolbar = NSToolbar(identifier: "PhotoCullerStudioToolbar")
        window.toolbar = toolbar
        window.toolbarStyle = .unified

        let host = NSHostingView(rootView: RootStudioView().environment(store))
        host.sizingOptions = []
        window.contentView = host
        window.delegate = self

        window.setFrameAutosaveName("PhotoCullerStudioMain")
        if window.frame.width < 940 {
            window.setContentSize(NSSize(width: w, height: h))
        }
        window.center()

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: Python Backend Process Hosting

    func startServer() {
        guard let res = Bundle.main.resourcePath else {
            store.bootError = tr("找不到应用资源目录", "App resources not found")
            return
        }

        let p = Process()
        guard let bin = Bundle.main.executableURL?.deletingLastPathComponent() else { return }
        p.executableURL = bin.appendingPathComponent("PhotoService")
        p.arguments = [res]
        p.currentDirectoryURL = URL(fileURLWithPath: res)
        var childEnv = ProcessInfo.processInfo.environment.filter { ["HOME","TMPDIR","LANG","USER"].contains($0.key) }
        childEnv["PATH"] = "/usr/bin:/bin"
        if let helperURL = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("PhotoInspect"),
           FileManager.default.isExecutableFile(atPath: helperURL.path) {
            childEnv["PC_INSPECT_HELPER"] = helperURL.path
        }
        p.environment = childEnv

        let pipe = Pipe()
        let output = Pipe()
        p.standardOutput = output
        p.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] fh in
            let d = fh.availableData
            guard !d.isEmpty, let text = String(data: d, encoding: .utf8) else { return }
            DispatchQueue.main.async { self?.serverLog = String(((self?.serverLog ?? "") + text).suffix(2048)) }
        }

        do {
            try p.run()
        } catch {
            store.bootError = tr("无法启动本地服务：\(error.localizedDescription)", "Local service failed to start: \(error.localizedDescription)")
            return
        }
        server = p
        DispatchQueue.global().async { [weak self] in
            let data = output.fileHandleForReading.availableData
            let line = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async {
                guard let self else { return }
                guard line.hasPrefix("http://127.0.0.1:") else {
                    self.store.bootError = tr("无法启动本地服务。\n", "Local service failed to start.\n") + self.serverLog
                    return
                }
                Task { await self.store.connect(urlString: line) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            guard let self, !self.store.serverReady, self.store.bootError == nil else { return }
            self.store.bootError = tr("本地服务启动超时", "Local service timed out")
        }
    }

    // MARK: Quit & Window Close Interception

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if quitConfirmed || !store.serverReady { return .terminateNow }
        store.requestQuit()
        return .terminateCancel
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if quitConfirmed || !store.serverReady { return true }
        store.requestQuit()
        return false
    }

    func applicationWillTerminate(_ note: Notification) {
        server?.terminate()
    }

    // MARK: Native macOS Menu Bar

    @objc func openSettings() { store.activeSheet = .settings }
    @objc func triggerSave() {
        guard store.activeSheet == nil, store.hasSource else { return }
        store.prepareSave()
    }
    @objc func triggerUndo() { store.performUndo() }
    @objc func toggleInspector() {
        withAnimation(.snappy(duration: 0.25)) { store.inspectorPresented.toggle() }
    }

    private func refreshLanguage() {
        withObservationTracking {
            window.title = tr("照片筛查器", "Photo Culler")
            buildMenu()
        } onChange: { [weak self] in
            Task { @MainActor in self?.refreshLanguage() }
        }
    }

    func buildMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: tr("关于照片筛查器", "About Photo Culler"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let settings = appMenu.addItem(withTitle: tr("设置…", "Settings…"), action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: tr("隐藏照片筛查器", "Hide Photo Culler"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: tr("隐藏其它", "Hide Others"), action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: tr("退出照片筛查器", "Quit Photo Culler"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: tr("文件", "File"))
        let save = fileMenu.addItem(withTitle: tr("保存归类…", "Save assignments…"), action: #selector(triggerSave), keyEquivalent: "s")
        save.target = self
        fileItem.submenu = fileMenu
        main.addItem(fileItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: tr("编辑", "Edit"))
        let undo = edit.addItem(withTitle: tr("撤销", "Undo"), action: #selector(triggerUndo), keyEquivalent: "z")
        undo.target = self
        edit.addItem(.separator())
        edit.addItem(withTitle: tr("剪切", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: tr("拷贝", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: tr("粘贴", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: tr("全选", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        let viewItem = NSMenuItem()
        let view = NSMenu(title: tr("显示", "View"))
        let insp = view.addItem(withTitle: tr("显示 / 隐藏检查器", "Toggle inspector"), action: #selector(toggleInspector), keyEquivalent: "i")
        insp.target = self
        let full = view.addItem(withTitle: tr("进入全屏幕", "Enter Full Screen"), action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        full.keyEquivalentModifierMask = [.command, .control]
        viewItem.submenu = view
        main.addItem(viewItem)

        let winItem = NSMenuItem()
        let win = NSMenu(title: tr("窗口", "Window"))
        win.addItem(withTitle: tr("最小化", "Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        win.addItem(withTitle: tr("缩放", "Zoom"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        winItem.submenu = win
        main.addItem(winItem)
        NSApp.windowsMenu = win

        NSApp.mainMenu = main
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    app.run()
}
