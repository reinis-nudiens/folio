import Foundation

public struct GoogleLink: Codable, Equatable, Sendable {
    public let spreadsheetID: String
    public var baseline: [Int: [String: CellInput]]
    public var clipped: Bool
    public var canEdit: Bool?
    public var lastSync: Date

    public init(spreadsheetID: String, workbook: Workbook, clipped: Bool) {
        self.spreadsheetID = spreadsheetID
        baseline = Self.values(in: workbook)
        self.clipped = clipped
        lastSync = Date()
    }

    private static func values(in workbook: Workbook) -> [Int: [String: CellInput]] {
        var result: [Int: [String: CellInput]] = [:]
        for sheet in workbook.sheets {
            if let id = sheet.googleID { result[id] = sheet.cells.compactMapValues(\.input) }
        }
        return result
    }

    public func edits(in workbook: Workbook) -> [GoogleEdit] {
        let local = Self.values(in: workbook)
        return local.keys.sorted().flatMap { sheetID -> [GoogleEdit] in
            let previous = baseline[sheetID] ?? [:]
            let current = local[sheetID] ?? [:]
            return Set(previous.keys).union(current.keys).compactMap { key in
                guard previous[key] != current[key], let address = Address(key) else { return nil }
                return GoogleEdit(sheetID: sheetID, address: address, before: previous[key], after: current[key])
            }.sorted { $0.address < $1.address }
        }
    }

    public func plan(
        _ edits: [GoogleEdit], against remote: Workbook, choices: [GoogleCellLocation: GoogleConflictChoice] = [:]
    ) throws -> GoogleSyncPlan {
        let sheets = Dictionary(remote.sheets.compactMap { sheet in sheet.googleID.map { ($0, sheet) } }, uniquingKeysWith: { first, _ in first })
        var pending: [GoogleEdit] = []
        var conflicts: [GoogleConflict] = []
        for edit in edits {
            if case .useGoogle = choices[edit.location] { continue }
            guard let sheet = sheets[edit.sheetID], sheet.contains(edit.address) else {
                throw FolioError.message("A sheet or cell you edited was removed in Google Sheets. Your edits are still in Folio. Export a copy to keep them.")
            }
            let value = sheet[edit.address].input
            if value == edit.after { continue }
            if value == edit.before || choices[edit.location] == .keepFolio(expectedGoogleValue: value) {
                pending.append(edit)
            } else {
                conflicts.append(GoogleConflict(location: edit.location, sheetName: sheet.name, folioValue: edit.after, googleValue: value))
            }
        }
        return GoogleSyncPlan(pending: pending, conflicts: conflicts)
    }
}

public struct GoogleCellLocation: Hashable, Sendable {
    public let sheetID: Int
    public let address: Address
}

public struct GoogleEdit: Equatable, Sendable {
    public let sheetID: Int
    public let address: Address
    public let before: CellInput?
    public let after: CellInput?
    public var location: GoogleCellLocation { GoogleCellLocation(sheetID: sheetID, address: address) }
}

public struct GoogleConflict: Identifiable, Equatable, Sendable {
    public let location: GoogleCellLocation
    public let sheetName: String
    public let folioValue: CellInput?
    public let googleValue: CellInput?
    public var id: GoogleCellLocation { location }
}

public enum GoogleConflictChoice: Equatable, Sendable {
    case useGoogle
    case keepFolio(expectedGoogleValue: CellInput?)
}

public struct GoogleSyncPlan: Equatable, Sendable {
    public let pending: [GoogleEdit]
    public let conflicts: [GoogleConflict]
}

public final class GoogleSheetsClient {
    public typealias Transport = GoogleTransport

    private let accessToken: String
    private let transport: Transport
    private let base = "https://sheets.googleapis.com/v4/spreadsheets/"

    public init(accessToken: String, transport: Transport? = nil) {
        self.accessToken = accessToken
        self.transport = transport ?? googleTransport
    }

    public static func spreadsheetID(from text: String) throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let id: String
        if let url = URL(string: trimmed), let host = url.host, url.scheme == "https", host == "docs.google.com",
           let sheets = url.pathComponents.firstIndex(of: "spreadsheets"),
           let marker = url.pathComponents.indices.dropFirst(sheets + 1).first(where: { url.pathComponents[$0] == "d" }),
           url.pathComponents.indices.contains(marker + 1) {
            id = url.pathComponents[marker + 1]
        } else { id = trimmed }
        guard (8...256).contains(id.utf8.count), id.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }) else { throw FolioError.message("Paste a Google Sheets link or spreadsheet ID.") }
        return id
    }

    public func fetch(_ id: String, keeping previous: Workbook? = nil) async throws -> (Workbook, GoogleLink) {
        let id = try Self.spreadsheetID(from: id)
        let catalog: RemoteWorkbook = try await get(id, query: [
            URLQueryItem(name: "fields", value: "properties(title),sheets(properties(sheetId,title,sheetType,gridProperties(rowCount,columnCount)))")
        ])
        let grids = (catalog.sheets ?? []).compactMap(\.properties).filter { $0.sheetType == "GRID" || $0.sheetType == nil }
        guard !grids.isEmpty else { throw FolioError.message("This Google workbook has no editable grid sheets.") }
        let clipped = grids.contains { ($0.gridProperties?.rowCount ?? 0) > Address.rowLimit || ($0.gridProperties?.columnCount ?? 0) > Address.columnLimit }
            || (catalog.sheets?.count ?? 0) != grids.count
        let pages = grids.map { properties in
            var sheet = Sheet(name: properties.title, googleID: properties.sheetId,
                              rowCount: properties.gridProperties?.rowCount ?? 200,
                              columnCount: properties.gridProperties?.columnCount ?? 26)
            if let previousID = previous?.sheets.first(where: { $0.googleID == properties.sheetId })?.id {
                sheet.id = previousID
            }
            let escaped = properties.title.replacingOccurrences(of: "'", with: "''")
            let range = "'\(escaped)'!A1:\(Address(sheet.rowCount - 1, sheet.columnCount - 1).name)"
            return (sheet: sheet, range: range)
        }
        var sheets: [Sheet] = []
        for offset in stride(from: 0, to: pages.count, by: 4) {
            let group = pages[offset..<min(offset + 4, pages.count)]
            let fields = "sheets(properties(sheetId),data(startRow,startColumn,rowData(values(userEnteredValue,formattedValue,userEnteredFormat(numberFormat,textFormat(bold,italic,foregroundColorStyle),backgroundColorStyle,horizontalAlignment)))))"
            let query = group.map { URLQueryItem(name: "ranges", value: $0.range) } + [URLQueryItem(name: "fields", value: fields)]
            let result: RemoteWorkbook = try await get(id, query: query)
            let dataByID = Dictionary((result.sheets ?? []).compactMap { grid in
                grid.properties.map { ($0.sheetId, grid) }
            }, uniquingKeysWith: { first, _ in first })
            for page in group {
                var sheet = page.sheet
                guard let id = sheet.googleID, let grid = dataByID[id] else {
                    throw FolioError.message("A Google sheet changed while Folio was loading it. Try again.")
                }
                for block in grid.data ?? [] {
                    for (offset, row) in (block.rowData ?? []).enumerated() {
                        for (column, remote) in (row.values ?? []).enumerated() {
                            let address = Address((block.startRow ?? 0) + offset, (block.startColumn ?? 0) + column)
                            guard sheet.contains(address) else { continue }
                            sheet[address] = Cell(remote.userEnteredValue?.input, style: remote.userEnteredFormat?.style ?? CellStyle(),
                                                  importedDisplay: remote.formattedValue)
                        }
                    }
                }
                sheets.append(sheet)
            }
        }
        var workbook = Workbook(title: catalog.properties?.title ?? previous?.title ?? "Google workbook", sheets: sheets)
        if let previous { workbook.id = previous.id }
        return (workbook, GoogleLink(spreadsheetID: id, workbook: workbook, clipped: clipped))
    }

    public func push(_ edits: [GoogleEdit], spreadsheetID: String) async throws {
        guard !edits.isEmpty else { return }
        let id = try Self.spreadsheetID(from: spreadsheetID)
        var requests: [UpdateRequest] = []
        var index = 0
        let edits = edits.sorted {
            $0.sheetID == $1.sheetID ? $0.address < $1.address : $0.sheetID < $1.sheetID
        }
        while index < edits.count {
            let first = edits[index]
            var cells = [WriteCell(userEnteredValue: first.after.map(ExtendedValue.init))]
            index += 1
            while index < edits.count {
                let next = edits[index]
                guard next.sheetID == first.sheetID, next.address.row == first.address.row,
                      next.address.column == first.address.column + cells.count else { break }
                cells.append(WriteCell(userEnteredValue: next.after.map(ExtendedValue.init)))
                index += 1
            }
            requests.append(UpdateRequest(updateCells: UpdateCells(
                start: Coordinate(sheetId: first.sheetID, rowIndex: first.address.row, columnIndex: first.address.column),
                rows: [WriteRow(values: cells)], fields: "userEnteredValue"
            )))
        }
        var request = URLRequest(url: URL(string: base + id + ":batchUpdate")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Batch(requests: requests))
        _ = try await send(request)
    }

    private func get<T: Decodable>(_ id: String, query: [URLQueryItem]) async throws -> T {
        var url = URLComponents(string: base + id)!
        url.queryItems = query
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let address = url.url else { throw FolioError.message("The Google Sheets request could not be created.") }
        let data = try await send(URLRequest(url: address))
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func send(_ original: URLRequest) async throws -> Data {
        var request = original
        request.setValue("Bearer " + accessToken, forHTTPHeaderField: "Authorization")
        let (data, response) = try await transport(request)
        guard (200..<300).contains(response.statusCode) else {
            let error = try? JSONDecoder().decode(APIError.self, from: data)
            throw FolioError.message(error?.error.message ?? "Google Sheets returned HTTP \(response.statusCode).")
        }
        return data
    }
}

private struct APIError: Decodable {
    let error: Detail
    struct Detail: Decodable { let message: String }
}

private struct RemoteWorkbook: Decodable {
    let properties: Title?
    let sheets: [RemoteSheet]?
    struct Title: Decodable { let title: String }
}

private struct RemoteSheet: Decodable {
    let properties: Properties?
    let data: [Grid]?

    struct Properties: Decodable {
        let sheetId: Int
        let title: String
        let sheetType: String?
        let gridProperties: Size?

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            sheetId = try fields.decodeIfPresent(Int.self, forKey: .sheetId) ?? 0
            title = try fields.decodeIfPresent(String.self, forKey: .title) ?? ""
            sheetType = try fields.decodeIfPresent(String.self, forKey: .sheetType)
            gridProperties = try fields.decodeIfPresent(Size.self, forKey: .gridProperties)
        }

        enum CodingKeys: CodingKey { case sheetId, title, sheetType, gridProperties }
    }

    struct Size: Decodable { let rowCount: Int?; let columnCount: Int? }
    struct Grid: Decodable { let startRow: Int?; let startColumn: Int?; let rowData: [Row]? }
    struct Row: Decodable { let values: [RemoteCell]? }
    struct RemoteCell: Decodable {
        let userEnteredValue: ExtendedValue?
        let formattedValue: String?
        let userEnteredFormat: RemoteFormat?
    }
}

private struct RemoteFormat: Decodable {
    let numberFormat: Format?
    let textFormat: TextFormat?
    let backgroundColorStyle: ColorStyle?
    let horizontalAlignment: String?

    struct Format: Decodable { let type: String?; let pattern: String? }
    struct TextFormat: Decodable { let bold: Bool?; let italic: Bool?; let foregroundColorStyle: ColorStyle? }
    struct ColorStyle: Decodable { let rgbColor: RGB? }
    struct RGB: Decodable {
        let red: Double?
        let green: Double?
        let blue: Double?

        var hex: String {
            func byte(_ value: Double?) -> Int { Int((min(1, max(0, value ?? 0)) * 255).rounded()) }
            return String(format: "%02X%02X%02X", byte(red), byte(green), byte(blue))
        }
    }

    var style: CellStyle {
        let number: NumberStyle
        switch numberFormat?.type {
        case "CURRENCY": number = numberFormat?.pattern?.contains("€") == true ? .euro : .dollar
        case "PERCENT": number = .percent
        case "DATE", "DATE_TIME": number = .date
        case "NUMBER": number = .number
        default: number = .automatic
        }
        return CellStyle(bold: textFormat?.bold ?? false, italic: textFormat?.italic ?? false,
                         fill: backgroundColorStyle?.rgbColor?.hex, foreground: textFormat?.foregroundColorStyle?.rgbColor?.hex,
                         number: number, alignment: horizontalAlignment.flatMap { CellAlignment(rawValue: $0.lowercased()) } ?? .automatic)
    }
}

private struct ExtendedValue: Codable {
    var stringValue: String?
    var numberValue: Double?
    var boolValue: Bool?
    var formulaValue: String?

    init(_ input: CellInput) {
        switch input {
        case .text(let value): stringValue = value
        case .number(let value): numberValue = value
        case .boolean(let value): boolValue = value
        case .formula(let value): formulaValue = value
        }
    }

    var input: CellInput? {
        if let formulaValue { return .formula(formulaValue) }
        if let stringValue { return .text(stringValue) }
        if let numberValue { return .number(numberValue) }
        if let boolValue { return .boolean(boolValue) }
        return nil
    }
}

private struct Batch: Encodable { let requests: [UpdateRequest] }
private struct UpdateRequest: Encodable { let updateCells: UpdateCells }
private struct UpdateCells: Encodable { let start: Coordinate; let rows: [WriteRow]; let fields: String }
private struct Coordinate: Encodable { let sheetId: Int; let rowIndex: Int; let columnIndex: Int }
private struct WriteRow: Encodable { let values: [WriteCell] }
private struct WriteCell: Encodable { let userEnteredValue: ExtendedValue? }
