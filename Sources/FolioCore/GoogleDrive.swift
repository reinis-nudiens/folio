import Foundation

public enum GoogleScopes {
    public static let spreadsheets = "https://www.googleapis.com/auth/spreadsheets"
    public static let driveMetadata = "https://www.googleapis.com/auth/drive.metadata.readonly"
}

public typealias GoogleTransport = (URLRequest) async throws -> (Data, HTTPURLResponse)

func googleTransport(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let response = response as? HTTPURLResponse else {
        throw FolioError.message("Google sent an invalid response.")
    }
    return (data, response)
}

public enum GoogleSheetCollection: String, CaseIterable, Identifiable, Sendable {
    case recent, shared, starred, all

    public var id: Self { self }

    public var title: String {
        switch self {
        case .recent: return "Recent"
        case .shared: return "Shared with me"
        case .starred: return "Starred"
        case .all: return "All sheets"
        }
    }

    var filter: String? {
        switch self {
        case .recent: return "viewedByMeTime > '1970-01-01T00:00:00Z'"
        case .shared: return "sharedWithMe = true"
        case .starred: return "starred = true"
        case .all: return nil
        }
    }

    var order: String {
        switch self {
        case .recent: return "viewedByMeTime desc,name_natural"
        case .shared: return "sharedWithMeTime desc,name_natural"
        case .starred, .all: return "modifiedTime desc,name_natural"
        }
    }
}

public struct GoogleSpreadsheet: Decodable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let modifiedTime: Date?
    public let viewedByMeTime: Date?
    public let sharedWithMeTime: Date?
    public let starred: Bool?
    public let ownedByMe: Bool?
    public let driveId: String?
    public let owners: [Owner]?
    public let capabilities: Capabilities?

    public struct Owner: Decodable, Equatable, Sendable { public let displayName: String? }
    public struct Capabilities: Decodable, Equatable, Sendable { public let canEdit: Bool? }

    public var ownerLabel: String? {
        if ownedByMe == true { return "Owned by you" }
        return owners?.first?.displayName ?? (driveId == nil ? nil : "Shared drive")
    }

    public func date(in collection: GoogleSheetCollection) -> Date? {
        switch collection {
        case .recent: return viewedByMeTime ?? modifiedTime
        case .shared: return sharedWithMeTime ?? modifiedTime
        case .starred, .all: return modifiedTime
        }
    }
}

public struct GoogleSpreadsheetPage: Decodable, Sendable {
    public let nextPageToken: String?
    public let incompleteSearch: Bool?
    public let files: [GoogleSpreadsheet]?
}

public enum GoogleDriveFailure: LocalizedError, Equatable {
    case needsPermission
    case apiDisabled
    case signInExpired

    public var errorDescription: String? {
        switch self {
        case .needsPermission: return "Connect Google Drive to list spreadsheets."
        case .apiDisabled: return "The Google Drive API is disabled for this OAuth client’s Cloud project."
        case .signInExpired: return "Your Google sign-in expired. Sign in again to browse spreadsheets."
        }
    }
}

public final class GoogleDriveClient {
    private let accessToken: String
    private let transport: GoogleTransport

    public init(accessToken: String, transport: GoogleTransport? = nil) {
        self.accessToken = accessToken
        self.transport = transport ?? googleTransport
    }

    public func spreadsheets(
        in collection: GoogleSheetCollection, titlePrefix: String = "", pageToken: String? = nil
    ) async throws -> GoogleSpreadsheetPage {
        var conditions = ["mimeType = 'application/vnd.google-apps.spreadsheet'", "trashed = false"]
        if let filter = collection.filter { conditions.append(filter) }
        let title = titlePrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty {
            let escaped = title.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
            conditions.append("name contains '\(escaped)'")
        }
        var query = [
            URLQueryItem(name: "q", value: conditions.joined(separator: " and ")),
            URLQueryItem(name: "corpora", value: "user"),
            URLQueryItem(name: "includeItemsFromAllDrives", value: "true"),
            URLQueryItem(name: "supportsAllDrives", value: "true"),
            URLQueryItem(name: "spaces", value: "drive"),
            URLQueryItem(name: "orderBy", value: collection.order),
            URLQueryItem(name: "pageSize", value: "50"),
            URLQueryItem(name: "fields", value: "nextPageToken,incompleteSearch,files(id,name,modifiedTime,viewedByMeTime,sharedWithMeTime,starred,ownedByMe,driveId,owners(displayName),capabilities(canEdit))")
        ]
        if let pageToken { query.append(URLQueryItem(name: "pageToken", value: pageToken)) }
        var url = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        url.queryItems = query
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let address = url.url else { throw FolioError.message("Folio couldn’t create the Google Drive request.") }
        var request = URLRequest(url: address)
        request.setValue("Bearer " + accessToken, forHTTPHeaderField: "Authorization")
        let (data, response) = try await transport(request)
        guard (200..<300).contains(response.statusCode) else {
            if response.statusCode == 401 { throw GoogleDriveFailure.signInExpired }
            let error = try? JSONDecoder().decode(DriveErrorResponse.self, from: data).error
            let reasons = Set((error?.details ?? []).compactMap(\.reason) + (error?.errors ?? []).compactMap(\.reason))
            if !reasons.isDisjoint(with: ["SERVICE_DISABLED", "accessNotConfigured"]) {
                throw GoogleDriveFailure.apiDisabled
            }
            if !reasons.isDisjoint(with: ["ACCESS_TOKEN_SCOPE_INSUFFICIENT", "insufficientPermissions"]) {
                throw GoogleDriveFailure.needsPermission
            }
            throw FolioError.message(error?.message ?? "Google Drive returned HTTP \(response.statusCode).")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            let formatted = ISO8601DateFormatter()
            formatted.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatted.date(from: text) { return date }
            formatted.formatOptions = [.withInternetDateTime]
            if let date = formatted.date(from: text) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid Google Drive timestamp")
        }
        return try decoder.decode(GoogleSpreadsheetPage.self, from: data)
    }
}

private struct DriveErrorResponse: Decodable {
    let error: Detail

    struct Detail: Decodable {
        let message: String?
        let details: [Reason]?
        let errors: [Reason]?
    }

    struct Reason: Decodable { let reason: String? }
}
