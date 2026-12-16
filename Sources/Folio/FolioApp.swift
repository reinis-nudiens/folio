import AppKit
import FolioCore
import SwiftUI

@main
@MainActor
enum FolioApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private let workspace = Workspace()
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .aqua)
        buildMenu()
        showWindow()
        NSApp.activate(ignoringOtherApps: true)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        showWindow()
        for url in urls { workspace.open(url) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showWindow() }
        return true
    }

    private func showWindow() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Folio"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 825, height: 500)
        window.backgroundColor = FolioPalette.ns("F5F2F9")
        window.contentView = NSHostingView(rootView: WorkspaceView(workspace: workspace).ignoresSafeArea())
        window.center()
        window.setFrameAutosaveName("FolioWorkspace")
        self.window = window
        window.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { [weak self, weak window] in
            guard let window, window.isKeyWindow, let content = window.contentView, let grid = self?.grid(in: content) else { return }
            window.initialFirstResponder = grid
            window.makeFirstResponder(grid)
        }
    }

    private func grid(in view: NSView) -> GridView? {
        if let grid = view as? GridView { return grid }
        return view.subviews.lazy.compactMap(self.grid).first
    }

    private func buildMenu() {
        let menu = NSMenu()
        let app = submenu("Folio", in: menu)
        add("About Folio", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), to: app, target: NSApp)
        app.addItem(.separator())
        add("Hide Folio", #selector(NSApplication.hide(_:)), key: "h", to: app, target: NSApp)
        addResponder("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), key: "h", modifiers: [.command, .option], to: app)
        app.addItem(.separator())
        add("Quit Folio", #selector(NSApplication.terminate(_:)), key: "q", to: app, target: NSApp)

        let file = submenu("File", in: menu)
        add("New Workbook", #selector(newWorkbook), key: "n", to: file)
        add("Open File…", #selector(openFile), key: "o", to: file)
        add("Open Google Sheet…", #selector(openGoogle), key: "o", modifiers: [.command, .shift], to: file)
        add("Make Folio the Default Spreadsheet App…", #selector(makeDefaultSpreadsheetApp), to: file)
        add("Duplicate Workbook", #selector(duplicate), to: file)
        file.addItem(.separator())
        add("Export as Excel…", #selector(exportExcel), key: "s", modifiers: [.command, .shift], to: file)
        add("Export This Sheet as CSV…", #selector(exportCSV), to: file)
        add("Export as Folio Workbook…", #selector(exportFolio), to: file)
        file.addItem(.separator())
        addResponder("Close Window", #selector(NSWindow.performClose(_:)), key: "w", to: file)

        let edit = submenu("Edit", in: menu)
        add("Undo", #selector(undo), key: "z", to: edit)
        add("Redo", #selector(redo), key: "z", modifiers: [.command, .shift], to: edit)
        edit.addItem(.separator())
        addResponder("Cut", #selector(GridView.cut(_:)), key: "x", to: edit)
        addResponder("Copy", #selector(GridView.copy(_:)), key: "c", to: edit)
        addResponder("Paste", #selector(GridView.paste(_:)), key: "v", to: edit)
        addResponder("Select All", #selector(NSResponder.selectAll(_:)), key: "a", to: edit)
        edit.addItem(.separator())
        add("Find…", #selector(find), key: "f", to: edit)

        let sheet = submenu("Sheet", in: menu)
        add("Add Sheet", #selector(addSheet), key: "n", modifiers: [.command, .shift], to: sheet)
        add("Rename Sheet…", #selector(renameSheet), to: sheet)
        add("Delete Sheet…", #selector(removeSheet), to: sheet)
        sheet.addItem(.separator())
        add("Add 100 Rows", #selector(addRows), to: sheet)
        add("Add 10 Columns", #selector(addColumns), to: sheet)
        sheet.addItem(.separator())
        add("Bold", #selector(bold), key: "b", to: sheet)
        add("Italic", #selector(italic), key: "i", to: sheet)

        let google = submenu("Google Sheets", in: menu)
        add("Sync Now", #selector(sync), key: "r", to: google)
        add("View in Browser", #selector(viewGoogle), to: google)

        let window = submenu("Window", in: menu)
        addResponder("Minimize", #selector(NSWindow.performMiniaturize(_:)), key: "m", to: window)
        addResponder("Zoom", #selector(NSWindow.performZoom(_:)), to: window)
        NSApp.windowsMenu = window
        NSApp.mainMenu = menu
    }

    private func submenu(_ title: String, in menu: NSMenu) -> NSMenu {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let child = NSMenu(title: title)
        menu.addItem(item)
        menu.setSubmenu(child, for: item)
        return child
    }

    private func add(
        _ title: String, _ action: Selector, key: String = "", modifiers: NSEvent.ModifierFlags = .command,
        to menu: NSMenu, target: AnyObject? = nil
    ) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = target ?? self
        menu.addItem(item)
    }

    private func addResponder(
        _ title: String, _ action: Selector, key: String = "", modifiers: NSEvent.ModifierFlags = .command, to menu: NSMenu
    ) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        menu.addItem(item)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undo): return workspace.canUndo
        case #selector(redo): return workspace.canRedo
        case #selector(addSheet), #selector(renameSheet), #selector(bold), #selector(italic):
            return !workspace.linked && workspace.busy == nil
        case #selector(removeSheet): return !workspace.linked && workspace.workbook.sheets.count > 1 && workspace.busy == nil
        case #selector(addRows): return !workspace.linked && workspace.sheet.rowCount < Address.rowLimit && workspace.busy == nil
        case #selector(addColumns): return !workspace.linked && workspace.sheet.columnCount < Address.columnLimit && workspace.busy == nil
        case #selector(sync), #selector(viewGoogle): return workspace.linked && workspace.busy == nil
        case #selector(makeDefaultSpreadsheetApp): return workspace.busy == nil && !workspace.settingFileDefaults
        default: return workspace.busy == nil
        }
    }

    @objc private func newWorkbook() { showWindow(); workspace.createWorkbook() }
    @objc private func openFile() { showWindow(); workspace.openPanel() }
    @objc private func openGoogle() { showWindow(); workspace.showGoogleLink() }
    @objc private func makeDefaultSpreadsheetApp() { showWindow(); workspace.makeDefaultSpreadsheetApp() }
    @objc private func duplicate() { workspace.duplicateWorkbook() }
    @objc private func exportExcel() { workspace.export("xlsx") }
    @objc private func exportCSV() { workspace.export("csv") }
    @objc private func exportFolio() { workspace.export("folio") }
    @objc private func undo() { workspace.undo() }
    @objc private func redo() { workspace.redo() }
    @objc private func find() { workspace.showFind.toggle() }
    @objc private func addSheet() { workspace.addSheet() }
    @objc private func renameSheet() { workspace.dialog = .renameSheet }
    @objc private func removeSheet() { workspace.dialog = .removeSheet }
    @objc private func addRows() { workspace.resizeSheet(addRows: 100) }
    @objc private func addColumns() { workspace.resizeSheet(addColumns: 10) }
    @objc private func bold() {
        let next = !workspace.cell.style.bold
        workspace.format { $0.bold = next }
    }
    @objc private func italic() {
        let next = !workspace.cell.style.italic
        workspace.format { $0.italic = next }
    }
    @objc private func sync() { workspace.syncGoogle() }
    @objc private func viewGoogle() { workspace.viewInGoogle() }
}
