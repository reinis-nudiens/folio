import AppKit
import CryptoKit
import FolioCore
import Foundation
import Network
import Security

@MainActor
final class GoogleAccount {
    struct Client: Codable, Sendable {
        let client_id: String
        let client_secret: String
    }

    private struct Credentials: Decodable { let installed: Client }
    private struct Tokens: Codable {
        let access_token: String
        let refresh_token: String?
        let expires_in: TimeInterval
        let scope: String?
    }

    private struct Session: Codable, Sendable {
        let access: String
        let refresh: String?
        let expires: Date
        let scopes: Set<String>?

        init(_ tokens: Tokens, prior: Session? = nil, requested: Set<String>? = nil) {
            access = tokens.access_token
            refresh = tokens.refresh_token ?? prior?.refresh
            scopes = tokens.scope.map { Set($0.split(separator: " ").map(String.init)) } ?? prior?.scopes ?? requested
            expires = Date().addingTimeInterval(tokens.expires_in)
        }
    }

    private var session: Session?
    private var client: Client?
    func loadSavedCredentials() async throws {
        let saved = try await Task.detached(priority: .userInitiated) {
            let client = try Self.read("client", as: Client.self)
            let session = client == nil ? nil : try Self.read("session", as: Session.self)
            return (client, session)
        }.value
        try Task.checkCancellation()
        (client, session) = saved
    }

    var hasClient: Bool { client != nil }
    var signedIn: Bool { session != nil }
    var canBrowseDrive: Bool { session?.scopes?.contains(GoogleScopes.driveMetadata) == true }

    func configure(_ url: URL) throws {
        let credentials: Credentials
        do {
            credentials = try JSONDecoder().decode(Credentials.self, from: Data(contentsOf: url))
        } catch {
            throw FolioError.message("Choose the OAuth JSON for a Google Desktop app client.")
        }
        let client = credentials.installed
        guard client.client_id.hasSuffix(".apps.googleusercontent.com"), !client.client_secret.isEmpty else {
            throw FolioError.message("This file is missing the Google Desktop OAuth client ID or secret.")
        }
        try store(client, key: "client")
        self.client = client
        try signOut()
    }

    func signIn(includeDrive: Bool) async throws {
        guard let client else { throw FolioError.message("Add your Google Desktop OAuth client first.") }
        let scopes = includeDrive ? [GoogleScopes.spreadsheets, GoogleScopes.driveMetadata] : [GoogleScopes.spreadsheets]
        let verifier = try randomCode()
        let state = try randomCode()
        let challenge = base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let server = LoopbackServer(state: state)
        let (code, redirect) = try await server.receive { redirect in
            var authorization = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
            authorization.queryItems = [
                URLQueryItem(name: "client_id", value: client.client_id),
                URLQueryItem(name: "redirect_uri", value: redirect),
                URLQueryItem(name: "response_type", value: "code"),
                URLQueryItem(name: "scope", value: scopes.joined(separator: " ")),
                URLQueryItem(name: "access_type", value: "offline"),
                URLQueryItem(name: "prompt", value: "consent"),
                URLQueryItem(name: "state", value: state),
                URLQueryItem(name: "code_challenge", value: challenge),
                URLQueryItem(name: "code_challenge_method", value: "S256")
            ]
            return NSWorkspace.shared.open(authorization.url!)
        }
        let tokens = try await exchange(client, fields: [
            ("code", code), ("redirect_uri", redirect), ("code_verifier", verifier), ("grant_type", "authorization_code")
        ])
        try Task.checkCancellation()
        let session = Session(tokens, requested: Set(scopes))
        guard session.scopes?.contains(GoogleScopes.spreadsheets) == true else {
            throw FolioError.message("Approve Google Sheets access to open and sync spreadsheets.")
        }
        try store(session, key: "session")
        self.session = session
    }

    func signOut() throws {
        let status = SecItemDelete(Self.keyQuery("session") as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw FolioError.message("Folio couldn’t remove the Google session from Keychain (\(status)).")
        }
        session = nil
    }

    func accessToken() async throws -> String {
        guard let session, let client else { throw FolioError.message("Sign in to Google to sync this workbook.") }
        if session.expires.timeIntervalSinceNow > 60 { return session.access }
        guard let refresh = session.refresh else { throw GoogleDriveFailure.signInExpired }
        let tokens = try await exchange(client, fields: [("refresh_token", refresh), ("grant_type", "refresh_token")])
        try Task.checkCancellation()
        guard self.session?.access == session.access, self.client?.client_id == client.client_id else {
            if let current = self.session, current.expires.timeIntervalSinceNow > 60 { return current.access }
            throw CancellationError()
        }
        let updated = Session(tokens, prior: session)
        try store(updated, key: "session")
        self.session = updated
        return updated.access
    }

    private func exchange(_ client: Client, fields: [(String, String)]) async throws -> Tokens {
        let fields = fields + [("client_id", client.client_id), ("client_secret", client.client_secret)]
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let form = fields.map { name, value in "\(name)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(form.joined(separator: "&").utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let code = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            if code == "invalid_grant" && fields.contains(where: { $0 == ("grant_type", "refresh_token") }) {
                throw GoogleDriveFailure.signInExpired
            }
            if code == "invalid_grant" { throw FolioError.message("Google rejected the authorization code. Try signing in again.") }
            throw FolioError.message("Google couldn’t authorize Folio (\((response as? HTTPURLResponse)?.statusCode ?? 0)). Check your Desktop OAuth configuration.")
        }
        return try JSONDecoder().decode(Tokens.self, from: data)
    }

    private func randomCode() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw FolioError.message("Folio couldn’t create a secure Google sign-in request.")
        }
        return base64URL(Data(bytes))
    }

    private func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private nonisolated static func keyQuery(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.folio.workbooks.google", kSecAttrAccount as String: key]
    }

    private func store<T: Encodable>(_ value: T, key: String) throws {
        let query = Self.keyQuery(key)
        let data = try JSONEncoder().encode(value)
        let changes = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(changes) { _, value in value } as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw FolioError.message("Folio couldn’t save Google credentials to Keychain (\(status)).")
        }
    }

    private nonisolated static func read<T: Decodable>(_ key: String, as type: T.Type) throws -> T? {
        var query = keyQuery(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw FolioError.message("Allow Folio to access its Google credentials in macOS Keychain and try again.")
        }
        return try? JSONDecoder().decode(type, from: data)
    }
}

private final class LoopbackServer: @unchecked Sendable {
    private let state: String
    private let queue = DispatchQueue(label: "Folio.GoogleCallback")
    private var listener: NWListener?
    private var continuation: CheckedContinuation<(String, String), Error>?
    private var redirect: String?
    private var cancelled = false
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var timeout: DispatchWorkItem?

    init(state: String) { self.state = state }

    func receive(open: @escaping @MainActor (String) -> Bool) async throws -> (String, String) {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(String, String), Error>) in
                queue.async {
                    guard !self.cancelled else { continuation.resume(throwing: CancellationError()); return }
                    self.continuation = continuation
                    self.start(open: open)
                }
            }
        } onCancel: {
            self.queue.async {
                self.cancelled = true
                self.finish(.failure(CancellationError()))
            }
        }
    }

    private func start(open: @escaping @MainActor (String) -> Bool) {
        do {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(IPv4Address("127.0.0.1")!), port: .any)
            let listener = try NWListener(using: parameters)
            self.listener = listener
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard let self else { return }
                switch state {
                case .ready:
                    guard let port = listener?.port, self.redirect == nil else { return }
                    let redirect = "http://127.0.0.1:\(port.rawValue)/oauth"
                    self.redirect = redirect
                    Task { @MainActor in
                        if !open(redirect) {
                            self.queue.async { self.finish(.failure(FolioError.message("Folio couldn’t open your default browser."))) }
                        }
                    }
                case .failed(let error): self.finish(.failure(error))
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self, self.connections.count < 12 else { connection.cancel(); return }
                self.connections[ObjectIdentifier(connection)] = connection
                connection.start(queue: self.queue)
                self.read(connection, data: Data())
            }
            listener.start(queue: queue)
            let timeout = DispatchWorkItem { [weak self] in
                self?.finish(.failure(FolioError.message("Google sign-in timed out. Try again.")))
            }
            self.timeout = timeout
            queue.asyncAfter(deadline: .now() + 180, execute: timeout)
        } catch { finish(.failure(error)) }
    }

    private func read(_ connection: NWConnection, data: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] bytes, _, complete, error in
            guard let self else { connection.cancel(); return }
            let request = data + (bytes ?? Data())
            if request.count > 16_384 || error != nil { self.close(connection); return }
            if let headers = request.range(of: Data("\r\n\r\n".utf8)) {
                let text = String(decoding: request[..<headers.lowerBound], as: UTF8.self)
                self.respond(connection, text: text)
            } else if complete { self.close(connection) }
            else { self.read(connection, data: request) }
        }
    }

    private func respond(_ connection: NWConnection, text: String) {
        let method = text.components(separatedBy: "\r\n").first?.split(separator: " ") ?? []
        let parts = method.count == 3 && method[0] == "GET" ? URLComponents(string: String(method[1])) : nil
        let query = parts?.queryItems ?? []
        let returnedState = query.first { $0.name == "state" }?.value
        var result: Result<(String, String), Error>?
        if parts?.path == "/oauth", returnedState == state, let redirect {
            if let code = query.first(where: { $0.name == "code" })?.value, !code.isEmpty {
                result = .success((code, redirect))
            } else if query.contains(where: { $0.name == "error" }) {
                result = .failure(FolioError.message("Google sign-in was declined or interrupted."))
            }
        }
        let message = result == nil ? "This sign-in request is invalid." : "You can close this tab and return to Folio."
        let body = "<!doctype html><meta charset=utf-8><title>Folio</title><p>\(message)</p>"
        let status = result == nil ? "400 Bad Request" : "200 OK"
        let response = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n\(body)"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self] _ in
            self?.close(connection)
            if let result { self?.finish(result) }
        })
    }

    private func close(_ connection: NWConnection) {
        connections.removeValue(forKey: ObjectIdentifier(connection))
        connection.cancel()
    }

    private func finish(_ result: Result<(String, String), Error>) {
        guard let continuation else { return }
        self.continuation = nil
        timeout?.cancel()
        listener?.cancel()
        listener = nil
        connections.values.forEach { $0.cancel() }
        connections.removeAll()
        continuation.resume(with: result)
    }
}
