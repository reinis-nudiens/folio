import FolioCore
import Foundation

enum ExampleWorkbooks {
    static func all() -> [LibraryItem] {
        [LibraryItem(workbook: budget()), LibraryItem(workbook: tracker()), LibraryItem(workbook: orders())]
    }

    private static let purple = "57449A"
    private static let muted = "777187"
    private static let dark = "28243A"
    private static let wash = "F0ECFB"
    private static let paper = "FAF9FD"

    private static func budget() -> Workbook {
        var overview = Sheet(name: "Overview")
        overview.widths = [0: 196, 1: 133, 2: 116, 3: 116, 4: 118, 5: 114, 6: 165]
        write(&overview, 0, ["Studio budget"], style: CellStyle(bold: true, foreground: dark))
        write(&overview, 1, ["June 2026  ·  Operating costs"], style: CellStyle(foreground: muted))
        write(&overview, 3, ["Category", "Owner", "Planned", "Actual", "Remaining", "Status", "Notes"],
              style: CellStyle(bold: true, fill: wash, foreground: purple))
        let rows: [(String, String, Int, Int, String, String)] = [
            ("Art direction", "Maya", 2400, 2150, "On track", "Brand refresh"),
            ("Production", "Jordan", 3800, 3420, "On track", "Main shoot"),
            ("Equipment", "Lee", 1200, 1320, "Over budget", "Lighting rental"),
            ("Software", "Maya", 680, 620, "On track", "Annual renewals"),
            ("Freelancers", "Sam", 2500, 2080, "On track", "Illustration"),
            ("Travel", "Jordan", 940, 780, "On track", "Client workshop"),
            ("Contingency", "Lee", 800, 150, "On track", "")
        ]
        for (index, row) in rows.enumerated() {
            let offset = index + 4
            let number = offset + 1
            let background = index.isMultiple(of: 2) ? nil : paper
            write(&overview, offset, [row.0, row.1, String(row.2), String(row.3), "=C\(number)-D\(number)", row.4, row.5],
                  style: CellStyle(fill: background))
            for column in 2...4 {
                overview[Address(offset, column)].style.number = .euro
            }
            overview[Address(offset, 5)].style.foreground = row.4 == "Over budget" ? "A34D35" : "34705B"
            overview[Address(offset, 5)].style.fill = row.4 == "Over budget" ? "FCECE5" : "EBF7F1"
            overview[Address(offset, 6)].style.foreground = muted
        }
        write(&overview, 12, ["Total", "", "=SUM(C5:C11)", "=SUM(D5:D11)", "=SUM(E5:E11)", "", ""],
              style: CellStyle(bold: true, fill: wash, foreground: purple))
        for column in 2...4 { overview[Address(12, column)].style.number = .euro }
        write(&overview, 15, ["Budget used", "=D13/C13"], style: CellStyle(bold: true, foreground: dark))
        overview[Address(15, 1)].style.number = .percent
        write(&overview, 16, ["Budget left", "=E13"], style: CellStyle(foreground: muted))
        overview[Address(16, 1)].style.number = .euro

        var expenses = Sheet(name: "Expenses")
        expenses.widths = [0: 185, 1: 175, 2: 110, 3: 215]
        write(&expenses, 0, ["Vendor", "Category", "Amount", "Memo"], style: CellStyle(bold: true, fill: wash, foreground: purple))
        let charges = [
            ["North Studio", "Production", "2350", "Studio hire"],
            ["Lumen Rental", "Equipment", "1320", "Lighting kit"],
            ["Field & Type", "Freelancers", "980", "Lettering"],
            ["Linework", "Software", "420", "Team subscription"]
        ]
        for (offset, row) in charges.enumerated() {
            write(&expenses, offset + 1, row)
            expenses[Address(offset + 1, 2)].style.number = .euro
        }
        return Workbook(title: "Studio budget", sheets: [overview, expenses])
    }

    private static func tracker() -> Workbook {
        var sheet = Sheet(name: "Projects")
        sheet.widths = [0: 205, 1: 144, 2: 144, 3: 144]
        write(&sheet, 0, ["Project", "Lead", "Status", "Milestone"], style: CellStyle(bold: true, fill: wash, foreground: purple))
        for (index, row) in [
            ["New identity", "Maya", "In progress", "Creative review"],
            ["Summer campaign", "Jordan", "Planned", "Brief approval"],
            ["Photography archive", "Lee", "In progress", "Asset selection"],
            ["Packaging guide", "Sam", "Complete", "Handoff"]
        ].enumerated() {
            write(&sheet, index + 1, row, style: CellStyle(fill: index.isMultiple(of: 2) ? nil : paper))
        }
        return Workbook(title: "Project tracker", sheets: [sheet])
    }

    private static func orders() -> Workbook {
        var sheet = Sheet(name: "Orders")
        sheet.widths = [0: 200, 1: 128, 2: 128, 3: 128]
        write(&sheet, 0, ["Item", "Quantity", "Unit price", "Subtotal"], style: CellStyle(bold: true, fill: wash, foreground: purple))
        for (index, row) in [
            ["Print proofs", "8", "12", "=B2*C2"],
            ["Paper stock", "50", "2.5", "=B3*C3"],
            ["Sample boxes", "12", "8", "=B4*C4"]
        ].enumerated() {
            write(&sheet, index + 1, row, style: CellStyle(fill: index.isMultiple(of: 2) ? nil : paper))
            sheet[Address(index + 1, 2)].style.number = .euro
            sheet[Address(index + 1, 3)].style.number = .euro
        }
        write(&sheet, 5, ["Total", "", "", "=SUM(D2:D4)"], style: CellStyle(bold: true, fill: wash, foreground: purple))
        sheet[Address(5, 3)].style.number = .euro
        return Workbook(title: "Order log", sheets: [sheet])
    }

    private static func write(_ sheet: inout Sheet, _ row: Int, _ values: [String], style: CellStyle = CellStyle()) {
        for (column, value) in values.enumerated() {
            sheet[Address(row, column)] = Cell(CellInput(value), style: style)
        }
    }
}
