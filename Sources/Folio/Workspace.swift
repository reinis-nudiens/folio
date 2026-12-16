import AppKit
import FolioCore
import SwiftUI
import UniformTypeIdentifiers

struct LibraryItem: Identifiable, Codable, Equatable {
    var workbook: Workbook
    var link: GoogleLink?
    var lastOpened: Date?
    var id: UUID { workbook.id }
}

private extension WorkbookFormat {
    var contentType: UTType? {
        switch self {
        case .xlsx: return UTType("org.openxmlformats.spreadsheetml.sheet")
        case .csv: return .commaSeparatedText
        case .tsv: return .tabSeparatedText
        case .folio: return UTType(exportedAs: "com.folio.workbook", conformingTo: .data)
        }
    }
}

@MainActor
final class Workspace: ObservableObject {
    @Published private(set) var items: [LibraryItem]
    @Published private(set) var activeID: UUID
    @Published private(set) var sheetID: UUID
    @Published private(set) var selection = CellRange(Address(0, 0))
    @Published private(set) var surface = UUID()
    @Published private(set) var reveal = UUID()
    @Published private(set) var focusGrid = UUID()
    @Published private(set) var busy: String? {
        didSet {
            if oldValue != nil, busy == nil, !pendingFiles.isEmpty {
                Task { openNextFile() }
            }
        }
    }
    @Published private(set) var saveIssue = false
    @Published private(set) var notice: String?
    @Published private(set) var googleChange = UUID()
    @Published private(set) var googleConflicts: [GoogleConflict] = []
    @Published private(set) var googleLinkRequest: UUID?
    @Published private(set) var googleError: String?
    @Published private(set) var googleCredentials: GoogleCredentials = .checking
    @Published private(set) var googleCredentialsRequest = UUID()
    @Published private(set) var settingFileDefaults = false
    @Published var dialog: Dialog?
    @Published var showFind = false
    @Published var error: String?

    enum Dialog: String, Identifiable {
        case googleConflicts, renameWorkbook, renameSheet, removeWorkbook, removeSheet
        var id: Self { self }
    }

    enum GoogleCredentials {
        case checking, ready, unavailable
    }

    private struct SavedLibrary: Codable {
        var items: [LibraryItem]
        var active: UUID
    }

    private struct Revision {
        var workbook: Workbook
        var sheet: UUID
        var selection: CellRange
    }

    private var undoHistory: [UUID: [Revision]] = [:]
    private var redoHistory: [UUID: [Revision]] = [:]
    private var persistenceURL: URL
    private var pendingFiles: [URL] = []
    private var canWriteLibrary = true
    private let account = GoogleAccount()
    private var pendingCount = 0
    private var authTask: Task<Void, Never>?
    private var conflictChoices: [GoogleCellLocation: GoogleConflictChoice] = [:]
    private(set) var engine: FormulaEngine

    init(storage: URL? = nil, loadExamples: Bool = true) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        persistenceURL = storage ?? support.appendingPathComponent("Folio/Library.json")
        let loaded: SavedLibrary?
        if FileManager.default.fileExists(atPath: persistenceURL.path) {
            do {
                loaded = try JSONDecoder().decode(SavedLibrary.self, from: Data(contentsOf: persistenceURL))
                guard let loaded, !loaded.items.isEmpty, Set(loaded.items.map(\.id)).count == loaded.items.count,
                      loaded.items.allSatisfy({ $0.workbook.hasValidGrid }) else {
                    throw FolioError.message("The workbook library is empty.")
                }
            } catch {
                let fallback = LibraryItem(workbook: Workbook(title: "Untitled workbook"))
                items = [fallback]
                activeID = fallback.id
                sheetID = fallback.workbook.sheets[0].id
                engine = FormulaEngine(fallback.workbook)
                canWriteLibrary = false
                saveIssue = true
                self.error = "Folio couldn’t read its saved library. The library file is preserved. Export new workbooks to keep their changes."
                return
            }
        } else { loaded = nil }
        let records = loaded?.items ?? (loadExamples ? ExampleWorkbooks.all() : [LibraryItem(workbook: Workbook(title: "Untitled workbook"))])
        let first = records.first { $0.id == loaded?.active } ?? records[0]
        items = records
        activeID = first.id
        sheetID = first.workbook.sheets[0].id
        engine = FormulaEngine(first.workbook)
        pendingCount = first.link?.edits(in: first.workbook).count ?? 0
        if loaded == nil, loadExamples {
            selection = CellRange(Address(6, 4))
        }
    }

    var item: LibraryItem { items.first { $0.id == activeID } ?? items[0] }
    var workbook: Workbook { item.workbook }
    var sheet: Sheet { workbook.sheets.first { $0.id == sheetID } ?? workbook.sheets[0] }
    var cell: Cell { sheet[selection.anchor] }
    var linked: Bool { item.link != nil }
    var googleReadOnly: Bool { item.link?.canEdit == false }
    var canUndo: Bool { busy == nil && !googleReadOnly && !(undoHistory[activeID]?.isEmpty ?? true) }
    var canRedo: Bool { busy == nil && !googleReadOnly && !(redoHistory[activeID]?.isEmpty ?? true) }
    var googleConfigured: Bool { account.hasClient }
    var googleSignedIn: Bool { account.signedIn }
    var googleCanBrowse: Bool { account.canBrowseDrive }
    var signingIn: Bool { authTask != nil }
    var googleEdits: Int { pendingCount }

    func display(_ address: Address, in sheet: Sheet) -> String {
        let cell = sheet[address]
        if let formatted = cell.importedDisplay, item.link != nil {
            if googleEdits == 0 { return formatted }
            if case .formula = cell.input {
                let value = engine.value(address, in: sheet.id)
                if value == .error("#NAME?") || value == .error("#ERROR!") { return formatted }
                return value.display(cell.style.number)
            }
            return formatted
        }
        let value = engine.value(address, in: sheet.id)
        return value.display(cell.style.number)
    }

    func activate(_ id: UUID) {
        guard busy == nil, let index = items.firstIndex(where: { $0.id == id }) else { return }
        if items[index].link != nil { items[index].lastOpened = Date() }
        if id == activeID { persist(); return }
        let record = items[index]
        activeID = id
        sheetID = record.workbook.sheets[0].id
        selection = CellRange(Address(0, 0))
        engine = FormulaEngine(record.workbook)
        pendingCount = record.link?.edits(in: record.workbook).count ?? 0
        surface = UUID()
        notice = nil
        requestFocus()
        persist()
    }

    func switchSheet(_ id: UUID) {
        guard busy == nil, id != sheetID, workbook.sheets.contains(where: { $0.id == id }) else { return }
        sheetID = id
        selection = CellRange(Address(0, 0))
        surface = UUID()
        requestFocus()
    }

    func select(_ range: CellRange, scroll: Bool = false) {
        guard sheet.contains(range.anchor), sheet.contains(range.end) else { return }
        selection = range
        if scroll { reveal = UUID() }
    }

    func move(row: Int, column: Int, extend: Bool = false) {
        let current = extend ? selection.end : selection.anchor
        let target = Address(min(sheet.rowCount - 1, max(0, current.row + row)),
                             min(sheet.columnCount - 1, max(0, current.column + column)))
        select(extend ? CellRange(selection.anchor, target) : CellRange(target), scroll: true)
    }

    func requestFocus() { focusGrid = UUID() }

    func setText(_ text: String, at address: Address) {
        guard !googleReadOnly, sheet.contains(address) else { return }
        let input = CellInput(text)
        updateSheet { sheet in
            var cell = sheet[address]
            guard cell.input != input else { return }
            cell.input = input
            cell.importedDisplay = nil
            sheet[address] = cell
        }
    }

    func format(_ transform: (inout CellStyle) -> Void) {
        guard !linked else { return }
        let range = selection
        guard range.count <= 30_000 else { error = "Select up to 30,000 cells to format them together."; return }
        updateSheet { sheet in
            for row in range.rows {
                for column in range.columns {
                    let address = Address(row, column)
                    var cell = sheet[address]
                    transform(&cell.style)
                    sheet[address] = cell
                }
            }
        }
        requestFocus()
    }

    func clear() {
        guard !googleReadOnly else { return }
        let range = selection
        updateSheet { sheet in
            for key in Array(sheet.cells.keys) {
                guard let address = Address(key), range.contains(address) else { continue }
                var cell = sheet[address]
                cell.input = nil
                cell.importedDisplay = nil
                sheet[address] = cell
            }
        }
    }

    @discardableResult
    func copy() -> Bool {
        guard selection.count <= 200_000 else { error = "Select up to 200,000 cells to copy them."; return false }
        let rows = selection.rows.map { row in
            selection.columns.map { column in sheet[Address(row, column)].input?.editorText ?? "" }
        }
        let board = NSPasteboard.general
        board.clearContents()
        return board.setString(DelimitedText.format(rows, separator: "\t"), forType: .string)
    }

    func paste() {
        guard busy == nil, !googleReadOnly, let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        let rows = DelimitedText.parse(text, separator: "\t")
        let origin = Address(selection.rows.lowerBound, selection.columns.lowerBound)
        let width = rows.map(\.count).max() ?? 1
        let last = Address(origin.row + rows.count - 1, origin.column + width - 1)
        guard last.isValid, !linked || sheet.contains(last) else { error = "The pasted range is larger than this sheet."; return }
        updateSheet { sheet in
            if !linked {
                sheet.rowCount = max(sheet.rowCount, last.row + 1)
                sheet.columnCount = max(sheet.columnCount, last.column + 1)
            }
            for (row, fields) in rows.enumerated() {
                for (column, field) in fields.enumerated() {
                    let address = Address(origin.row + row, origin.column + column)
                    var cell = sheet[address]
                    let input = CellInput(field)
                    if cell.input == input { continue }
                    cell.input = input
                    cell.importedDisplay = nil
                    sheet[address] = cell
                }
            }
        }
        select(CellRange(origin, last), scroll: true)
    }

    func seek(_ text: String) {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        if let address = Address(query), sheet.contains(address) {
            select(CellRange(address), scroll: true)
            return
        }
        let current = selection.anchor
        let sheet = self.sheet
        let candidates = sheet.cells.keys.compactMap(Address.init).sorted().filter {
            sheet[$0].input?.editorText.localizedCaseInsensitiveContains(query) == true ||
                display($0, in: sheet).localizedCaseInsensitiveContains(query)
        }
        guard let match = candidates.first(where: { $0 > current }) ?? candidates.first else {
            notice = "No matching cells"; return
        }
        notice = "\(candidates.count) \(candidates.count == 1 ? "match" : "matches") in \(sheet.name)"
        select(CellRange(match), scroll: true)
    }

    func createWorkbook() {
        guard busy == nil else { return }
        let used = Set(items.map { $0.workbook.title })
        let base = "Untitled workbook"
        var title = base
        var count = 2
        while used.contains(title) { title = "\(base) \(count)"; count += 1 }
        add(LibraryItem(workbook: Workbook(title: title)))
    }

    func duplicateWorkbook() {
        guard busy == nil else { return }
        var copy = workbook
        copy.id = UUID()
        copy.title += " Copy"
        for index in copy.sheets.indices {
            copy.sheets[index].id = UUID()
            copy.sheets[index].googleID = nil
        }
        add(LibraryItem(workbook: copy))
    }

    func renameWorkbook(_ text: String) {
        let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !linked, !title.isEmpty else { return }
        change { $0.title = title }
    }

    func removeWorkbook() {
        guard busy == nil else { return }
        let old = activeID
        if let replacement = items.first(where: { $0.id != old }) { activate(replacement.id) }
        else { createWorkbook() }
        items.removeAll { $0.id == old }
        undoHistory[old] = nil
        redoHistory[old] = nil
        persist()
    }

    func addSheet() {
        guard !linked else { return }
        let page = Sheet(name: workbook.availableSheetName("Sheet"))
        change { $0.sheets.append(page) }
        switchSheet(page.id)
    }

    func resizeSheet(addRows: Int = 0, addColumns: Int = 0) {
        guard !linked else { return }
        updateSheet { sheet in
            sheet.rowCount = min(Address.rowLimit, sheet.rowCount + addRows)
            sheet.columnCount = min(Address.columnLimit, sheet.columnCount + addColumns)
        }
    }

    func renameSheet(_ text: String) {
        let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !linked, title != sheet.name else { return }
        guard !title.isEmpty, title.count <= 31, !title.contains(where: { "[]:*?/\\".contains($0) }),
              !title.hasPrefix("'"), !title.hasSuffix("'") else {
            error = "Use a sheet name of 1 to 31 characters without Excel’s reserved characters."
            return
        }
        guard !workbook.sheets.contains(where: { $0.name.caseInsensitiveCompare(title) == .orderedSame && $0.id != sheetID }) else {
            error = "A sheet already uses that name."
            return
        }
        let identifier = sheetID
        let old = sheet.name
        change { workbook in
            for index in workbook.sheets.indices {
                if workbook.sheets[index].id == identifier { workbook.sheets[index].name = title }
                for key in Array(workbook.sheets[index].cells.keys) {
                    guard case .formula(let formula) = workbook.sheets[index].cells[key]?.input else { continue }
                    let adjusted = FormulaReferences.renamingSheet(old, to: title, in: formula)
                    if adjusted != formula {
                        workbook.sheets[index].cells[key]?.input = .formula(adjusted)
                        workbook.sheets[index].cells[key]?.importedDisplay = nil
                    }
                }
            }
        }
    }

    func removeSheet() {
        guard !linked, workbook.sheets.count > 1, let replacement = workbook.sheets.first(where: { $0.id != sheetID }) else { return }
        let old = sheetID
        change { $0.sheets.removeAll { $0.id == old } }
        switchSheet(replacement.id)
    }

    func undo() { restore(undoing: true) }
    func redo() { restore(undoing: false) }

    func openPanel() {
        guard busy == nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = WorkbookFormat.allCases.compactMap(\.contentType)
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Open workbook"
        panel.begin { [weak self] result in
            guard result == .OK else { return }
            Task { @MainActor in
                for url in panel.urls { self?.open(url) }
            }
        }
    }

    func open(_ url: URL) {
        pendingFiles.append(url)
        openNextFile()
    }

    private func openNextFile() {
        guard busy == nil, !pendingFiles.isEmpty else { return }
        let url = pendingFiles.removeFirst()
        busy = "Opening \(url.lastPathComponent)…"
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try WorkbookFiles.open(url) }
            }.value
            busy = nil
            switch result {
            case .success(var workbook):
                workbook.id = UUID()
                for index in workbook.sheets.indices { workbook.sheets[index].googleID = nil }
                add(LibraryItem(workbook: workbook))
                notice = "Opened \(url.lastPathComponent)"
            case .failure(let failure):
                error = failure.localizedDescription
            }
        }
    }

    func makeDefaultSpreadsheetApp() {
        guard !settingFileDefaults else { return }
        settingFileDefaults = true
        Task {
            defer { settingFileDefaults = false }
            let application = Bundle.main.bundleURL.resolvingSymlinksInPath()
            let system = NSWorkspace.shared
            var failures: [String] = []
            for format in WorkbookFormat.allCases {
                guard let type = format.contentType else { failures.append(format.rawValue); continue }
                do {
                    if system.urlForApplication(toOpen: type)?.resolvingSymlinksInPath().path != application.path {
                        try await system.setDefaultApplication(at: application, toOpen: type)
                    }
                    guard system.urlForApplication(toOpen: type)?.resolvingSymlinksInPath().path == application.path else {
                        failures.append(format.rawValue)
                        continue
                    }
                } catch {
                    failures.append(format.rawValue)
                }
            }
            if failures.isEmpty {
                notice = "Folio is the default for XLSX, CSV, TSV, and Folio files"
            } else {
                error = "macOS couldn’t set this copy of Folio as the default for " + failures.map { "." + $0 }.joined(separator: ", ") + "."
            }
        }
    }

    func export(_ ext: String) {
        guard busy == nil else { return }
        let workbook = self.workbook
        let sheet = self.sheet
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: ext) ?? .data]
        panel.nameFieldStringValue = "\(ext == "csv" ? sheet.name : workbook.title).\(ext)"
        panel.canCreateDirectories = true
        panel.prompt = "Export"
        panel.begin { [weak self] result in
            guard result == .OK, let url = panel.url else { return }
            Task { @MainActor in
                do {
                    try WorkbookFiles.save(workbook, sheet: sheet, to: url)
                    self?.notice = "Exported \(url.lastPathComponent)"
                } catch { self?.error = error.localizedDescription }
            }
        }
    }

    func loadGoogleCredentials() async {
        guard googleCredentials == .checking else { return }
        do {
            try await account.loadSavedCredentials()
            googleCredentials = .ready
            googleChange = UUID()
        } catch is CancellationError {
        } catch {
            googleCredentials = .unavailable
            googleError = error.localizedDescription
        }
    }

    func retryGoogleCredentials() {
        guard googleCredentials == .unavailable else { return }
        googleCredentials = .checking
        googleError = nil
        googleCredentialsRequest = UUID()
    }

    func configureGoogle() {
        guard googleCredentials == .ready, !signingIn, busy == nil else { return }
        googleError = nil
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.prompt = "Add OAuth client"
        panel.begin { [weak self] result in
            guard result == .OK, let url = panel.url, let self else { return }
            Task { @MainActor in
                do {
                    try self.account.configure(url)
                    self.googleChange = UUID()
                } catch { self.googleError = error.localizedDescription }
            }
        }
    }

    func signInGoogle(includeDrive: Bool = true) {
        guard !signingIn, busy == nil else { return }
        googleError = nil
        authTask = Task {
            defer { authTask = nil; googleChange = UUID() }
            do { try await account.signIn(includeDrive: includeDrive) }
            catch is CancellationError {}
            catch { self.googleError = error.localizedDescription }
        }
        googleChange = UUID()
    }

    func cancelSignIn() { authTask?.cancel() }

    func signOutGoogle() {
        guard !signingIn, busy == nil else { return }
        googleError = nil
        do { try account.signOut(); googleChange = UUID() }
        catch { self.googleError = error.localizedDescription }
    }

    func showGoogleLink() {
        guard busy == nil else { return }
        googleError = nil
        googleLinkRequest = UUID()
    }

    func hideGoogleLink() {
        guard googleLinkRequest != nil else { return }
        googleLinkRequest = nil
        googleError = nil
    }

    var cachedGoogleSheets: [LibraryItem] {
        items.filter { $0.link != nil }.sorted {
            ($0.lastOpened ?? $0.link?.lastSync ?? .distantPast) > ($1.lastOpened ?? $1.link?.lastSync ?? .distantPast)
        }
    }

    func googlePage(in collection: GoogleSheetCollection, title: String, pageToken: String? = nil) async throws -> GoogleSpreadsheetPage {
        guard account.canBrowseDrive else { throw GoogleDriveFailure.needsPermission }
        let client = GoogleDriveClient(accessToken: try await account.accessToken())
        return try await client.spreadsheets(in: collection, titlePrefix: title, pageToken: pageToken)
    }

    func openGoogle(_ text: String, canEdit: Bool? = nil) {
        guard busy == nil else { return }
        googleError = nil
        let id: String
        do { id = try GoogleSheetsClient.spreadsheetID(from: text) }
        catch { self.googleError = error.localizedDescription; return }
        if let index = items.firstIndex(where: { $0.link?.spreadsheetID == id }) {
            if let canEdit { items[index].link?.canEdit = canEdit }
            hideGoogleLink()
            activate(items[index].id)
            return
        }
        guard account.signedIn else {
            googleError = googleCredentials == .checking ? "Folio is still checking your Google credentials." : "Sign in to Google to open this spreadsheet."
            return
        }
        busy = "Opening Google workbook…"
        Task {
            defer { busy = nil }
            do {
                let client = GoogleSheetsClient(accessToken: try await account.accessToken())
                var (workbook, link) = try await client.fetch(id)
                link.canEdit = canEdit
                hideGoogleLink()
                busy = nil
                add(LibraryItem(workbook: workbook, link: link))
                notice = link.clipped ? "Showing supported grid tabs and cells within 10,000 rows × 256 columns" : "Opened from Google Sheets"
            } catch { self.googleError = error.localizedDescription }
        }
    }

    func syncGoogle() {
        googleConflicts = []
        conflictChoices = [:]
        syncGoogle(choices: [:])
    }

    func resolveGoogleConflicts(_ choices: [GoogleCellLocation: GoogleConflictChoice]) {
        guard !googleConflicts.isEmpty, googleConflicts.allSatisfy({ choices[$0.id] != nil }) else { return }
        let decisions = conflictChoices.merging(choices) { _, latest in latest }
        conflictChoices = [:]
        googleConflicts = []
        dialog = nil
        syncGoogle(choices: decisions)
    }

    func dismissGoogleConflicts() {
        googleConflicts = []
        conflictChoices = [:]
        dialog = nil
    }

    private func syncGoogle(choices: [GoogleCellLocation: GoogleConflictChoice]) {
        guard busy == nil, let link = item.link else { return }
        guard account.signedIn else {
            googleError = "Sign in to Google again to sync this workbook."
            return
        }
        let local = workbook
        let edits = link.edits(in: local)
        if link.canEdit == false && !edits.isEmpty {
            error = "Google lists this workbook as view only. You can export your pending edits or reopen it from Google Sheets after your access changes."
            return
        }
        busy = edits.isEmpty ? "Refreshing from Google Sheets…" : "Syncing with Google Sheets…"
        Task {
            defer { busy = nil }
            do {
                let client = GoogleSheetsClient(accessToken: try await account.accessToken())
                var (remote, newLink) = try await client.fetch(link.spreadsheetID, keeping: local)
                let plan = try link.plan(edits, against: remote, choices: choices)
                if !plan.conflicts.isEmpty {
                    conflictChoices = choices
                    googleConflicts = plan.conflicts
                    dialog = .googleConflicts
                    return
                }
                if !plan.pending.isEmpty {
                    try await client.push(plan.pending, spreadsheetID: link.spreadsheetID)
                    (remote, newLink) = try await client.fetch(link.spreadsheetID, keeping: remote)
                }
                guard let index = items.firstIndex(where: { $0.id == local.id }) else { return }
                let oldSheet = sheetID
                newLink.canEdit = link.canEdit
                items[index].workbook = remote
                items[index].link = newLink
                if !remote.sheets.contains(where: { $0.id == sheetID }) { sheetID = remote.sheets[0].id }
                if oldSheet != sheetID { surface = UUID() }
                if !sheet.contains(selection.anchor) || !sheet.contains(selection.end) { selection = CellRange(Address(0, 0)) }
                undoHistory[local.id] = nil
                redoHistory[local.id] = nil
                engine = FormulaEngine(remote)
                pendingCount = 0
                notice = plan.pending.isEmpty ? "Refreshed from Google Sheets" : "Synced with Google Sheets"
                persist()
            } catch let failure as GoogleDriveFailure where failure == .signInExpired {
                googleError = failure.localizedDescription
            } catch { self.error = error.localizedDescription }
        }
    }

    func viewInGoogle() {
        guard let id = item.link?.spreadsheetID,
              let url = URL(string: "https://docs.google.com/spreadsheets/d/\(id)/edit") else { return }
        NSWorkspace.shared.open(url)
    }

    private func add(_ record: LibraryItem) {
        items.append(record)
        activate(record.id)
    }

    private func updateSheet(_ apply: (inout Sheet) -> Void) {
        let id = sheetID
        change { workbook in
            guard let index = workbook.sheets.firstIndex(where: { $0.id == id }) else { return }
            apply(&workbook.sheets[index])
        }
    }

    private func revision() -> Revision { Revision(workbook: workbook, sheet: sheetID, selection: selection) }

    private func change(_ apply: (inout Workbook) -> Void) {
        guard busy == nil, let index = items.firstIndex(where: { $0.id == activeID }) else { return }
        let prior = revision()
        var edited = prior.workbook
        apply(&edited)
        guard edited != prior.workbook else { return }
        undoHistory[activeID] = Array((undoHistory[activeID, default: []] + [prior]).suffix(24))
        redoHistory[activeID] = nil
        items[index].workbook = edited
        engine = FormulaEngine(edited)
        pendingCount = item.link?.edits(in: edited).count ?? 0
        notice = nil
        persist()
    }

    private func restore(undoing: Bool) {
        guard busy == nil, !googleReadOnly, let index = items.firstIndex(where: { $0.id == activeID }) else { return }
        let current = revision()
        let previous: Revision?
        if undoing {
            previous = undoHistory[activeID]?.popLast()
            if previous != nil { redoHistory[activeID, default: []].append(current) }
        } else {
            previous = redoHistory[activeID]?.popLast()
            if previous != nil { undoHistory[activeID, default: []].append(current) }
        }
        guard let previous else { return }
        items[index].workbook = previous.workbook
        if sheetID != previous.sheet { surface = UUID() }
        sheetID = previous.sheet
        engine = FormulaEngine(previous.workbook)
        pendingCount = item.link?.edits(in: previous.workbook).count ?? 0
        select(previous.selection, scroll: true)
        requestFocus()
        persist()
    }

    private func persist() {
        guard canWriteLibrary else { return }
        do {
            try FileManager.default.createDirectory(at: persistenceURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(SavedLibrary(items: items, active: activeID)).write(to: persistenceURL, options: .atomic)
            saveIssue = false
        } catch {
            saveIssue = true
            notice = "Folio couldn’t save the library. Export a copy to keep your changes."
        }
    }
}
