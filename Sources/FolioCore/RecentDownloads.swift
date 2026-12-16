import Foundation

public struct DownloadedWorkbook: Identifiable, Equatable, Sendable {
    public let url: URL
    public let addedAt: Date
    public var id: URL { url }
}

public enum RecentDownloads {
    private static let maximumAge: TimeInterval = 48 * 60 * 60
    private static let maximumSuggestions = 4

    public static func workbooks(in folder: URL, now: Date = Date()) throws -> [DownloadedWorkbook] {
        let keys: Set<URLResourceKey> = [
            .addedToDirectoryDateKey, .creationDateKey, .fileSizeKey, .isRegularFileKey, .isAliasFileKey, .isSymbolicLinkKey
        ]
        let files = try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
        )
        let cutoff = now.addingTimeInterval(-maximumAge)
        let candidates = files.compactMap { url -> DownloadedWorkbook? in
            guard WorkbookFormat(file: url) != nil, !url.lastPathComponent.hasPrefix("~$"),
                  let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
                  values.isAliasFile != true, values.isSymbolicLink != true, (values.fileSize ?? 0) > 0,
                  let added = values.addedToDirectoryDate ?? values.creationDate, (cutoff...now).contains(added) else { return nil }
            return DownloadedWorkbook(url: url, addedAt: added)
        }
        let sorted = candidates.sorted { lhs, rhs in
            if lhs.addedAt != rhs.addedAt { return lhs.addedAt > rhs.addedAt }
            return lhs.url.lastPathComponent < rhs.url.lastPathComponent
        }
        return Array(sorted.prefix(maximumSuggestions))
    }
}
