import AppKit
import FolioCore
import SwiftUI

@MainActor
struct SheetGrid: NSViewRepresentable {
    @ObservedObject var workspace: Workspace

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = FolioPalette.paperNS
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.horizontalScrollElasticity = .none
        scroll.verticalScrollElasticity = .none
        let grid = GridView(workspace)
        scroll.documentView = grid
        NotificationCenter.default.addObserver(grid, selector: #selector(GridView.scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        (scroll.documentView as? GridView)?.refresh()
    }
}

@MainActor
final class GridView: NSView, NSTextFieldDelegate {
    private let workspace: Workspace
    private let top: CGFloat = 31
    private let left: CGFloat = 47
    private let rowHeight: CGFloat = 30
    private var offsets: [CGFloat] = []
    private var widths: [Int: Double] = [:]
    private var rows = 0
    private var columns = 0
    private var surface: UUID?
    private var reveal: UUID?
    private var focusToken: UUID?
    private var editor: NSTextField?
    private var editing: Address?
    private var dragging = false

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(_ workspace: Workspace) {
        self.workspace = workspace
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.table)
        setAccessibilityLabel("Spreadsheet grid")
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window, window.firstResponder == window || window.firstResponder == nil {
            window.makeFirstResponder(self)
        }
    }

    func refresh() {
        let sheet = workspace.sheet
        if rows != sheet.rowCount || columns != sheet.columnCount || widths != sheet.widths {
            rows = sheet.rowCount
            columns = sheet.columnCount
            widths = sheet.widths
            offsets = [left]
            for column in 0..<columns { offsets.append(offsets[column] + sheet.width(column)) }
            setFrameSize(NSSize(width: offsets.last ?? left, height: top + CGFloat(rows) * rowHeight))
        }
        if surface != workspace.surface {
            let previous = surface
            surface = workspace.surface
            if previous != nil {
                finishEditor(commit: false)
                enclosingScrollView?.contentView.scroll(to: .zero)
                if let clip = enclosingScrollView?.contentView { enclosingScrollView?.reflectScrolledClipView(clip) }
            }
        }
        if reveal != workspace.reveal {
            reveal = workspace.reveal
            makeVisible(workspace.selection.end)
        }
        if focusToken != workspace.focusGrid {
            let previous = focusToken
            focusToken = workspace.focusGrid
            if previous != nil, editor == nil { window?.makeFirstResponder(self) }
        }
        setAccessibilityValue("\(sheet.name), \(workspace.selection.name), \(workspace.display(workspace.selection.anchor, in: sheet))")
        needsDisplay = true
    }

    @objc func scrolled() { needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        FolioPalette.paperNS.setFill()
        dirtyRect.fill()
        guard rows > 0, columns > 0 else { return }
        let visible = enclosingScrollView?.contentView.bounds ?? bounds
        let hot = workspace.selection
        let sheet = workspace.sheet
        let firstRow = max(0, min(rows - 1, Int((visible.minY + top - top) / rowHeight)))
        let lastRow = max(firstRow, min(rows - 1, Int((visible.maxY - top) / rowHeight)))
        let firstColumn = column(at: visible.minX + left) ?? 0
        let lastColumn = column(at: visible.maxX) ?? (columns - 1)

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: NSRect(x: visible.minX + left, y: visible.minY + top,
                                   width: max(0, visible.width - left), height: max(0, visible.height - top))).addClip()
        if firstColumn <= lastColumn {
            for row in firstRow...lastRow {
                for column in firstColumn...lastColumn {
                    let address = Address(row, column)
                    let cell = sheet[address]
                    let box = rect(address)
                    if let fill = cell.style.fill {
                        FolioPalette.ns(fill).setFill()
                        box.fill()
                    }
                    if hot.contains(address) {
                        FolioPalette.accentNS.withAlphaComponent(address == hot.anchor ? 0.075 : 0.11).setFill()
                        box.fill()
                    }
                }
            }

            FolioPalette.gridNS.setStroke()
            let gridlines = NSBezierPath()
            gridlines.lineWidth = 0.5
            for column in firstColumn...(lastColumn + 1) {
                let x = offsets[column] - 0.25
                gridlines.move(to: NSPoint(x: x, y: visible.minY + top))
                gridlines.line(to: NSPoint(x: x, y: min(bounds.maxY, visible.maxY)))
            }
            for row in firstRow...(lastRow + 1) {
                let y = top + CGFloat(row) * rowHeight - 0.25
                gridlines.move(to: NSPoint(x: visible.minX + left, y: y))
                gridlines.line(to: NSPoint(x: min(bounds.maxX, visible.maxX), y: y))
            }
            gridlines.stroke()

            for row in firstRow...lastRow {
                for column in firstColumn...lastColumn {
                    let address = Address(row, column)
                    guard editing != address else { continue }
                    let value = workspace.display(address, in: sheet)
                    if value.isEmpty { continue }
                    let cell = sheet[address]
                    var alignment: NSTextAlignment = .left
                    switch cell.style.alignment {
                    case .left: alignment = .left
                    case .center: alignment = .center
                    case .right: alignment = .right
                    case .automatic:
                        alignment = workspace.engine.value(address, in: sheet.id).isNumeric ? .right : .left
                    }
                    let weight: NSFont.Weight = cell.style.bold ? .semibold : .regular
                    let base = NSFont.systemFont(ofSize: 13, weight: weight)
                    let font = cell.style.italic ? NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask) : base
                    let color = cell.style.foreground.map(FolioPalette.ns) ?? FolioPalette.inkNS
                    drawText(value, in: rect(address).insetBy(dx: 10, dy: 0), font: font, color: color, alignment: alignment)
                }
            }
        }
        let start = rect(Address(hot.rows.lowerBound, hot.columns.lowerBound))
        let end = rect(Address(hot.rows.upperBound, hot.columns.upperBound))
        FolioPalette.accentNS.setStroke()
        let outline = NSBezierPath(rect: start.union(end).insetBy(dx: 0.85, dy: 0.85))
        outline.lineWidth = 1.7
        outline.stroke()
        NSGraphicsContext.restoreGraphicsState()

        drawHeaders(visible, selection: hot, firstRow: firstRow, lastRow: lastRow, firstColumn: firstColumn, lastColumn: lastColumn)
    }

    private func drawHeaders(
        _ visible: NSRect, selection: CellRange, firstRow: Int, lastRow: Int, firstColumn: Int, lastColumn: Int
    ) {
        let rowRail = NSRect(x: visible.minX, y: visible.minY, width: left, height: visible.height)
        let columnRail = NSRect(x: visible.minX, y: visible.minY, width: visible.width, height: top)
        FolioPalette.headerNS.setFill()
        rowRail.fill()
        columnRail.fill()
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        for row in firstRow...lastRow {
            let y = top + CGFloat(row) * rowHeight
            guard y + rowHeight > visible.minY + top else { continue }
            let frame = NSRect(x: visible.minX, y: y, width: left, height: rowHeight)
            header(String(row + 1), frame: frame, selected: selection.rows.contains(row), font: font)
        }

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: columnRail.insetBy(dx: 0, dy: 0).offsetBy(dx: left, dy: 0)).addClip()
        if firstColumn <= lastColumn {
            for column in firstColumn...lastColumn {
                let frame = NSRect(x: offsets[column], y: visible.minY, width: offsets[column + 1] - offsets[column], height: top)
                header(Address.columnName(column), frame: frame, selected: selection.columns.contains(column), font: font)
            }
        }
        NSGraphicsContext.restoreGraphicsState()

        FolioPalette.headerNS.setFill()
        NSRect(x: visible.minX, y: visible.minY, width: left, height: top).fill()
        FolioPalette.mutedNS.withAlphaComponent(0.65).setFill()
        let triangle = NSBezierPath()
        triangle.move(to: NSPoint(x: visible.minX + left - 12, y: visible.minY + top - 7))
        triangle.line(to: NSPoint(x: visible.minX + left - 5, y: visible.minY + top - 7))
        triangle.line(to: NSPoint(x: visible.minX + left - 5, y: visible.minY + top - 14))
        triangle.close()
        triangle.fill()
        FolioPalette.lineNS.setFill()
        NSRect(x: visible.minX, y: visible.minY + top - 0.5, width: visible.width, height: 0.5).fill()
        NSRect(x: visible.minX + left - 0.5, y: visible.minY, width: 0.5, height: visible.height).fill()
    }

    private func header(_ text: String, frame: NSRect, selected: Bool, font: NSFont) {
        if selected {
            FolioPalette.selectionNS.setFill()
            frame.fill()
        }
        FolioPalette.gridNS.setStroke()
        let border = NSBezierPath(rect: frame.insetBy(dx: 0.25, dy: 0.25))
        border.lineWidth = 0.5
        border.stroke()
        drawText(text, in: frame, font: font, color: selected ? FolioPalette.accentNS : FolioPalette.mutedNS, alignment: .center)
    }

    private func drawText(_ text: String, in box: NSRect, font: NSFont, color: NSColor, alignment: NSTextAlignment) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byTruncatingTail
        let line = text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        let attributed = NSAttributedString(string: line, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
        let height = ceil(attributed.size().height)
        let target = NSRect(x: box.minX, y: box.midY - height / 2, width: box.width, height: height + 1)
        attributed.draw(with: target, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private func rect(_ address: Address) -> NSRect {
        guard offsets.indices.contains(address.column + 1) else { return .zero }
        return NSRect(x: offsets[address.column], y: top + CGFloat(address.row) * rowHeight,
                      width: offsets[address.column + 1] - offsets[address.column], height: rowHeight)
    }

    private func column(at x: CGFloat) -> Int? {
        guard columns > 0, x >= left, x < offsets[columns] else { return nil }
        var start = 0
        var end = columns
        while end - start > 1 {
            let middle = (start + end) / 2
            if offsets[middle] <= x { start = middle } else { end = middle }
        }
        return start
    }

    private func makeVisible(_ address: Address) {
        guard let clip = enclosingScrollView?.contentView, !clip.bounds.isEmpty else { return }
        let target = rect(address)
        let visible = clip.bounds
        var origin = visible.origin
        if target.minX < visible.minX + left { origin.x = target.minX - left }
        else if target.maxX > visible.maxX { origin.x = target.maxX - visible.width }
        if target.minY < visible.minY + top { origin.y = target.minY - top }
        else if target.maxY > visible.maxY { origin.y = target.maxY - visible.height }
        if origin != visible.origin {
            clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: origin, size: visible.size)).origin)
            enclosingScrollView?.reflectScrolledClipView(clip)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard workspace.busy == nil else { return }
        finishEditor(commit: true)
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        let visible = enclosingScrollView?.contentView.bounds ?? bounds
        let row = Int(floor((point.y - top) / rowHeight))
        let col = column(at: point.x)
        let extend = event.modifierFlags.contains(.shift)
        if point.x < visible.minX + left {
            if point.y < visible.minY + top {
                workspace.select(CellRange(Address(0, 0), Address(rows - 1, columns - 1)))
            } else if (0..<rows).contains(row) {
                let start = extend ? workspace.selection.anchor.row : row
                workspace.select(CellRange(Address(start, 0), Address(row, columns - 1)))
            }
        } else if point.y < visible.minY + top {
            if let col {
                let start = extend ? workspace.selection.anchor.column : col
                workspace.select(CellRange(Address(0, start), Address(rows - 1, col)))
            }
        } else if let col, (0..<rows).contains(row) {
            let address = Address(row, col)
            workspace.select(extend ? CellRange(workspace.selection.anchor, address) : CellRange(address))
            dragging = event.clickCount == 1
            if event.clickCount == 2 { startEditing() }
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragging, workspace.busy == nil else { return }
        autoscroll(with: event)
        let point = convert(event.locationInWindow, from: nil)
        let visible = enclosingScrollView?.contentView.bounds ?? bounds
        let row = min(rows - 1, max(0, Int(floor((max(point.y, visible.minY + top) - top) / rowHeight))))
        let x = min((offsets.last ?? left) - 0.01, max(visible.minX + left, point.x))
        guard let col = column(at: x) else { return }
        workspace.select(CellRange(workspace.selection.anchor, Address(row, col)))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) { dragging = false }

    override func keyDown(with event: NSEvent) {
        guard workspace.busy == nil else { return }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let extend = flags.contains(.shift)
        if flags.contains(.command) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "a": workspace.select(CellRange(Address(0, 0), Address(rows - 1, columns - 1)))
            case "c": copy(nil)
            case "x": cut(nil)
            case "v": paste(nil)
            default: super.keyDown(with: event)
            }
            return
        }
        switch event.keyCode {
        case 123: workspace.move(row: 0, column: -1, extend: extend)
        case 124: workspace.move(row: 0, column: 1, extend: extend)
        case 125: workspace.move(row: 1, column: 0, extend: extend)
        case 126: workspace.move(row: -1, column: 0, extend: extend)
        case 48: workspace.move(row: 0, column: extend ? -1 : 1)
        case 36, 76, 120: startEditing()
        case 51, 117: workspace.clear()
        case 53: workspace.select(CellRange(workspace.selection.anchor))
        default:
            if let text = event.characters, !text.isEmpty, text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }),
               !flags.contains(.control) {
                startEditing(replacingWith: text)
            } else { super.keyDown(with: event) }
        }
    }

    @objc func copy(_ sender: Any?) { workspace.copy() }
    @objc func cut(_ sender: Any?) { if !workspace.googleReadOnly && workspace.copy() { workspace.clear() } }
    @objc func paste(_ sender: Any?) { workspace.paste() }

    private func startEditing(replacingWith value: String? = nil) {
        guard editor == nil, !workspace.googleReadOnly else { return }
        let address = workspace.selection.anchor
        makeVisible(address)
        let field = NSTextField(frame: rect(address).insetBy(dx: 1, dy: 1))
        field.stringValue = value ?? workspace.sheet[address].input?.editorText ?? ""
        field.delegate = self
        field.font = NSFont.systemFont(ofSize: 13)
        field.textColor = FolioPalette.inkNS
        field.backgroundColor = FolioPalette.paperNS
        field.drawsBackground = true
        field.isBordered = false
        field.focusRingType = .none
        field.wantsLayer = true
        field.layer?.borderColor = FolioPalette.accentNS.cgColor
        field.layer?.borderWidth = 1.5
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.setAccessibilityLabel("Edit \(address.name)")
        editing = address
        editor = field
        addSubview(field)
        window?.makeFirstResponder(field)
        if let caret = field.currentEditor() {
            caret.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
        }
        needsDisplay = true
    }

    private func finishEditor(commit: Bool) {
        guard let field = editor, let address = editing else { return }
        let value = (field.currentEditor() as? NSTextView)?.string ?? field.stringValue
        editor = nil
        editing = nil
        field.delegate = nil
        field.removeFromSuperview()
        if commit { workspace.setText(value, at: address) }
        needsDisplay = true
    }

    func controlTextDidEndEditing(_ notification: Notification) { finishEditor(commit: true) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        let direction: (Int, Int)
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): direction = (1, 0)
        case #selector(NSResponder.insertTab(_:)): direction = (0, 1)
        case #selector(NSResponder.insertBacktab(_:)): direction = (0, -1)
        case #selector(NSResponder.cancelOperation(_:)):
            finishEditor(commit: false)
            window?.makeFirstResponder(self)
            return true
        default: return false
        }
        finishEditor(commit: true)
        window?.makeFirstResponder(self)
        workspace.move(row: direction.0, column: direction.1)
        return true
    }
}
