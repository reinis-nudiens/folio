import AppKit
import FolioCore
import SwiftUI

enum FolioPalette {
    static func ns(_ hex: String) -> NSColor {
        let value = Int(hex, radix: 16) ?? 0x292537
        return NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255,
                       green: CGFloat((value >> 8) & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
    }

    static func color(_ hex: String) -> Color { Color(nsColor: ns(hex)) }

    static let paperNS = ns("FFFFFF")
    static let inkNS = ns("292537")
    static let mutedNS = ns("746F82")
    static let accentNS = ns("6347A8")
    static let selectionNS = ns("EDE6FA")
    static let lineNS = ns("E4E0EB")
    static let gridNS = ns("EDEAF1")
    static let headerNS = ns("F8F7FA")
    static let ink = Color(nsColor: inkNS)
    static let muted = Color(nsColor: mutedNS)
    static let accent = Color(nsColor: accentNS)
    static let selection = Color(nsColor: selectionNS)
    static let line = Color(nsColor: lineNS)
    static let sidebar = color("F5F2F9")
    static let canvas = color("FCFBFD")
    static let green = color("418065")
}

@MainActor
struct WorkspaceView: View {
    @ObservedObject var workspace: Workspace
    @State private var content = ""
    @State private var target = ""
    @State private var find = ""
    @FocusState private var formulaFocused: Bool
    @FocusState private var findFocused: Bool

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 252)
            Rectangle().fill(FolioPalette.line).frame(width: 1)
            VStack(spacing: 0) {
                heading
                rule
                tools
                rule
                formula
                rule
                SheetGrid(workspace: workspace)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("Workbook cells")
                rule
                sheetTabs
                rule
                status
            }
            .background(FolioPalette.canvas)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(FolioPalette.sidebar)
        .foregroundStyle(FolioPalette.ink)
        .tint(FolioPalette.accent)
        .preferredColorScheme(.light)
        .task(id: workspace.googleCredentialsRequest) { await workspace.loadGoogleCredentials() }
        .onAppear(perform: loadFormula)
        .onChange(of: workspace.selection) { loadFormula() }
        .onChange(of: workspace.activeID) { loadFormula() }
        .onChange(of: workspace.sheetID) { loadFormula() }
        .onChange(of: workspace.cell.input) { loadFormula() }
        .onChange(of: workspace.showFind) {
            if workspace.showFind { findFocused = true }
            else { workspace.requestFocus() }
        }
        .sheet(item: $workspace.dialog) { dialog in
            dialogView(dialog)
                .tint(FolioPalette.accent)
                .foregroundStyle(FolioPalette.ink)
                .preferredColorScheme(.light)
        }
        .alert("Folio", isPresented: Binding(
            get: { workspace.error != nil },
            set: { if !$0 { workspace.error = nil } }
        )) {
            Button("OK") { workspace.error = nil }
        } message: { Text(workspace.error ?? "") }
    }

    private var rule: some View { Rectangle().fill(FolioPalette.line).frame(height: 1) }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer().frame(height: 44)
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10).fill(FolioPalette.accent)
                    Image(systemName: "tablecells")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: 33, height: 33)
                Text("Folio").font(.system(size: 23, weight: .semibold))
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 25)

            HStack {
                sectionTitle("WORKBOOKS")
                Spacer()
                icon("plus", label: "New workbook") { workspace.createWorkbook() }
            }
            .frame(height: 24)
            .padding(.horizontal, 16)

            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(workspace.items.filter { $0.link == nil }) { item in
                            navigationRow(item)
                        }
                        DownloadsSidebar(workspace: workspace)
                        GoogleSidebar(workspace: workspace)
                            .id("google-sheets")
                    }
                    .padding(.horizontal, 10)
                }
                .scrollIndicators(.never)
                .onChange(of: workspace.googleLinkRequest) {
                    if workspace.googleLinkRequest != nil { reader.scrollTo("google-sheets", anchor: .top) }
                }
            }

            Divider().overlay(FolioPalette.line).padding(.horizontal, 12)
            GoogleAccountMenu(workspace: workspace)
                .padding(15)
        }
        .background(FolioPalette.sidebar)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .semibold))
            .tracking(1.05)
            .foregroundStyle(FolioPalette.muted)
    }

    private func navigationRow(_ item: LibraryItem) -> some View {
        let chosen = workspace.activeID == item.id
        return Button {
            formulaFocused = false
            workspace.activate(item.id)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: item.link == nil ? "tablecells" : "sheet")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 16)
                Text(item.workbook.title)
                    .font(.system(size: 13, weight: chosen ? .semibold : .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .frame(height: 33)
            .foregroundStyle(chosen ? FolioPalette.accent : FolioPalette.ink.opacity(0.85))
            .background(chosen ? FolioPalette.selection : Color.clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .contextMenu {
            Button("Duplicate") { workspace.activate(item.id); workspace.duplicateWorkbook() }
            if item.link == nil {
                Button("Rename…") { workspace.activate(item.id); workspace.dialog = .renameWorkbook }
            }
            Divider()
            Button("Remove from Library…") { workspace.activate(item.id); workspace.dialog = .removeWorkbook }
        }
    }

    private var heading: some View {
        HStack(alignment: .bottom, spacing: 14) {
            VStack(alignment: .leading, spacing: 7) {
                Label(workspace.googleReadOnly ? "Google Sheets · View only" : (workspace.linked ? "Google Sheets" : "On this Mac"),
                      systemImage: workspace.linked ? "link" : "internaldrive")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(FolioPalette.muted)
                Text(workspace.workbook.title)
                    .font(.system(size: 28, weight: .semibold))
                    .tracking(-0.7)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 8)
            control("Open file", symbol: "folder", prominent: false) { workspace.openPanel() }
            if workspace.linked {
                control(workspace.googleEdits == 0 ? "Refresh from Google" : "Sync changes",
                        symbol: "arrow.clockwise", prominent: true) { workspace.syncGoogle() }
            } else {
                control("Open Google link", symbol: "link", prominent: true) { workspace.showGoogleLink() }
            }
        }
        .disabled(workspace.busy != nil)
        .padding(.top, 34)
        .padding(.bottom, 16)
        .padding(.horizontal, 23)
    }

    private var tools: some View {
        HStack(spacing: 4) {
            icon("arrow.uturn.backward", label: "Undo", enabled: workspace.canUndo) { workspace.undo() }
            icon("arrow.uturn.forward", label: "Redo", enabled: workspace.canRedo) { workspace.redo() }
            separator
            icon("bold", label: "Bold", enabled: !workspace.linked, active: workspace.cell.style.bold) {
                let next = !workspace.cell.style.bold
                workspace.format { $0.bold = next }
            }
            icon("italic", label: "Italic", enabled: !workspace.linked, active: workspace.cell.style.italic) {
                let next = !workspace.cell.style.italic
                workspace.format { $0.italic = next }
            }
            Menu {
                Button("Automatic") { workspace.format { $0.alignment = .automatic } }
                Button("Left") { workspace.format { $0.alignment = .left } }
                Button("Center") { workspace.format { $0.alignment = .center } }
                Button("Right") { workspace.format { $0.alignment = .right } }
            } label: { toolLabel("text.alignleft", arrow: true) }
            .folioMenu("Cell alignment")
            .disabled(workspace.linked)

            Menu {
                Button("No Fill") { workspace.format { $0.fill = nil } }
                Button("Lavender") { workspace.format { $0.fill = "F0ECFB" } }
                Button("Mint") { workspace.format { $0.fill = "EBF7F1" } }
                Button("Peach") { workspace.format { $0.fill = "FCECE5" } }
                Button("Lemon") { workspace.format { $0.fill = "FCF3CE" } }
                Button("Gray") { workspace.format { $0.fill = "F2F1F4" } }
            } label: { toolLabel("paintpalette", arrow: true) }
            .folioMenu("Cell fill")
            .disabled(workspace.linked)

            separator
            Menu {
                ForEach(NumberStyle.allCases, id: \.self) { style in
                    Button(style.title) { workspace.format { $0.number = style } }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "number").font(.system(size: 11, weight: .medium))
                    Text(workspace.cell.style.number.title).font(.system(size: 12, weight: .medium))
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                }
                .padding(.horizontal, 6)
            }
            .folioMenu("Number format")
            .disabled(workspace.linked)

            separator
            Menu {
                ForEach(["SUM", "AVERAGE", "MIN", "MAX", "COUNT", "IF", "ROUND"], id: \.self) { function in
                    Button(function) {
                        content = "=\(function)("
                        formulaFocused = true
                    }
                }
            } label: { toolLabel("sum", arrow: true) }
            .folioMenu("Insert function")
            Spacer(minLength: 0)
            if workspace.showFind {
                TextField("Find a cell or value", text: $find)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .frame(width: 166)
                    .focused($findFocused)
                    .onSubmit { workspace.seek(find) }
                    .onExitCommand { workspace.showFind = false }
                icon("xmark", label: "Close find") { workspace.showFind = false }
            } else {
                icon("magnifyingglass", label: "Find") { workspace.showFind = true }
            }
        }
        .frame(height: 43)
        .padding(.horizontal, 15)
        .disabled(workspace.busy != nil)
        .background(FolioPalette.canvas)
    }

    private var formula: some View {
        HStack(spacing: 0) {
            TextField("Cell", text: $target)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .textFieldStyle(.plain)
                .multilineTextAlignment(.center)
                .foregroundStyle(FolioPalette.accent)
                .padding(.horizontal, 4)
                .frame(width: 80, height: 35)
                .accessibilityLabel("Cell address")
                .onSubmit {
                    if let address = Address(target.trimmingCharacters(in: .whitespacesAndNewlines)), workspace.sheet.contains(address) {
                        workspace.select(CellRange(address), scroll: true)
                    }
                    target = workspace.selection.name
                    workspace.requestFocus()
                }
            Rectangle().fill(FolioPalette.line).frame(width: 1, height: 20)
            Text("ƒx")
                .font(.system(size: 15, weight: .medium, design: .serif).italic())
                .foregroundStyle(FolioPalette.muted)
                .padding(.horizontal, 13)
                .accessibilityHidden(true)
            TextField("Enter a value or formula", text: $content)
                .font(.system(size: 12, design: .monospaced))
                .textFieldStyle(.plain)
                .focused($formulaFocused)
                .accessibilityLabel("Formula bar")
                .disabled(workspace.googleReadOnly)
                .onSubmit {
                    workspace.setText(content, at: workspace.selection.anchor)
                    formulaFocused = false
                    workspace.requestFocus()
                }
                .onExitCommand {
                    loadFormula()
                    formulaFocused = false
                    workspace.requestFocus()
                }
                .padding(.trailing, 15)
        }
        .frame(height: 35)
        .background(Color.white)
        .disabled(workspace.busy != nil)
    }

    private var sheetTabs: some View {
        HStack(spacing: 0) {
            icon("plus", label: "Add sheet", enabled: !workspace.linked) { workspace.addSheet() }
                .padding(.horizontal, 8)
            Rectangle().fill(FolioPalette.line).frame(width: 1, height: 20)
            ScrollView(.horizontal) {
                HStack(spacing: 2) {
                    ForEach(workspace.workbook.sheets) { sheet in
                        let selected = sheet.id == workspace.sheetID
                        Button {
                            formulaFocused = false
                            workspace.switchSheet(sheet.id)
                        } label: {
                            Text(sheet.name)
                                .lineLimit(1)
                                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                                .foregroundStyle(selected ? FolioPalette.accent : FolioPalette.muted)
                                .padding(.horizontal, 13)
                                .frame(height: 29)
                                .background(selected ? FolioPalette.selection : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .contextMenu {
                            if !workspace.linked {
                                Button("Rename Sheet…") { workspace.switchSheet(sheet.id); workspace.dialog = .renameSheet }
                                Button("Delete Sheet…") { workspace.switchSheet(sheet.id); workspace.dialog = .removeSheet }
                                    .disabled(workspace.workbook.sheets.count <= 1)
                            }
                        }
                    }
                }
                .padding(.horizontal, 6)
            }
            .scrollIndicators(.never)
            Menu {
                Button("Export as Excel (.xlsx)…") { workspace.export("xlsx") }
                Button("Export This Sheet as CSV…") { workspace.export("csv") }
                Button("Export as Folio Workbook…") { workspace.export("folio") }
                Divider()
                if workspace.linked {
                    Button("View in Google Sheets") { workspace.viewInGoogle() }
                } else {
                    Button("Add 100 Rows") { workspace.resizeSheet(addRows: 100) }
                        .disabled(workspace.sheet.rowCount >= Address.rowLimit)
                    Button("Add 10 Columns") { workspace.resizeSheet(addColumns: 10) }
                        .disabled(workspace.sheet.columnCount >= Address.columnLimit)
                }
            } label: { toolLabel("ellipsis") }
            .folioMenu("Workbook actions")
            .padding(.horizontal, 9)
        }
        .frame(height: 40)
        .background(FolioPalette.canvas)
        .disabled(workspace.busy != nil)
    }

    private var status: some View {
        HStack(spacing: 7) {
            if let busy = workspace.busy {
                ProgressView().controlSize(.small)
                Text(busy)
            } else {
                Image(systemName: workspace.saveIssue ? "exclamationmark.circle" : (workspace.linked ? "link" : "checkmark.circle"))
                    .foregroundStyle(workspace.saveIssue ? .orange : (workspace.linked ? FolioPalette.accent : FolioPalette.green))
                if workspace.saveIssue { Text("Local save unavailable") }
                else if workspace.linked {
                    let edits = workspace.googleEdits
                    if edits > 0 { Text("\(edits) \(edits == 1 ? "edit" : "edits") to sync") }
                    else if let sync = workspace.item.link?.lastSync { Text("Synced " + sync.formatted(.relative(presentation: .named))) }
                } else { Text("Saved on this Mac") }
            }

            Spacer()
            if let notice = workspace.notice { Text(notice).lineLimit(1) }
            if workspace.selection.count > 1 {
                Text("\(workspace.selection.count.formatted()) selected")
                    .monospacedDigit()
            }
            Text("\(workspace.sheet.rowCount.formatted()) rows  ·  \(workspace.sheet.columnCount) columns")
                .monospacedDigit()
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(FolioPalette.muted)
        .padding(.horizontal, 15)
        .frame(height: 29)
        .background(FolioPalette.canvas)
    }

    private var separator: some View {
        Rectangle().fill(FolioPalette.line).frame(width: 1, height: 17).padding(.horizontal, 5)
    }

    private func control(_ title: String, symbol: String, prominent: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(prominent ? .white : FolioPalette.ink)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(prominent ? FolioPalette.accent : .white, in: RoundedRectangle(cornerRadius: 7))
                .overlay {
                    RoundedRectangle(cornerRadius: 7).strokeBorder(prominent ? .clear : FolioPalette.line, lineWidth: 1)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(FolioPress())
    }

    private func icon(
        _ symbol: String, label: String, enabled: Bool = true, active: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 27, height: 27)
                .foregroundStyle(active ? FolioPalette.accent : FolioPalette.ink.opacity(enabled ? 0.8 : 0.29))
                .background(active ? FolioPalette.selection : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(FolioPress())
        .disabled(!enabled)
        .help(label)
        .accessibilityLabel(label)
    }

    private func toolLabel(_ symbol: String, arrow: Bool = false) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium))
            if arrow { Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)) }
        }
        .frame(height: 26)
        .padding(.horizontal, 5)
    }

    private func loadFormula() {
        target = workspace.selection.name
        content = workspace.cell.input?.editorText ?? ""
    }

    @ViewBuilder
    private func dialogView(_ dialog: Workspace.Dialog) -> some View {
        switch dialog {
        case .googleConflicts:
            GoogleConflictDialog(workspace: workspace)
        case .renameWorkbook:
            RenameDialog(title: "Rename workbook", initial: workspace.workbook.title) {
                workspace.dialog = nil
                workspace.renameWorkbook($0)
            } cancel: { workspace.dialog = nil }
        case .renameSheet:
            RenameDialog(title: "Rename sheet", initial: workspace.sheet.name) {
                workspace.dialog = nil
                workspace.renameSheet($0)
            } cancel: { workspace.dialog = nil }
        case .removeWorkbook:
            removal(title: "Remove workbook?", detail: "“\(workspace.workbook.title)” will be removed from this Mac’s Folio library.") {
                workspace.removeWorkbook()
            }
        case .removeSheet:
            removal(title: "Delete sheet?", detail: "“\(workspace.sheet.name)” will be removed from this workbook.") {
                workspace.removeSheet()
            }
        }
    }

    private func removal(title: String, detail: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(title).font(.system(size: 20, weight: .semibold))
            Text(detail).foregroundStyle(FolioPalette.muted)
            HStack {
                Spacer()
                Button("Cancel") { workspace.dialog = nil }.keyboardShortcut(.cancelAction)
                Button("Remove", role: .destructive) { workspace.dialog = nil; action() }
            }
        }
        .padding(24)
        .frame(width: 365)
    }
}

private struct FolioPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.70 : 1)
    }
}

private extension View {
    func folioMenu(_ label: String) -> some View {
        menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .foregroundStyle(FolioPalette.ink)
            .accessibilityLabel(label)
            .help(label)
    }
}

private struct RenameDialog: View {
    let title: String
    @State var initial: String
    let apply: (String) -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.system(size: 20, weight: .semibold))
            TextField("Name", text: $initial).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Save") { apply(initial) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(initial.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 360)
    }
}
