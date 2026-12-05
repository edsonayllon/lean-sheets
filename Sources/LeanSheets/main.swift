import AppKit
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.build()
        // Unsaved work is copied aside every 30 seconds and offered back after a crash.
        NSDocumentController.shared.autosavingDelay = 30
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Opened on its own (not by double-clicking a file): show the open panel, since a file is why you're here.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            if NSDocumentController.shared.documents.isEmpty { NSDocumentController.shared.openDocument(nil) }
        }
        // For screenshots and demos: `-AssistantAsk "question"` on the command line opens the assistant in the
        // front window and asks it, once the window is up. Only the command line can set it.
        if let question = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["AssistantAsk"] as? String, !question.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                let front = NSApp.mainWindow ?? NSApp.orderedWindows.first { $0.windowController is SheetWindowController }
                (front?.windowController as? SheetWindowController)?.askAssistant(question)
            }
        }
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    /// The system doesn't always say when a file changed while the app was in the background, so each open
    /// document is checked against its file when the app comes forward.
    func applicationDidBecomeActive(_ notification: Notification) {
        for case let document as SheetDocument in NSDocumentController.shared.documents { document.reloadIfChangedOnDisk() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { NSDocumentController.shared.openDocument(nil) }
        return false
    }

    /// Asks macOS to open CSV, TSV and Excel files with Lean Sheets from now on.
    @objc func makeDefaultApp(_ sender: Any?) {
        let types = [UTType.commaSeparatedText, UTType.tabSeparatedText, UTType("org.openxmlformats.spreadsheetml.sheet")].compactMap { $0 }
        let group = DispatchGroup()
        var failures: [String] = []
        for type in types {
            group.enter()
            NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpen: type) { error in
                if error != nil { failures.append(type.preferredFilenameExtension ?? type.identifier) }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            let alert = NSAlert()
            if failures.isEmpty {
                alert.messageText = "CSV and Excel files now open in Lean Sheets"
                alert.informativeText = "Double-click any .csv, .tsv or .xlsx file to open it here."
            } else {
                alert.messageText = "macOS didn't make the change for: \(failures.joined(separator: ", "))"
                alert.informativeText = "You can do it by hand: select a file in Finder, choose File › Get Info, pick Lean Sheets under “Open with”, then click Change All."
            }
            alert.runModal()
        }
    }
}

enum MainMenu {
    static func build() -> NSMenu {
        let main = NSMenu()
        let appName = "Lean Sheets"

        let app = submenu(main, appName)
        app.addItem(withTitle: "About \(appName)", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Open CSV and Excel Files with \(appName)", action: #selector(AppDelegate.makeDefaultApp(_:)), keyEquivalent: "")
        app.addItem(.separator())
        let services = NSMenu()
        app.addItem(withTitle: "Services", action: nil, keyEquivalent: "").submenu = services
        NSApp.servicesMenu = services
        app.addItem(.separator())
        app.addItem(withTitle: "Hide \(appName)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        item(app, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit \(appName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let file = submenu(main, "File")
        file.addItem(withTitle: "New", action: #selector(NSDocumentController.newDocument(_:)), keyEquivalent: "n")
        file.addItem(withTitle: "Open…", action: #selector(NSDocumentController.openDocument(_:)), keyEquivalent: "o")
        let recent = NSMenu(title: "Open Recent")
        recent.addItem(withTitle: "Clear Menu", action: #selector(NSDocumentController.clearRecentDocuments(_:)), keyEquivalent: "")
        file.addItem(withTitle: "Open Recent", action: nil, keyEquivalent: "").submenu = recent
        file.addItem(.separator())
        file.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        file.addItem(withTitle: "Save", action: #selector(NSDocument.save(_:)), keyEquivalent: "s")
        item(file, "Save As…", #selector(NSDocument.saveAs(_:)), "s", [.command, .shift])
        file.addItem(withTitle: "Revert to Saved", action: #selector(NSDocument.revertToSaved(_:)), keyEquivalent: "")

        let edit = submenu(main, "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        item(edit, "Redo", Selector(("redo:")), "z", [.command, .shift])
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Fill Down", action: #selector(GridView.fillDown(_:)), keyEquivalent: "d")
        edit.addItem(withTitle: "Fill Right", action: #selector(GridView.fillRight(_:)), keyEquivalent: "r")
        edit.addItem(.separator())
        let find = NSMenu(title: "Find")
        find.addItem(withTitle: "Find…", action: #selector(SheetWindowController.focusSearch(_:)), keyEquivalent: "f")
        item(find, "Find and Replace…", #selector(SheetWindowController.findAndReplace(_:)), "f", [.command, .option])
        find.addItem(withTitle: "Find Next", action: #selector(SheetWindowController.findNext(_:)), keyEquivalent: "g")
        item(find, "Find Previous", #selector(SheetWindowController.findPrevious(_:)), "g", [.command, .shift])
        find.addItem(withTitle: "Use Selection for Find", action: #selector(SheetWindowController.useSelectionForFind(_:)), keyEquivalent: "e")
        edit.addItem(withTitle: "Find", action: nil, keyEquivalent: "").submenu = find

        let table = submenu(main, "Table")
        item(table, "Insert Row Above", #selector(SheetWindowController.insertRowAbove(_:)), String(UnicodeScalar(NSUpArrowFunctionKey)!), [.command, .option])
        item(table, "Insert Row Below", #selector(SheetWindowController.insertRowBelow(_:)), String(UnicodeScalar(NSDownArrowFunctionKey)!), [.command, .option])
        item(table, "Insert Column Before", #selector(SheetWindowController.insertColumnBefore(_:)), String(UnicodeScalar(NSLeftArrowFunctionKey)!), [.command, .option])
        item(table, "Insert Column After", #selector(SheetWindowController.insertColumnAfter(_:)), String(UnicodeScalar(NSRightArrowFunctionKey)!), [.command, .option])
        table.addItem(.separator())
        item(table, "Delete Rows", #selector(SheetWindowController.deleteRows(_:)), String(UnicodeScalar(NSBackspaceCharacter)!), [.command, .option])
        table.addItem(withTitle: "Delete Columns", action: #selector(SheetWindowController.deleteColumns(_:)), keyEquivalent: "")
        table.addItem(.separator())
        table.addItem(withTitle: "Sort Ascending", action: #selector(SheetWindowController.sortAscending(_:)), keyEquivalent: "")
        table.addItem(withTitle: "Sort Descending", action: #selector(SheetWindowController.sortDescending(_:)), keyEquivalent: "")

        let format = submenu(main, "Format")
        format.addItem(withTitle: "Bold", action: #selector(SheetWindowController.toggleBold(_:)), keyEquivalent: "b")
        format.addItem(withTitle: "Italic", action: #selector(SheetWindowController.toggleItalic(_:)), keyEquivalent: "i")
        format.addItem(withTitle: "Underline", action: #selector(SheetWindowController.toggleUnderline(_:)), keyEquivalent: "u")
        item(format, "Strikethrough", #selector(SheetWindowController.toggleStrikethrough(_:)), "x", [.command, .shift])
        format.addItem(.separator())
        format.addItem(withTitle: "Show Fonts", action: #selector(SheetWindowController.showFonts(_:)), keyEquivalent: "t")

        let view = submenu(main, "View")
        view.addItem(withTitle: "Zoom In", action: #selector(SheetWindowController.zoomIn(_:)), keyEquivalent: "+")
        view.addItem(withTitle: "Zoom Out", action: #selector(SheetWindowController.zoomOut(_:)), keyEquivalent: "-")
        view.addItem(withTitle: "Actual Size", action: #selector(SheetWindowController.actualSize(_:)), keyEquivalent: "0")
        view.addItem(.separator())
        item(view, "Show Assistant", #selector(SheetWindowController.toggleAssistant(_:)), "a", [.command, .shift])
        view.addItem(.separator())
        item(view, "Show Toolbar", #selector(NSWindow.toggleToolbarShown(_:)), "t", [.command, .option])
        view.addItem(withTitle: "Customize Toolbar…", action: #selector(NSWindow.runToolbarCustomizationPalette(_:)), keyEquivalent: "")

        let window = submenu(main, "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        window.addItem(.separator())
        window.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        NSApp.windowsMenu = window

        let help = submenu(main, "Help")
        NSApp.helpMenu = help
        return main
    }

    private static func submenu(_ main: NSMenu, _ title: String) -> NSMenu {
        let menu = NSMenu(title: title)
        main.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
        return menu
    }

    private static func item(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String, _ mods: NSEvent.ModifierFlags) {
        let i = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        i.keyEquivalentModifierMask = mods
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
