import FolioCore
import Foundation
import XCTest

final class WorkbookTests: XCTestCase {
    func testRecalculationAndFormulaReferences() {
        var expenses = Sheet(name: "Cost inputs")
        expenses[Address(0, 0)] = Cell(.number(10))
        expenses[Address(1, 0)] = Cell(.number(20))
        var overview = Sheet(name: "Overview")
        overview[Address(0, 0)] = Cell(.formula("=SUM('Cost inputs'!$A$1:A2)*125%"))
        overview[Address(1, 0)] = Cell(.formula("=IF(A1>30,ROUND(A1/2,1),1/0)"))
        overview[Address(2, 0)] = Cell(.formula("=A4"))
        overview[Address(3, 0)] = Cell(.formula("=A3"))
        let workbook = Workbook(title: "Budget", sheets: [overview, expenses])
        let engine = FormulaEngine(workbook)
        XCTAssertEqual(engine.value(Address(0, 0), in: overview.id), .number(37.5))
        XCTAssertEqual(engine.value(Address(1, 0), in: overview.id), .number(18.8))
        XCTAssertEqual(engine.value(Address(2, 0), in: overview.id), .error("#CYCLE!"))
        XCTAssertEqual(FormulaReferences.renamingSheet("Cost inputs", to: "O'Brien", in: "=\"'Cost inputs'!A1\"&'Cost inputs'!B2"),
                       "=\"'Cost inputs'!A1\"&'O''Brien'!B2")
    }

    func testExcelRoundTripPreservesWorkbookTabsTypesAndFormats() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Budget.xlsx")
        var main = Sheet(name: "Totals & trends")
        let euro = CellStyle(bold: true, italic: true, fill: "FF4400", foreground: "1257AA", number: .euro, alignment: .center)
        main[Address(0, 0)] = Cell(.formula("=SUM(Data!A1:A2)"), style: euro)
        main[Address(2, 2)] = Cell(.text("=literal,\n\"<&"))
        main[Address(3, 1)] = Cell(.boolean(false))
        main.widths[0] = 196
        var data = Sheet(name: "Data")
        data[Address(0, 0)] = Cell(.number(7))
        data[Address(1, 0)] = Cell(.number(25))
        let workbook = Workbook(title: "Budget", sheets: [main, data])
        try WorkbookFiles.save(workbook, sheet: main, to: url)
        let opened = try WorkbookFiles.open(url)
        XCTAssertEqual(opened.sheets.map(\.name), ["Totals & trends", "Data"])
        XCTAssertEqual(opened.sheets[0][Address(0, 0)].style, euro)
        XCTAssertEqual(opened.sheets[0][Address(2, 2)].input, main[Address(2, 2)].input)
        XCTAssertEqual(opened.sheets[0][Address(3, 1)].input, .boolean(false))
        XCTAssertEqual(opened.sheets[0].width(0), 196)
        XCTAssertEqual(FormulaEngine(opened).value(Address(0, 0), in: opened.sheets[0].id), .number(32))
    }

    func testCSVPreservesQuotedDataAndWindowsLineEndings() {
        let input = "name,value\r\n\"A, B\",\"Line 1\r\nLine \"\"2\"\"\"\r\nlast,\r\n"
        let expected = [["name", "value"], ["A, B", "Line 1\r\nLine \"2\""], ["last", ""]]
        XCTAssertEqual(DelimitedText.parse(input, separator: ","), expected)
        XCTAssertEqual(DelimitedText.parse(DelimitedText.format(expected, separator: "\t"), separator: "\t"), expected)
        XCTAssertEqual(CellInput("'001"), .text("001"))
        XCTAssertEqual(CellInput.text("=1+1").editorText, "'=1+1")
    }

    func testGoogleEditsDistinguishConflictsAndAlreadyAppliedWrites() throws {
        var baseline = Sheet(name: "Sheet 1", googleID: 0)
        baseline[Address(0, 0)] = Cell(.number(10))
        baseline[Address(0, 1)] = Cell(.boolean(true))
        let link = GoogleLink(spreadsheetID: "test_sheet_0", workbook: Workbook(title: "Test", sheets: [baseline]), clipped: false)
        var local = baseline
        local[Address(0, 0)] = Cell(.number(11))
        local[Address(0, 1)] = Cell()
        let edits = link.edits(in: Workbook(title: "Test", sheets: [local]))
        XCTAssertEqual(edits.count, 2)
        XCTAssertNil(edits[1].after)
        XCTAssertEqual(try link.plan(edits, against: Workbook(title: "Test", sheets: [baseline])).pending, edits)
        XCTAssertTrue(try link.plan(edits, against: Workbook(title: "Test", sheets: [local])).pending.isEmpty)
        baseline[Address(0, 0)] = Cell(.number(12))
        let changed = Workbook(title: "Test", sheets: [baseline])
        let plan = try link.plan(edits, against: changed)
        XCTAssertEqual(plan.conflicts.count, 1)
        XCTAssertEqual(plan.conflicts.first?.folioValue, .number(11))
        XCTAssertEqual(plan.conflicts.first?.googleValue, .number(12))
        XCTAssertEqual(plan.pending, [edits[1]])
        let location = edits[0].location
        let keepGoogle = try link.plan(edits, against: changed, choices: [location: .useGoogle])
        XCTAssertTrue(keepGoogle.conflicts.isEmpty)
        XCTAssertEqual(keepGoogle.pending, [edits[1]])
        let keepLocal = try link.plan(edits, against: changed, choices: [location: .keepFolio(expectedGoogleValue: .number(12))])
        XCTAssertTrue(keepLocal.conflicts.isEmpty)
        XCTAssertEqual(keepLocal.pending, edits)
        baseline[Address(0, 0)] = Cell(.number(13))
        let changedAgain = Workbook(title: "Test", sheets: [baseline])
        let recheck = try link.plan(edits, against: changedAgain, choices: [location: .keepFolio(expectedGoogleValue: .number(12))])
        XCTAssertEqual(recheck.conflicts.first?.googleValue, .number(13))
    }

    func testGoogleRequestsReadAndWriteTypedCells() async throws {
        let id = try GoogleSheetsClient.spreadsheetID(from: "https://docs.google.com/spreadsheets/d/test_sheet_0/edit#gid=0")
        XCTAssertEqual(id, "test_sheet_0")
        XCTAssertThrowsError(try GoogleSheetsClient.spreadsheetID(from: "https://another.example/spreadsheets/d/test_sheet_0/edit"))
        let client = GoogleSheetsClient(accessToken: "fake") { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fake")
            let data: String
            if request.httpMethod == "POST" {
                XCTAssertEqual(url.path, "/v4/spreadsheets/test_sheet_0:batchUpdate")
                let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
                let requests = try XCTUnwrap(payload["requests"] as? [[String: Any]])
                XCTAssertEqual(requests.count, 1)
                let update = try XCTUnwrap(requests[0]["updateCells"] as? [String: Any])
                XCTAssertEqual(update["fields"] as? String, "userEnteredValue")
                let start = try XCTUnwrap(update["start"] as? [String: Int])
                XCTAssertEqual(start, ["sheetId": 0, "rowIndex": 0, "columnIndex": 0])
                let rows = try XCTUnwrap(update["rows"] as? [[String: Any]])
                let values = try XCTUnwrap(rows[0]["values"] as? [[String: Any]])
                XCTAssertEqual((values[0]["userEnteredValue"] as? [String: String])?["formulaValue"], "=4+4")
                XCTAssertTrue(values[1].isEmpty)
                data = "{}"
            } else {
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                if let range = items?.first(where: { $0.name == "ranges" })?.value {
                    XCTAssertEqual(range, "'O''Brien + Co'!A1:D20")
                    XCTAssertTrue(url.absoluteString.contains("%2B"))
                    data = #"{"sheets":[{"properties":{"sheetId":0},"data":[{"rowData":[{"values":[{"userEnteredValue":{"formulaValue":"=2+2"},"formattedValue":"4"},{"userEnteredValue":{"stringValue":"001"}}]}]}]}]}"#
                } else {
                    data = #"{"properties":{"title":"Studio"},"sheets":[{"properties":{"sheetId":0,"title":"O'Brien + Co","sheetType":"GRID","gridProperties":{"rowCount":20,"columnCount":4}}}]}"#
                }
            }
            return (Data(data.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let (original, link) = try await client.fetch(id)
        XCTAssertEqual(original.title, "Studio")
        XCTAssertEqual(original.sheets[0][Address(0, 0)].importedDisplay, "4")
        XCTAssertEqual(original.sheets[0][Address(0, 1)].input, .text("001"))
        var edited = original
        edited.sheets[0][Address(0, 0)].input = .formula("=4+4")
        edited.sheets[0][Address(0, 1)] = Cell()
        try await client.push(link.edits(in: edited), spreadsheetID: id)
    }
}
