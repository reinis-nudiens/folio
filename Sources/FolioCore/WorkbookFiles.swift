import Foundation

public enum DelimitedText {
    public static func parse(_ text: String, separator: Character) -> [[String]] {
        if text.isEmpty { return [[""]] }
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var endedRow = false
        var iterator = text.makeIterator()
        var next = iterator.next()
        if next == "\u{FEFF}" { next = iterator.next() }
        while let character = next {
            next = iterator.next()
            endedRow = false
            if quoted {
                if character == "\"" {
                    if next == "\"" {
                        field.append("\"")
                        next = iterator.next()
                    } else { quoted = false }
                } else { field.append(character) }
            } else if character == "\"" && field.isEmpty {
                quoted = true
            } else if character == separator {
                row.append(field)
                field = ""
            } else if character.isNewline {
                rows.append(row + [field])
                row = []
                field = ""
                endedRow = true
            } else {
                field.append(character)
            }
        }
        if !endedRow { rows.append(row + [field]) }
        return rows
    }

    public static func format(_ rows: [[String]], separator: Character) -> String {
        rows.map { row in
            row.map { value in
                guard value.contains(separator) || value.contains("\"") || value.contains(where: \.isNewline) else { return value }
                return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }.joined(separator: String(separator))
        }.joined(separator: "\n")
    }
}

public enum WorkbookFormat: String, CaseIterable, Sendable {
    case xlsx, csv, tsv, folio

    public init?(file: URL) {
        self.init(rawValue: file.pathExtension.lowercased())
    }
}

public enum WorkbookFiles {
    public static func open(_ url: URL) throws -> Workbook {
        let title = url.deletingPathExtension().lastPathComponent
        guard let format = WorkbookFormat(file: url) else {
            throw FolioError.message("Choose an Excel (.xlsx), Folio, CSV, or TSV workbook.")
        }
        switch format {
        case .xlsx: return try ExcelFile.read(url, title: title)
        case .folio:
            let workbook = try JSONDecoder().decode(Workbook.self, from: Data(contentsOf: url))
            guard workbook.hasValidGrid else { throw FolioError.message("The Folio workbook contains invalid sheet dimensions or IDs.") }
            return workbook
        case .csv, .tsv:
            let text = try String(contentsOf: url, encoding: .utf8)
            let rows = DelimitedText.parse(text, separator: format == .tsv ? "\t" : ",")
            let columns = rows.map(\.count).max() ?? 1
            guard rows.count <= Address.rowLimit, columns <= Address.columnLimit else { throw workbookSizeError }
            var sheet = Sheet(name: "Sheet 1", rowCount: max(200, rows.count), columnCount: max(26, columns))
            for (row, fields) in rows.enumerated() {
                for (column, field) in fields.enumerated() where !field.isEmpty {
                    sheet[Address(row, column)] = Cell(CellInput(field))
                }
            }
            return Workbook(title: title, sheets: [sheet])
        }
    }

    public static func save(_ workbook: Workbook, sheet: Sheet, to url: URL) throws {
        guard let format = WorkbookFormat(file: url) else {
            throw FolioError.message("Use .xlsx, .folio, .csv, or .tsv for the file extension.")
        }
        switch format {
        case .xlsx: try ExcelFile.write(workbook, to: url)
        case .folio: try JSONEncoder().encode(workbook).write(to: url, options: .atomic)
        case .csv, .tsv:
            let addresses = sheet.cells.compactMap { key, cell in cell.input == nil ? nil : Address(key) }
            let lastRow = addresses.map(\.row).max() ?? 0
            let lastColumn = addresses.map(\.column).max() ?? 0
            let rows = (0...lastRow).map { row in
                (0...lastColumn).map { column in sheet[Address(row, column)].input?.editorText ?? "" }
            }
            let separator: Character = format == .tsv ? "\t" : ","
            try DelimitedText.format(rows, separator: separator).write(to: url, atomically: true, encoding: .utf8)
        }
    }

    static var workbookSizeError: FolioError {
        .message("Folio supports up to 10,000 rows and 256 columns per sheet.")
    }
}

private enum ExcelFile {
    private static let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    private static let office = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    private static let pkg = "http://schemas.openxmlformats.org/package/2006/relationships"

    static func read(_ url: URL, title: String) throws -> Workbook {
        let catalog = Catalog()
        try catalog.parse(member("xl/workbook.xml", in: url))
        let relationships = Relationships()
        try relationships.parse(member("xl/_rels/workbook.xml.rels", in: url))
        let strings = SharedStrings()
        if let location = relationships.types["sharedStrings"] {
            try strings.parse(member(location, in: url))
        }
        let styles = Styles()
        if let location = relationships.types["styles"] {
            try styles.parse(member(location, in: url))
        }
        var sheets: [Sheet] = []
        for (name, id) in catalog.tabs {
            guard let location = relationships.targets[id], relationships.worksheets.contains(id) else { continue }
            let page = Worksheet(name: name, strings: strings.values, styles: styles)
            try page.parse(member(location, in: url))
            if page.outsideBounds { throw WorkbookFiles.workbookSizeError }
            sheets.append(page.sheet)
        }
        guard !sheets.isEmpty else { throw FolioError.message("The Excel file has no readable worksheets.") }
        return Workbook(title: title, sheets: sheets)
    }

    static func write(_ workbook: Workbook, to url: URL) throws {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("Folio-" + UUID().uuidString)
        let root = temporary.appendingPathComponent("workbook")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let prolog = #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>"#
        func put(_ path: String, _ contents: String) throws {
            let target = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try (prolog + contents).write(to: target, atomically: false, encoding: .utf8)
        }

        let engine = FormulaEngine(workbook)
        var styleIDs = [CellStyle(): 0]
        var styles = [CellStyle()]
        var names: Set<String> = []
        var tabs = ""
        var relations = ""
        var sheetTypes = ""
        for (index, sheet) in workbook.sheets.enumerated() {
            let number = index + 1
            let clean = sheet.name.filter { !"[]:*?/\\".contains($0) }.trimmingCharacters(in: CharacterSet(charactersIn: "' "))
            let base = clean.isEmpty ? "Sheet \(number)" : clean
            var name = String(base.prefix(31))
            var suffix = 2
            while !names.insert(name.lowercased()).inserted {
                let tail = " \(suffix)"
                name = String(base.prefix(31 - tail.count)) + tail
                suffix += 1
            }
            tabs += #"<sheet name="\#(escape(name))" sheetId="\#(number)" r:id="rId\#(number)"/>"#
            relations += #"<Relationship Id="rId\#(number)" Type="\#(office)/worksheet" Target="worksheets/sheet\#(number).xml"/>"#
            sheetTypes += #"<Override PartName="/xl/worksheets/sheet\#(number).xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>"#

            let cells = sheet.cells.compactMap { key, cell in Address(key).map { ($0, cell) } }.sorted { $0.0 < $1.0 }
            var sheetData = ""
            var row: Int?
            for (address, cell) in cells {
                if row != address.row {
                    if row != nil { sheetData += "</row>" }
                    row = address.row
                    sheetData += #"<row r="\#(address.row + 1)">"#
                }
                let style: Int
                if let existing = styleIDs[cell.style] { style = existing }
                else {
                    style = styles.count
                    styleIDs[cell.style] = style
                    styles.append(cell.style)
                }
                let result = engine.value(address, in: sheet.id)
                sheetData += cellXML(address, cell: cell, style: style, result: result)
            }
            if row != nil { sheetData += "</row>" }
            let columns = sheet.widths.sorted { $0.key < $1.key }.map { column, width in
                #"<col min="\#(column + 1)" max="\#(column + 1)" width="\#(max(1, (width - 5) / 7))" customWidth="1"/>"#
            }.joined()
            let columnsXML = columns.isEmpty ? "" : "<cols>\(columns)</cols>"
            try put("xl/worksheets/sheet\(number).xml", #"<worksheet xmlns="\#(main)">\#(columnsXML)<sheetData>\#(sheetData)</sheetData></worksheet>"#)
        }

        try put("[Content_Types].xml", #"<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>\#(sheetTypes)</Types>"#)
        try put("_rels/.rels", #"<Relationships xmlns="\#(pkg)"><Relationship Id="rId1" Type="\#(office)/officeDocument" Target="xl/workbook.xml"/></Relationships>"#)
        try put("xl/workbook.xml", #"<workbook xmlns="\#(main)" xmlns:r="\#(office)"><sheets>\#(tabs)</sheets><calcPr fullCalcOnLoad="1"/></workbook>"#)
        try put("xl/_rels/workbook.xml.rels", #"<Relationships xmlns="\#(pkg)">\#(relations)<Relationship Id="styles" Type="\#(office)/styles" Target="styles.xml"/></Relationships>"#)
        try put("xl/styles.xml", styleXML(styles))
        let archive = temporary.appendingPathComponent("workbook.xlsx")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.arguments = ["-q", "-r", archive.path, "[Content_Types].xml", "_rels", "xl"]
        process.currentDirectoryURL = root
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw FolioError.message("Folio could not create the Excel archive.") }
        try Data(contentsOf: archive).write(to: url, options: .atomic)
    }

    private static func cellXML(_ address: Address, cell: Cell, style: Int, result: FormulaValue) -> String {
        let prefix = #"<c r="\#(address.name)" s="\#(style)""#
        switch cell.input {
        case .none: return prefix + "/>"
        case .text(let value): return prefix + #" t="inlineStr"><is><t xml:space="preserve">\#(escape(value))</t></is></c>"#
        case .number(let value): return prefix + "><v>\(value)</v></c>"
        case .boolean(let value): return prefix + #" t="b"><v>\#(value ? 1 : 0)</v></c>"#
        case .formula(let value):
            let (type, cache): (String, String)
            switch result {
            case .number(let number): (type, cache) = ("n", String(number))
            case .boolean(let boolean): (type, cache) = ("b", boolean ? "1" : "0")
            case .text(let text): (type, cache) = ("str", text)
            case .empty, .error: (type, cache) = ("n", "")
            }
            let formula = value.hasPrefix("=") ? String(value.dropFirst()) : value
            let cached = cache.isEmpty ? "" : "<v>\(escape(cache))</v>"
            return prefix + #" t="\#(type)"><f>\#(escape(formula))</f>\#(cached)</c>"#
        }
    }

    private static func styleXML(_ styles: [CellStyle]) -> String {
        var fonts = ""
        var fills = #"<fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill>"#
        var formats = ""
        for (index, style) in styles.enumerated() {
            let bold = style.bold ? "<b/>" : ""
            let italic = style.italic ? "<i/>" : ""
            let foreground = style.foreground.map { #"<color rgb="FF\#(escape($0))"/>"# } ?? ""
            fonts += #"<font>\#(bold)\#(italic)<sz val="11"/>\#(foreground)<name val="Calibri"/></font>"#
            let fill = style.fill.map { #"<fill><patternFill patternType="solid"><fgColor rgb="FF\#(escape($0))"/><bgColor indexed="64"/></patternFill></fill>"# }
            fills += fill ?? #"<fill><patternFill patternType="none"/></fill>"#
            let numFmt: Int
            switch style.number {
            case .automatic: numFmt = 0
            case .number: numFmt = 4
            case .percent: numFmt = 10
            case .date: numFmt = 14
            case .euro: numFmt = 164
            case .dollar: numFmt = 165
            }
            let alignment = style.alignment == .automatic ? "" : #"<alignment horizontal="\#(style.alignment.rawValue)"/>"#
            formats += #"<xf numFmtId="\#(numFmt)" fontId="\#(index)" fillId="\#(style.fill == nil ? 0 : index + 2)" borderId="0" xfId="0" applyFont="1" applyFill="1" applyNumberFormat="1" applyAlignment="\#(alignment.isEmpty ? 0 : 1)">\#(alignment)</xf>"#
        }
        return #"<styleSheet xmlns="\#(main)"><numFmts count="2"><numFmt numFmtId="164" formatCode="&quot;€&quot;#,##0.00"/><numFmt numFmtId="165" formatCode="&quot;$&quot;#,##0.00"/></numFmts><fonts count="\#(styles.count)">\#(fonts)</fonts><fills count="\#(styles.count + 2)">\#(fills)</fills><borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="\#(styles.count)">\#(formats)</cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>"#
    }

    private static func escape(_ value: String) -> String {
        let clean = value.unicodeScalars.filter { scalar in
            let code = scalar.value
            return code == 9 || code == 10 || code == 13 || code >= 32 && code != 0xFFFE && code != 0xFFFF
        }
        return String(String.UnicodeScalarView(clean))
            .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "\r", with: "&#13;")
    }

    private static func member(_ path: String, in url: URL) throws -> Data {
        guard path.hasPrefix("xl/"), !path.split(separator: "/").contains(".."), !path.contains(where: { "*?[]\\".contains($0) }) else {
            throw FolioError.message("The Excel workbook contains an invalid worksheet path.")
        }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", url.path, path]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { try? pipe.fileHandleForReading.close() }
        var data = Data()
        while let chunk = try pipe.fileHandleForReading.read(upToCount: 65_536), !chunk.isEmpty {
            data.append(chunk)
            if data.count > 64 * 1024 * 1024 {
                process.terminate()
                process.waitUntilExit()
                throw FolioError.message("An Excel sheet exceeds Folio’s 64 MB XML limit.")
            }
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw FolioError.message("An Excel workbook entry is missing or damaged: \(path).") }
        return data
    }
}

private class XMLReader: NSObject, XMLParserDelegate {
    func parse(_ data: Data) throws {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.shouldResolveExternalEntities = false
        guard parser.parse() else {
            throw parser.parserError ?? FolioError.message("The Excel workbook contains invalid XML.")
        }
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {}
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {}
    func parser(_ parser: XMLParser, foundCharacters string: String) {}
}

private final class Catalog: XMLReader {
    var tabs: [(String, String)] = []
    override func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        if name == "sheet", let title = attributes["name"], let id = attributes["r:id"] { tabs.append((title, id)) }
    }
}

private final class Relationships: XMLReader {
    var worksheets: Set<String> = []
    var targets: [String: String] = [:]
    var types: [String: String] = [:]
    override func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        guard name == "Relationship", attributes["TargetMode"] != "External", let id = attributes["Id"],
              let target = attributes["Target"], let type = attributes["Type"]?.split(separator: "/").last else { return }
        let location = target.hasPrefix("/") ? String(target.dropFirst()) : "xl/" + target
        targets[id] = location
        types[String(type)] = location
        if type == "worksheet" { worksheets.insert(id) }
    }
}

private final class SharedStrings: XMLReader {
    var values: [String] = []
    private var current = ""
    private var capturing = false
    private var phonetic = false
    override func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        if name == "si" { current = "" }
        if name == "rPh" { phonetic = true }
        if name == "t" { capturing = !phonetic }
    }
    override func parser(_ parser: XMLParser, foundCharacters string: String) {
        if capturing { current += string }
    }
    override func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if name == "t" { capturing = false }
        if name == "rPh" { phonetic = false }
        if name == "si" { values.append(current) }
    }
}

private final class Styles: XMLReader {
    var styles: [CellStyle] = []
    private var formats: [Int: String] = [:]
    private var fonts: [CellStyle] = []
    private var fills: [String?] = []
    private var font: CellStyle?
    private var fill: String?
    private var format: CellStyle?
    private var readingFormats = false

    override func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        switch name {
        case "numFmt":
            if let id = attributes["numFmtId"].flatMap(Int.init) { formats[id] = attributes["formatCode"] }
        case "font": font = CellStyle()
        case "b": font?.bold = attributes["val"] != "0"
        case "i": font?.italic = attributes["val"] != "0"
        case "color": font?.foreground = rgb(attributes["rgb"])
        case "fill": fill = nil
        case "fgColor": fill = rgb(attributes["rgb"])
        case "cellXfs": readingFormats = true
        case "xf" where readingFormats:
            let fontIndex = attributes["fontId"].flatMap(Int.init) ?? 0
            let fillIndex = attributes["fillId"].flatMap(Int.init) ?? 0
            var style = fonts.indices.contains(fontIndex) ? fonts[fontIndex] : CellStyle()
            style.fill = fills.indices.contains(fillIndex) ? fills[fillIndex] : nil
            style.number = numberStyle(attributes["numFmtId"].flatMap(Int.init) ?? 0)
            format = style
        case "alignment":
            format?.alignment = attributes["horizontal"].flatMap(CellAlignment.init) ?? .automatic
        default: break
        }
    }

    override func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        switch name {
        case "font":
            if let font { fonts.append(font) }
            font = nil
        case "fill": fills.append(fill)
        case "xf":
            if let format { styles.append(format) }
            format = nil
        case "cellXfs": readingFormats = false
        default: break
        }
    }

    private func rgb(_ value: String?) -> String? {
        guard let value, [6, 8].contains(value.count), UInt32(value, radix: 16) != nil else { return nil }
        return String(value.suffix(6))
    }

    private func numberStyle(_ identifier: Int) -> NumberStyle {
        let code = formats[identifier]?.lowercased() ?? ""
        if code.contains("€") { return .euro }
        if code.contains("$") || (5...8).contains(identifier) { return .dollar }
        if code.contains("%") || [9, 10].contains(identifier) { return .percent }
        if (14...22).contains(identifier) || code.contains("yy") || code.contains("dd") { return .date }
        if (2...4).contains(identifier) || code.contains("0.00") { return .number }
        return .automatic
    }
}

private final class Worksheet: XMLReader {
    var sheet: Sheet
    var outsideBounds = false
    let strings: [String]
    let styles: Styles
    private var reference: String?
    private var cellType = ""
    private var style = 0
    private var value = ""
    private var formula = ""
    private var inline = ""
    private var reading = ""
    private var insideCell = false

    init(name: String, strings: [String], styles: Styles) {
        sheet = Sheet(name: name)
        self.strings = strings
        self.styles = styles
    }

    override func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        if name == "col", let first = attributes["min"].flatMap(Int.init), let last = attributes["max"].flatMap(Int.init),
           let width = attributes["width"].flatMap(Double.init), width.isFinite,
           (1...Address.columnLimit).contains(first), last >= first {
            for column in (first - 1)..<min(last, Address.columnLimit) { sheet.widths[column] = width * 7 + 5 }
        }
        if name == "c" {
            insideCell = true
            reference = attributes["r"]
            cellType = attributes["t"] ?? "n"
            style = attributes["s"].flatMap(Int.init) ?? 0
            value = ""
            formula = ""
            inline = ""
        }
        if insideCell && ["v", "f", "t"].contains(name) { reading = name }
    }

    override func parser(_ parser: XMLParser, foundCharacters string: String) {
        switch reading {
        case "v": value += string
        case "f": formula += string
        case "t": inline += string
        default: break
        }
    }

    override func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if name == reading { reading = "" }
        guard name == "c" else { return }
        insideCell = false
        guard let reference else { return }
        let input: CellInput?
        if !formula.isEmpty { input = .formula("=" + formula) }
        else {
            switch cellType {
            case "inlineStr": input = .text(inline)
            case "s":
                if let index = Int(value), strings.indices.contains(index) { input = .text(strings[index]) }
                else { input = nil }
            case "str", "e", "d": input = value.isEmpty ? nil : .text(value)
            case "b": input = value.isEmpty ? nil : .boolean(value == "1")
            default:
                if let number = Double(value), number.isFinite { input = .number(number) }
                else { input = nil }
            }
        }
        guard let address = Address(reference) else {
            outsideBounds = outsideBounds || input != nil
            return
        }
        sheet.rowCount = max(sheet.rowCount, address.row + 1)
        sheet.columnCount = max(sheet.columnCount, address.column + 1)
        sheet[address] = Cell(input, style: styles.styles.indices.contains(style) ? styles.styles[style] : CellStyle())
    }
}
