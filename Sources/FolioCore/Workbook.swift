import Foundation

public struct Address: Hashable, Codable, Comparable, Sendable {
    public static let rowLimit = 10_000
    public static let columnLimit = 256
    public let row: Int
    public let column: Int

    public init(_ row: Int, _ column: Int) {
        self.row = row
        self.column = column
    }

    public init?(_ reference: String) {
        let characters = Array(reference.uppercased().filter { $0 != "$" }.utf8)
        let letters = characters.prefix { (65...90).contains($0) }
        let digits = characters.dropFirst(letters.count)
        guard !letters.isEmpty, letters.count <= 3,
              !digits.isEmpty, digits.count <= 5, digits.allSatisfy({ (48...57).contains($0) }),
              let row = Int(String(decoding: digits, as: UTF8.self)) else { return nil }
        let column = letters.reduce(0) { $0 * 26 + Int($1 - 64) }
        self.init(row - 1, column - 1)
        guard isValid else { return nil }
    }

    public var isValid: Bool {
        (0..<Self.rowLimit).contains(row) && (0..<Self.columnLimit).contains(column)
    }

    public var name: String { Self.columnName(column) + String(row + 1) }

    public static func columnName(_ column: Int) -> String {
        var index = column + 1
        var result = ""
        while index > 0 {
            index -= 1
            result = String(UnicodeScalar(65 + index % 26)!) + result
            index /= 26
        }
        return result
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.row, lhs.column) < (rhs.row, rhs.column)
    }
}

public struct CellRange: Equatable, Sendable {
    public let anchor: Address
    public let end: Address

    public init(_ anchor: Address, _ end: Address? = nil) {
        self.anchor = anchor
        self.end = end ?? anchor
    }

    public var rows: ClosedRange<Int> { min(anchor.row, end.row)...max(anchor.row, end.row) }
    public var columns: ClosedRange<Int> { min(anchor.column, end.column)...max(anchor.column, end.column) }
    public var count: Int { rows.count * columns.count }
    public var name: String {
        let first = Address(rows.lowerBound, columns.lowerBound).name
        return count == 1 ? first : first + ":" + Address(rows.upperBound, columns.upperBound).name
    }

    public func contains(_ address: Address) -> Bool {
        rows.contains(address.row) && columns.contains(address.column)
    }
}

public enum CellInput: Codable, Equatable, Sendable {
    case text(String), number(Double), boolean(Bool), formula(String)

    public init?(_ editorText: String) {
        guard !editorText.isEmpty else { return nil }
        if editorText.hasPrefix("'") { self = .text(String(editorText.dropFirst())); return }
        if editorText.hasPrefix("=") { self = .formula(editorText); return }
        if let number = Double(editorText), number.isFinite { self = .number(number); return }
        switch editorText.uppercased() {
        case "TRUE": self = .boolean(true)
        case "FALSE": self = .boolean(false)
        default: self = .text(editorText)
        }
    }

    public var editorText: String {
        switch self {
        case .text(let value): return CellInput(value) == self ? value : "'" + value
        case .formula(let value): return value
        case .number(let value): return Self.numberText(value)
        case .boolean(let value): return value ? "TRUE" : "FALSE"
        }
    }

    public static func numberText(_ value: Double) -> String {
        let string = String(value)
        return string.hasSuffix(".0") ? String(string.dropLast(2)) : string
    }
}

public enum NumberStyle: String, CaseIterable, Codable, Sendable {
    case automatic, number, euro, dollar, percent, date

    public var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .number: return "Number"
        case .euro: return "Euro (€)"
        case .dollar: return "US Dollar ($)"
        case .percent: return "Percent"
        case .date: return "Date"
        }
    }

    public func text(_ value: Double) -> String {
        switch self {
        case .automatic: return CellInput.numberText(value)
        case .number: return value.formatted(.number.precision(.fractionLength(2)))
        case .euro: return value.formatted(.currency(code: "EUR"))
        case .dollar: return value.formatted(.currency(code: "USD"))
        case .percent: return value.formatted(.percent.precision(.fractionLength(0...2)))
        case .date:
            guard abs(value) < 3_000_000 else { return CellInput.numberText(value) }
            let date = Date(timeIntervalSince1970: (value - 25_569) * 86_400)
            return date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: TimeZone(secondsFromGMT: 0)!))
        }
    }
}

public enum CellAlignment: String, Codable, CaseIterable, Sendable {
    case automatic, left, center, right
}

public struct CellStyle: Codable, Equatable, Hashable, Sendable {
    public var bold = false
    public var italic = false
    public var fill: String?
    public var foreground: String?
    public var number: NumberStyle = .automatic
    public var alignment: CellAlignment = .automatic

    public init(
        bold: Bool = false, italic: Bool = false, fill: String? = nil, foreground: String? = nil,
        number: NumberStyle = .automatic, alignment: CellAlignment = .automatic
    ) {
        self.bold = bold
        self.italic = italic
        self.fill = fill
        self.foreground = foreground
        self.number = number
        self.alignment = alignment
    }
}

public struct Cell: Codable, Equatable, Sendable {
    public var input: CellInput?
    public var style: CellStyle
    public var importedDisplay: String?

    public init(_ input: CellInput? = nil, style: CellStyle = CellStyle(), importedDisplay: String? = nil) {
        self.input = input
        self.style = style
        self.importedDisplay = importedDisplay
    }
}

public struct Sheet: Identifiable, Codable, Equatable, Sendable {
    public var id = UUID()
    public var name: String
    public var googleID: Int?
    public var rowCount: Int
    public var columnCount: Int
    public var widths: [Int: Double] = [:]
    public var cells: [String: Cell] = [:]

    public init(name: String, googleID: Int? = nil, rowCount: Int = 200, columnCount: Int = 26) {
        self.name = name
        self.googleID = googleID
        self.rowCount = max(1, min(rowCount, Address.rowLimit))
        self.columnCount = max(1, min(columnCount, Address.columnLimit))
    }

    public subscript(_ address: Address) -> Cell {
        get { cells[address.name] ?? Cell() }
        set {
            guard address.isValid else { return }
            if newValue == Cell() { cells.removeValue(forKey: address.name) }
            else { cells[address.name] = newValue }
        }
    }

    public func width(_ column: Int) -> Double { max(60, min(widths[column] ?? 112, 420)) }
    public func contains(_ address: Address) -> Bool {
        address.isValid && address.row < rowCount && address.column < columnCount
    }
}

public struct Workbook: Identifiable, Codable, Equatable, Sendable {
    public var id = UUID()
    public var title: String
    public var sheets: [Sheet]

    public init(title: String, sheets: [Sheet] = [Sheet(name: "Sheet 1")]) {
        self.title = title
        self.sheets = sheets.isEmpty ? [Sheet(name: "Sheet 1")] : sheets
    }

    public var hasValidGrid: Bool {
        !sheets.isEmpty && Set(sheets.map(\.id)).count == sheets.count && sheets.allSatisfy { sheet in
            (1...Address.rowLimit).contains(sheet.rowCount) && (1...Address.columnLimit).contains(sheet.columnCount)
        }
    }

    public func availableSheetName(_ title: String) -> String {
        let titles = Set(sheets.map { $0.name.lowercased() })
        if !titles.contains(title.lowercased()) { return title }
        var index = 2
        while titles.contains("\(title) \(index)".lowercased()) { index += 1 }
        return "\(title) \(index)"
    }
}

public enum FolioError: LocalizedError {
    case message(String)
    public var errorDescription: String? {
        switch self { case .message(let text): return text }
    }
}
