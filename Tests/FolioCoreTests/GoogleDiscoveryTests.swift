import FolioCore
import Foundation
import XCTest

final class GoogleDiscoveryTests: XCTestCase {
    func testSharedSpreadsheetQueryEscapesTitlesAndPaginates() async throws {
        let client = GoogleDriveClient(accessToken: "mock") { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.host, "www.googleapis.com")
            XCTAssertEqual(url.path, "/drive/v3/files")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer mock")
            let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            let fields = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
            XCTAssertEqual(fields["q"], #"mimeType = 'application/vnd.google-apps.spreadsheet' and trashed = false and sharedWithMe = true and name contains 'O\'Brien + R&D\\2026'"#)
            XCTAssertEqual(fields["pageToken"], "next+page")
            XCTAssertEqual(fields["orderBy"], "sharedWithMeTime desc,name_natural")
            XCTAssertEqual(fields["supportsAllDrives"], "true")
            XCTAssertEqual(fields["includeItemsFromAllDrives"], "true")
            XCTAssertTrue(url.absoluteString.contains("next%2Bpage"))
            let response = #"{"nextPageToken":"last","files":[{"id":"test_sheet","name":"Budget","sharedWithMeTime":"2026-03-05T13:00:00.123Z","modifiedTime":"2026-03-05T13:00:00Z","owners":[{"displayName":"Finance"}],"capabilities":{"canEdit":false}}]}"#
            return (Data(response.utf8), self.response(url))
        }
        let page = try await client.spreadsheets(in: .shared, titlePrefix: #"O'Brien + R&D\2026"#, pageToken: "next+page")
        let sheet = try XCTUnwrap(page.files?.first)
        XCTAssertEqual(page.nextPageToken, "last")
        XCTAssertEqual(sheet.ownerLabel, "Finance")
        XCTAssertEqual(sheet.capabilities?.canEdit, false)
        XCTAssertNotNil(sheet.date(in: .shared))
    }

    func testRecentStarredAndAllUseDifferentQueries() async throws {
        for (collection, filter, order) in [
            (GoogleSheetCollection.recent, " and viewedByMeTime > '1970-01-01T00:00:00Z'", "viewedByMeTime desc,name_natural"),
            (.starred, " and starred = true", "modifiedTime desc,name_natural"),
            (.all, "", "modifiedTime desc,name_natural")
        ] {
            let client = GoogleDriveClient(accessToken: "mock") { request in
                let url = try XCTUnwrap(request.url)
                let parameters = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
                XCTAssertEqual(parameters.first { $0.name == "q" }?.value,
                               "mimeType = 'application/vnd.google-apps.spreadsheet' and trashed = false" + filter)
                XCTAssertEqual(parameters.first { $0.name == "orderBy" }?.value, order)
                return (Data(#"{"incompleteSearch":true}"#.utf8), self.response(url))
            }
            let page = try await client.spreadsheets(in: collection)
            XCTAssertEqual(page.incompleteSearch, true)
            XCTAssertNil(page.nextPageToken)
        }
    }

    func testDriveErrorsTellThePickerWhenToReconnect() async throws {
        for (reason, failure) in [
            ("ACCESS_TOKEN_SCOPE_INSUFFICIENT", GoogleDriveFailure.needsPermission),
            ("SERVICE_DISABLED", .apiDisabled)
        ] {
            let client = GoogleDriveClient(accessToken: "mock") { request in
                let url = try XCTUnwrap(request.url)
                let body = #"{"error":{"details":[{"reason":"\#(reason)"}]}}"#
                return (Data(body.utf8), self.response(url, status: 403))
            }
            do {
                _ = try await client.spreadsheets(in: .all)
                XCTFail("Expected Drive request failure")
            } catch {
                XCTAssertEqual(error as? GoogleDriveFailure, failure)
            }
        }
    }

    func testSheetsFetchBatchesTabsAndPreservesTabOrder() async throws {
        var urlCount = 0
        let client = GoogleSheetsClient(accessToken: "mock") { request in
            let url = try XCTUnwrap(request.url)
            let queryItems = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            let ranges = queryItems.filter { $0.name == "ranges" }.compactMap(\.value)
            urlCount += 1
            if ranges.isEmpty {
                let body = #"{"properties":{"title":"Batched"},"sheets":[{"properties":{"sheetId":0,"title":"First","sheetType":"GRID","gridProperties":{"rowCount":20,"columnCount":4}}},{"properties":{"sheetId":9,"title":"Second","sheetType":"GRID","gridProperties":{"rowCount":5,"columnCount":4}}}]}"#
                return (Data(body.utf8), self.response(url))
            }
            XCTAssertEqual(ranges, ["'First'!A1:D20", "'Second'!A1:D5"])
            let body = #"{"sheets":[{"properties":{"sheetId":9},"data":[{"rowData":[{"values":[{"userEnteredValue":{"numberValue":9}}]}]}]},{"properties":{"sheetId":0},"data":[{"rowData":[{"values":[{"userEnteredValue":{"numberValue":2}}]}]}]}]}"#
            return (Data(body.utf8), self.response(url))
        }
        let prior = Sheet(name: "Previous name", googleID: 0)
        let (book, _) = try await client.fetch("test_sheet_0", keeping: Workbook(title: "Old", sheets: [prior]))
        XCTAssertEqual(urlCount, 2)
        XCTAssertEqual(book.sheets.map(\.name), ["First", "Second"])
        XCTAssertEqual(book.sheets[0].id, prior.id)
        XCTAssertEqual(book.sheets[0][Address(0, 0)].input, .number(2))
        XCTAssertEqual(book.sheets[1][Address(0, 0)].input, .number(9))
    }

    private func response(_ url: URL, status: Int = 200) -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
    }
}
