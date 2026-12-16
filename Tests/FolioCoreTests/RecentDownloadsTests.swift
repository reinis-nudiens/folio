import FolioCore
import Foundation
import XCTest

final class RecentDownloadsTests: XCTestCase {
    func testOnlySuggestsCompletedWorkbookFilesInDownloadsRoot() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let matched = ["Report.XLSX", "Orders.csv", "Prices.tsv", "Budget.folio"]
        for name in matched + ["image.png", "book.xls", "upload.xlsx.crdownload", "~$Budget.xlsx", ".cache.csv"] {
            try Data([1]).write(to: folder.appendingPathComponent(name))
        }
        try Data().write(to: folder.appendingPathComponent("Blank.xlsx"))
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Directory.xlsx"), withIntermediateDirectories: false)
        try Data([1]).write(to: folder.appendingPathComponent("Directory.xlsx/Nested.csv"))
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("Alias.csv"),
                                                   withDestinationURL: folder.appendingPathComponent("Orders.csv"))
        let suggested = try RecentDownloads.workbooks(in: folder)
        XCTAssertEqual(Set(suggested.map { $0.url.lastPathComponent }), Set(matched))
    }

    func testRecentWindowUsesWhenFilesWereAddedAndLimitsTheList() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for index in 0..<6 {
            try Data([1]).write(to: folder.appendingPathComponent("Download \(index).csv"))
        }
        let now = Date()
        let later = now.addingTimeInterval(49 * 60 * 60)
        try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: folder.appendingPathComponent("Download 0.csv").path)
        XCTAssertEqual(try RecentDownloads.workbooks(in: folder, now: now).count, 4)
        XCTAssertTrue(try RecentDownloads.workbooks(in: folder, now: later).isEmpty)
    }
}
