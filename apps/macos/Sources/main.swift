import AppKit
import ServiceManagement
import Foundation

struct CommandCatalog: Decodable {
    struct Command: Decodable {
        let id: String
        let label: String
        let scope: String
        let shortcut: String?
        let macShortcut: String?
        let kinds: [String]
    }

    let version: Int
    let commands: [Command]

    static func bundled() throws -> CommandCatalog {
        guard let url = Bundle.main.url(forResource: "commands", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let catalog = try JSONDecoder().decode(CommandCatalog.self, from: Data(contentsOf: url))
        guard catalog.version == 1, Set(catalog.commands.map(\.id)).count == catalog.commands.count else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return catalog
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let jobs = MacJobs()
    private let feedback = Feedback()
    private let actions = FileActions()
    private let state: MacState
    private var wheel: DragWheel?
    private var home: WorkspaceWindow?
    private var settings: MacSettings?
    private var updates: UpdateController?
    private var status: NSStatusItem?
    private let gestureLease = FinderGestureLease()
    private var integration: FinderIntegrationState?
    private var permissionTimer: Timer?
    private var pasteIdentities: [URL: FileIdentity] = [:]
    private var virtualInputs: Set<URL> { Set(pasteIdentities.keys) }
    private var temporaryInputs: URL?
    private var terminating = false
    private var launchFiles: [URL] = []
    let desktopCheck: [URL]

    init(desktopCheck: [URL] = [], isolatedState: URL? = nil) {
        self.desktopCheck = desktopCheck
        state = MacState(root: desktopCheck.last?.appendingPathComponent("isolated-state") ?? isolatedState)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let catalog = try CommandCatalog.bundled()
            guard let url = Bundle.main.url(forResource: "wheel", withExtension: "json") else { throw CocoaError(.fileNoSuchFile) }
            let spec = try JSONDecoder().decode(WheelSpec.self, from: Data(contentsOf: url))
            guard spec.version == 1, spec.actions.count == 6 else { throw CocoaError(.fileReadCorruptFile) }
            let wheel = try DragWheel(spec: spec, catalog: catalog)
            self.wheel = wheel
            let info = Bundle.main.infoDictionary ?? [:]
            let identity = ["CFBundleShortVersionString", "TabriloChannel", "TabriloSourceRevision"]
                .compactMap { info[$0] as? String }.map { $0.count == 40 ? String($0.prefix(12)) : $0 }.joined(separator: " · ")
            let home = WorkspaceWindow(state: state, jobs: jobs, design: wheel.ring.design, identity: "Tabrilo \(identity)")
            self.home = home
            let shortcuts: MacShortcuts
            var shortcutProblem: String?
            do { shortcuts = try MacShortcuts(catalog: catalog, overrides: state.value.shortcuts) }
            catch {
                shortcutProblem = "Shortcut defaults are active. " + error.localizedDescription
                shortcuts = try MacShortcuts(catalog: catalog, overrides: [:])
            }
            MacShortcuts.current = shortcuts
            shortcuts.invoke = { [weak self] in self?.route($0, urls: self?.home?.inputs ?? []) }
            let settings = MacSettings(state: state, bindings: shortcuts)
            self.settings = settings
            home.settings = { settings.view() }
            home.choices = { [weak self] in self?.allCommands($0) ?? [] }
            home.perform = { [weak self] in self?.route($0, urls: $1) }
            home.closed = { [weak self] in if self?.state.value.useTray == false { NSApp.terminate(nil) } }
            wheel.entries = { [weak self] in self?.entries(mode: $0, files: $1) ?? [] }
            wheel.dispatch = { [weak self] in self?.route($0, urls: $1) }
            settings.changed = { [weak self] in self?.applyPreferences(); self?.home?.refresh() }
            settings.notify = { [weak self] in self?.say($0) }
            settings.chooseDirectory = { [weak self] in self?.folder("Default export folder") }
            settings.hasUpdateFeed = { [weak self] in self?.updates?.isConfigured == true }
            settings.check = { [weak self] in self?.updates?.check() }
            actions.message = { [weak self] in self?.say($0) }
            jobs.progress = { [weak self] text, point in
                self?.feedback.show(text, at: point, button: "Cancel") { self?.jobs.cancel() }
            }
            jobs.finished = { [weak self] result, point in self?.finished(result, at: point) }
            updates = UpdateController(isBusy: { [weak self] in self?.jobs.isBusy ?? true }, report: { [weak self] in self?.say($0) })
            try installMenus(shortcuts)
            refreshFinderIntegration()
            let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshFinderIntegration() }
            }
            timer.tolerance = 1
            permissionTimer = timer
            RunLoop.main.add(timer, forMode: .common)
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(refreshFinderIntegration),
                                                              name: NSWorkspace.didWakeNotification, object: nil)
            applyPreferences()
            home.show()
            if !launchFiles.isEmpty { route("select", urls: launchFiles); launchFiles = [] }
            if let problem = state.recoveryMessage ?? shortcutProblem { say(problem) }
            if desktopCheck.count == 2 {
                Task { await MacDesktopCheck.run(app: self, home: home, wheel: wheel, fixture: desktopCheck[0], evidence: desktopCheck[1]) }
            } else if CommandLine.arguments.contains("--check-update"), info["TabriloChannel"] as? String == "rehearsal" {
                updates?.check()
            } else { updates?.checkOnStartup(ifEnabled: state.value.checkUpdatesOnStartup) }
        } catch { say(error.localizedDescription) }
    }

    private func installMenus(_ bindings: MacShortcuts) throws {
        let main = MacMainMenu()
        func group(_ title: String) -> NSMenu {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            main.addItem(item)
            item.submenu = menu
            return menu
        }
        let appMenu = group("Tabrilo"), file = group("File"), edit = group("Edit"), view = group("View")
        let tray = NSMenu()
        func add(_ id: String, _ title: String, _ menu: NSMenu, key: String = "") {
            let item = menu.addItem(withTitle: title, action: #selector(menuCommand(_:)), keyEquivalent: key)
            item.representedObject = id
            item.target = self
        }
        bindings.addItem(for: "settings", title: "Settings…", to: appMenu)
        add("update", "Check for updates…", appMenu)
        appMenu.addItem(.separator())
        add("quit", "Quit Tabrilo", appMenu, key: "q")
        bindings.addItem(for: "open", title: "Choose files…", to: file)
        file.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        bindings.addEditItems(to: edit)
        bindings.addItem(for: "home", title: "Home", to: view)
        bindings.addItem(for: "recent", title: "Recent results", to: view)
        add("jobs", "Jobs", view)
        bindings.addItem(for: "wheel", title: "Open wheel", to: view)
        for (id, title) in [("home", "Home"), ("open", "Choose files…"), ("recent", "Recent results"),
                            ("jobs", "Jobs"), ("cancel", "Cancel active job"), ("settings", "Settings…")] {
            if bindings.display(for: id) != nil { bindings.addItem(for: id, title: title, to: tray) }
            else { add(id, title, tray) }
        }
        tray.addItem(.separator())
        add("quit", "Quit Tabrilo", tray, key: "q")
        NSApp.mainMenu = main
        guard let url = Bundle.main.url(forResource: "tabrilo-tray", withExtension: "svg"),
              let image = NSImage(contentsOf: url) else { throw FileProblem("The Tabrilo menu bar artwork is missing or damaged.") }
        image.isTemplate = true
        image.size = NSSize(width: 18, height: 18)
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status?.button?.image = image
        status?.button?.setAccessibilityLabel("Tabrilo")
        status?.button?.toolTip = "Tabrilo"
        status?.menu = tray
    }

    @objc private func refreshFinderIntegration() {
        guard let wheel, let settings else { return }
        var current = FinderIntegrationState.read(using: gestureLease)
        if !current.accessibility && !wheel.retainingDrag { gestureLease.release() }
        guard integration != current else { return }
        if !wheel.setFinderMonitoring(current.enabled) {
            current.registrationFailed = true
            if !wheel.retainingDrag { gestureLease.release() }
        }
        integration = current
        settings.finderStatus = current
    }

    func applicationDidBecomeActive(_ notification: Notification) { refreshFinderIntegration() }

    private func applyPreferences() {
        let prefs = state.value
        NSApp.appearance = prefs.appearance == "Dark" ? NSAppearance(named: .darkAqua) :
                           prefs.appearance == "Light" ? NSAppearance(named: .aqua) : nil
        wheel?.bindings = prefs.modeKeys
        status?.isVisible = prefs.useTray
    }

    func application(_ app: NSApplication, open urls: [URL]) {
        if home == nil { launchFiles = urls }
        else { route("select", urls: urls) }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        refreshFinderIntegration()
        home?.show()
        return true
    }
    @objc func paste(_ sender: Any?) { route("paste", urls: []) }
    @objc private func menuCommand(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { route(id, urls: home?.inputs ?? []) }
    }
    private func say(_ text: String) { feedback.show(text, at: NSEvent.mouseLocation, persistent: true) }

    private func folder(_ prompt: String) -> URL? {
        let dialog = NSOpenPanel()
        dialog.message = prompt
        dialog.prompt = "Choose folder"
        dialog.canChooseFiles = false
        dialog.canChooseDirectories = true
        dialog.canCreateDirectories = true
        return dialog.runModal() == .OK ? dialog.url : nil
    }

    private func isOffice(_ url: URL) -> Bool { ["docx", "pptx"].contains(url.pathExtension.lowercased()) && !url.hasDirectoryPath }
    private func entries(mode: Int, files: [URL]) -> [String] {
        guard let spec = wheel?.spec, !files.isEmpty else { return [] }
        if mode == 2 { return spec.actions }
        if mode == 1 {
            if files.allSatisfy({ !$0.hasDirectoryPath && ["zip", "tar", "gz", "tgz", "rar"].contains($0.pathExtension.lowercased()) }) {
                return ["archive.extract"]
            }
            return MacExports.tools(files, spec: spec)
        }
        let office = files.filter(isOffice)
        let media = files.filter { !isOffice($0) }
        guard office.isEmpty || OfficeRenderer.available else { return [] }
        let targets = media.isEmpty ? spec.conversion : MacExports.targets(media, spec: spec)
        return targets.filter { id in
            if id == "convert.webp" { return state.value.showWebP && office.isEmpty }
            return id != "convert.pdf" || office.isEmpty || media.isEmpty
        }
    }

    private func allCommands(_ files: [URL]) -> [(String, String)] {
        guard let catalog = wheel?.catalog, !files.isEmpty else { return [] }
        var ids = entries(mode: 0, files: files) + entries(mode: 1, files: files)
        if files.allSatisfy({ !$0.hasDirectoryPath && MacExports.imageExtensions.contains($0.pathExtension.lowercased()) }) {
            ids += ["image.pdf"]
            if files.count == 1 { ids += ["image.info", "image.share"] }
        } else if files.count == 1 && files[0].pathExtension.lowercased() == "pdf" {
            ids += ["pdf.info", "pdf.images"]
        }
        ids += entries(mode: 2, files: files)
        return ids.compactMap { id in
            guard let command = catalog.commands.first(where: { $0.id == id }) else { return nil }
            if id == "image.compress" {
                let hasJPEG = files.contains { ["jpg", "jpeg"].contains($0.pathExtension.lowercased()) }
                let policy = hasJPEG ? "JPEG lossy at \(state.value.jpegQuality)%, others lossless PNG" : "lossless PNG"
                return (id, command.label + " · " + policy)
            }
            return (id, command.label)
        }
    }

    func route(_ id: String, urls: [URL]) {
        do {
            switch id {
            case "home": home?.show()
            case "recent": home?.show(.recent)
            case "settings": home?.show(.settings)
            case "jobs": home?.show(.jobs)
            case "clear-history": try state.update { $0.recent = [] }; home?.refresh()
            case "quit": NSApp.terminate(nil)
            case "cancel": jobs.cancel()
            case "update": updates?.check()
            case "select":
                guard (1...200).contains(urls.count), urls.allSatisfy(\.isFileURL) else { throw FileProblem("Choose 1–200 local items.") }
                home?.replace(urls)
                if !urls.filter(isOffice).isEmpty && !OfficeRenderer.available {
                    say("Office conversion needs a compatible LibreOffice engine. Choose it in Settings → Integration.")
                }
            case "open":
                let picker = NSOpenPanel()
                picker.allowsMultipleSelection = true
                picker.canChooseDirectories = true
                if picker.runModal() == .OK { route("select", urls: picker.urls); home?.show() }
            case "paste": try pasteInputs()
            case "wheel":
                guard !urls.isEmpty else { throw FileProblem("Choose or drop files first.") }
                wheel?.openKeyboard(urls)
            case "reveal": try reveal(urls)
            default: try operation(id, urls: urls)
            }
        } catch { say(error.localizedDescription) }
    }

    private func pasteInputs() throws {
        let board = NSPasteboard.general
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            route("select", urls: urls); home?.show(); return
        }
        guard let type = board.availableType(from: [.png, .tiff]), let bytes = board.data(forType: type),
              bytes.count <= 128 * 1024 * 1024 else { throw FileProblem("Paste file references or a PNG/TIFF screenshot up to 128 MiB.") }
        if temporaryInputs == nil {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tabrilo-paste-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            temporaryInputs = dir
        }
        guard let dir = temporaryInputs, virtualInputs.count < 64 else { throw FileProblem("The temporary paste limit was reached. Quit to clear it.") }
        let file = dir.appendingPathComponent("Clipboard-\(UUID().uuidString)." + (type == .png ? "png" : "tiff"))
        try bytes.write(to: file, options: .withoutOverwriting)
        var info = stat()
        guard lstat(file.path, &info) == 0 else { throw fileSystemError() }
        pasteIdentities[file] = FileIdentity(info)
        route("select", urls: [file]); home?.show()
    }

    private func reveal(_ urls: [URL]) throws {
        let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else { throw FileProblem("Choose an output that still exists.") }
        NSWorkspace.shared.activateFileViewerSelecting(existing)
    }

    private func operation(_ id: String, urls: [URL]) throws {
        guard (1...200).contains(urls.count), allCommands(urls).contains(where: { $0.0 == id }) else {
            throw FileProblem("This operation is unavailable for the current selection.")
        }
        let origin = NSEvent.mouseLocation
        let label = wheel?.catalog.commands.first { $0.id == id }?.label ?? id
        if id.hasPrefix("action.") && id != "action.move" {
            guard virtualInputs.isDisjoint(with: urls) else { throw FileProblem("Save the pasted image before using a file-reference action.") }
            try actions.perform(id, urls: urls, origin: origin)
            return
        }
        guard !jobs.isBusy else { throw FileProblem("Another job is running. Let it finish or choose Cancel active job.") }
        let parents = Set(urls.map { $0.deletingLastPathComponent() })
        var destination = state.value.exportDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let imagePDF = (id == "convert.pdf" || id == "image.pdf") && urls.allSatisfy { !isOffice($0) }
        let readOnly = ["image.info", "pdf.info", "qr.read"].contains(id)
        let combine = imagePDF || id == "pdf.merge"
        if id == "action.move" {
            guard virtualInputs.isDisjoint(with: urls) else { throw FileProblem("Save the pasted image before moving it.") }
            guard let chosen = folder("Move selected items to") else { return }
            destination = chosen
        } else if !readOnly {
            let check = destination.map { [$0] } ?? Array(parents)
            let unavailable = check.contains { url in
                (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true || !FileManager.default.isWritableFile(atPath: url.path)
            }
            if unavailable || (destination == nil && (!virtualInputs.isDisjoint(with: urls) || (combine && parents.count > 1))) {
                guard let chosen = folder("Choose the destination for this operation") else { return }
                destination = chosen
            }
        }
        let output = destination
        if NativeEditors.present(id, urls: urls, destination: output, submit: { [weak self] title, input, run in
            do { try self?.jobs.submit(title, items: [WorkItem(name: title, compressionSource: input, canRetry: false, run: run)], origin: origin) }
            catch { self?.say(error.localizedDescription) }
        }, notify: { [weak self] in self?.say($0) }) { return }

        if imagePDF {
            try jobs.submit(label, items: [WorkItem(name: label) { try MacExports.run(id, urls: urls, combined: output) }], origin: origin)
            return
        }
        let jpegQuality = Double(state.value.jpegQuality) / 100
        let items = urls.map { source -> WorkItem in
            let office = isOffice(source)
            return WorkItem(name: source.lastPathComponent, compressionSource: id.hasSuffix(".compress") ? source : nil, canRetry: id != "action.move") {
                let parent = output ?? source.deletingLastPathComponent()
                if id == "action.move" { return [try MacMove.transfer(source, to: parent)] }
                if id == "archive.extract" { return [try MacArchive.extract(source, to: parent)] }
                if office { return try OfficeRenderer.run(id, source: source, destination: output) }
                return try MacExports.run(id, urls: [source], combined: output, jpegQuality: jpegQuality)
            }
        }
        try jobs.submit(label, items: items, origin: origin)
    }

    private func finished(_ result: JobResult, at point: NSPoint) {
        var summary = "\(result.label) · \(result.summary)"
        if let failure = result.items.first(where: { $0.state == .failed }) { summary += "\n" + failure.detail }
        do { try state.record(result.outputs, operation: result.label) }
        catch { summary += "\n" + error.localizedDescription }
        home?.updateRecentOutput()
        if home?.page == .recent || home?.page == .jobs { home?.refresh() }
        let outputs = result.outputs
        feedback.show(summary, at: point, button: outputs.isEmpty ? "Details" : "Reveal",
                      persistent: result.items.contains { $0.state == .failed || $0.state == .cancelled }) { [weak self] in
            if outputs.isEmpty { self?.home?.show(.jobs) } else { self?.route("reveal", urls: outputs) }
        }
        if terminating { NSApp.reply(toApplicationShouldTerminate: true) }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard jobs.isBusy else { return .terminateNow }
        let dialog = NSAlert()
        dialog.messageText = "Cancel the active job and quit?"
        dialog.addButton(withTitle: "Keep running")
        dialog.addButton(withTitle: "Cancel job and quit")
        guard dialog.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        terminating = true
        jobs.cancel()
        return .terminateLater
    }
    func applicationWillTerminate(_ notification: Notification) {
        permissionTimer?.invalidate()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        wheel?.stop()
        gestureLease.release()
        for (file, identity) in pasteIdentities {
            var info = stat()
            if lstat(file.path, &info) == 0 && FileIdentity(info) == identity { _ = unlink(file.path) }
        }
        if let dir = temporaryInputs { _ = rmdir(dir.path) }
    }
}

let args = CommandLine.arguments
if args.count == 2 && args[1] == "--rehearsal-permissions",
   Bundle.main.object(forInfoDictionaryKey: "TabriloChannel") as? String == "rehearsal" {
    print("Accessibility=\(AXIsProcessTrusted()) InputMonitoring=\(CGPreflightListenEventAccess())")
} else if args.count == 4 && args[1] == "--edition-lease-check" && args[2].hasPrefix("/") &&
          ["hold", "try"].contains(args[3]) {
    // Exercise both packaged identities against a disposable lease, without modifying TCC.
    let directory = URL(fileURLWithPath: args[2], isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
    let parent = directory.deletingLastPathComponent()
    let temporaryRoots = [FileManager.default.temporaryDirectory, URL(fileURLWithPath: "/tmp", isDirectory: true)]
        .map { $0.standardizedFileURL.resolvingSymlinksInPath().path }
    guard directory.lastPathComponent == "test-lease", parent.lastPathComponent.hasPrefix("tabrilo-switch."),
          temporaryRoots.contains(parent.deletingLastPathComponent().path),
          (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { exit(2) }
    let lease = FinderGestureLease(directory: directory)
    switch lease.acquire() {
    case .otherEdition: print("occupied")
    case .unavailable: exit(1)
    case .owned:
        FileHandle.standardOutput.write(Data("owned\n".utf8))
        if args[3] == "hold" {
            let release = directory.appendingPathComponent("finish").path
            let deadline = ProcessInfo.processInfo.systemUptime + 20
            while !FileManager.default.fileExists(atPath: release) && ProcessInfo.processInfo.systemUptime < deadline {
                usleep(25_000)
            }
            if !FileManager.default.fileExists(atPath: release) { exit(1) }
        }
        lease.release()
    }
} else if args.count == 3 && args[1] == "--editor-check" {
    MainActor.assumeIsolated { runEditorCheck(URL(fileURLWithPath: args[2])) }
} else if args.count == 3 && args[1] == "--self-check" {
    do {
        try macSelfCheck(URL(fileURLWithPath: args[2]))
        print("Mac processing and shared contract checks passed.")
    } catch { FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)); exit(1) }
} else if args.count == 3 && args[1] == "--select-office-engine" {
    do {
        try OfficeRenderer.selectEngine(URL(fileURLWithPath: args[2], isDirectory: true))
        guard UserDefaults.standard.synchronize() else { throw FileProblem("Could not save the selected engine.") }
        print(OfficeRenderer.statusDescription)
    } catch { FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)); exit(1) }
} else if args.count == 2 && args[1] == "--integration-status" {
    MainActor.assumeIsolated {
        let w = NSWorkspace.shared
        print("Bundle=\(Bundle.main.bundlePath) Accessibility=\(AXIsProcessTrusted()) InputMonitoring=\(CGPreflightListenEventAccess()) LoginStatus=\(SMAppService.mainApp.status.rawValue)")
        print("ReduceTransparency=\(w.accessibilityDisplayShouldReduceTransparency) IncreaseContrast=\(w.accessibilityDisplayShouldIncreaseContrast)")
        print(OfficeRenderer.statusDescription)
    }
} else if args.count == 4 && args[1] == "--office-check" {
    do {
        try OfficeRenderer.check(fixtures: URL(fileURLWithPath: args[2]), destination: URL(fileURLWithPath: args[3]))
    } catch { FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)); exit(1) }
} else {
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        let check = args.count == 4 && args[1] == "--desktop-check" ? args[2...3].map { URL(fileURLWithPath: $0) } : []
        let isolated = args.count == 3 && args[1] == "--isolated-state" && args[2].hasPrefix("/") ? URL(fileURLWithPath: args[2]) : nil
        // Hold the same kernel lock as promotion for the lifetime of an ordinary owner launch.
        let instance = FinderGestureLease(lockName: "installation.lock")
        if isolated == nil, check.isEmpty, Bundle.main.bundleIdentifier == "com.karabulutumut.tabrilo.core",
           instance.acquire() != .owned {
            let other = NSRunningApplication.runningApplications(withBundleIdentifier: "com.karabulutumut.tabrilo.core")
                .first { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            if let other { other.activate(options: [.activateAllWindows]) }
            else { FileHandle.standardError.write(Data("Tabrilo installation is busy. Retry after promotion.\n".utf8)) }
            exit(1)
        }
        let delegate = AppDelegate(desktopCheck: check, isolatedState: isolated)
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime((delegate, instance)) { app.run() }
    }
}
