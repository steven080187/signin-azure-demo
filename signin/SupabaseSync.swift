import Foundation

nonisolated struct SupabaseRemoteSession: Codable, Sendable {
    nonisolated struct RemoteUser: Codable, Sendable {
        let id: String
        let email: String?
    }

    let accessToken: String
    let refreshToken: String
    let expiresAt: Date
    let user: RemoteUser

    var isExpired: Bool {
        expiresAt <= Date().addingTimeInterval(60)
    }
}

nonisolated struct RemotePatientRecord: Decodable, Sendable {
    let id: String
    let full_name: String
    let mrn: String?
}

enum SupabaseSyncError: LocalizedError {
    case missingSession
    case invalidResponse
    case unexpectedStatus(Int, String)

    var errorDescription: String? {
        switch self {
        case .missingSession:
            return "Sign in with your Azure demo account to sync group attendance."
        case .invalidResponse:
            return "Azure demo sync returned an unreadable response."
        case let .unexpectedStatus(code, message):
            return message.isEmpty ? "Azure demo sync failed (\(code))." : message
        }
    }
}

actor SupabaseSyncClient {
    static let shared = SupabaseSyncClient()

    private struct TokenResponse: Decodable {
        struct RemoteUser: Decodable {
            let id: String
            let email: String?
        }

        let accessToken: String
        let refreshToken: String
        let expiresIn: Int
        let user: RemoteUser
    }

    private let baseURL = URL(string: "https://pfsbx-api-0412346.azurewebsites.net")!
    private let defaults = UserDefaults.standard
    private let sessionKey = "signin.azure-demo.session.v1"
    private let iso8601 = ISO8601DateFormatter()
    private let dbDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
    private let dbTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private var session: SupabaseRemoteSession?
    private var patientCache: [RemotePatientRecord] = []
    private var patientCacheLoadedAt: Date?

    init() {
        if let data = defaults.data(forKey: sessionKey),
           let saved = try? JSONDecoder().decode(SupabaseRemoteSession.self, from: data) {
            session = saved
        }
    }

    func currentSession() -> SupabaseRemoteSession? {
        session
    }

    func signIn(email: String, password: String) async throws -> SupabaseRemoteSession {
        var request = URLRequest(url: makeURL(path: "/api/mobile/auth/login", queryItems: []))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "email": email.trimmingCharacters(in: .whitespacesAndNewlines),
            "password": password,
        ])

        let token: TokenResponse = try await decode(request)
        let next = SupabaseRemoteSession(
            accessToken: token.accessToken,
            refreshToken: token.refreshToken,
            expiresAt: Date().addingTimeInterval(TimeInterval(token.expiresIn)),
            user: .init(id: token.user.id, email: token.user.email)
        )
        store(session: next)
        return next
    }

    func signOut() {
        store(session: nil)
        patientCache = []
        patientCacheLoadedAt = nil
    }

    func fetchPatients() async throws -> [RemotePatientRecord] {
        if let loadedAt = patientCacheLoadedAt,
           Date().timeIntervalSince(loadedAt) < 300,
           !patientCache.isEmpty {
            return patientCache
        }

        let session = try await ensureValidSession()
        var request = URLRequest(url: makeURL(path: "/api/mobile/patients", queryItems: []))
        request.httpMethod = "GET"
        authorized(&request, session: session)

        let rows: [RemotePatientRecord] = try await decode(request)
        patientCache = rows
        patientCacheLoadedAt = Date()
        return rows
    }

    func upsertGroupSession(
        sessionId: UUID,
        setup: SessionSetup,
        sessionEnd: SessionEnd?,
        pdfUpload: (data: Data, fileName: String)? = nil
    ) async throws -> SupabaseRemoteSession {
        let activeSession = try await ensureValidSession()
        let dateString = dbDateFormatter.string(from: setup.date)
        let startString = dbTimeFormatter.string(from: setup.startTime)
        let endString = sessionEnd.map { dbTimeFormatter.string(from: $0.endTime) }

        try await upsert(
            path: "/api/mobile/group-session",
            queryItems: [],
            bodyObject: [
                "sessionId": sessionId.uuidString.lowercased(),
                "setup": [
                    "location": setup.location,
                    "topic": setup.topic,
                    "counselorName": setup.counselorName,
                    "date": dateString,
                    "startTime": startString,
                ],
                "sessionEnd": sessionEnd.map { end in
                    [
                        "endTime": endString as Any,
                        "counselorSignName": end.counselorSignName,
                    ]
                } as Any,
                "pdf": pdfUpload.map { upload in
                    [
                        "fileName": upload.fileName,
                        "dataBase64": upload.data.base64EncodedString(),
                    ]
                } as Any,
            ],
            session: activeSession
        )

        return activeSession
    }

    func uploadGroupSessionPDF(
        sessionId: UUID,
        setup: SessionSetup,
        sessionEnd: SessionEnd,
        pdfData: Data,
        fileName: String
    ) async throws {
        _ = try await upsertGroupSession(
            sessionId: sessionId,
            setup: setup,
            sessionEnd: sessionEnd,
            pdfUpload: (data: pdfData, fileName: fileName)
        )
    }

    func upsertParticipant(
        signIn: ParticipantSignIn,
        sessionId: UUID,
        patientId: String?
    ) async throws {
        let activeSession = try await ensureValidSession()
        let signaturePayload = try JSONEncoder().encode(signIn.signature)
        let signatureObject = (try? JSONSerialization.jsonObject(with: signaturePayload)) as Any

        try await upsert(
            path: "/api/mobile/participant",
            queryItems: [],
            bodyObject: [
                "signIn": [
                    "id": signIn.id.uuidString.lowercased(),
                    "name": signIn.name,
                    "sageNumber": signIn.sageNumber.isEmpty ? nil : signIn.sageNumber,
                    "signature": signatureObject,
                    "signedAt": iso8601.string(from: signIn.signedAt),
                ],
                "sessionId": sessionId.uuidString.lowercased(),
                "patientId": patientId as Any,
            ],
            session: activeSession
        )
    }

    func deleteParticipant(signInId: UUID, sessionId: UUID, patientId: String?) async throws {
        let activeSession = try await ensureValidSession()

        try await delete(
            path: "/api/mobile/participant",
            queryItems: [],
            bodyObject: [
                "signInId": signInId.uuidString.lowercased(),
                "sessionId": sessionId.uuidString.lowercased(),
                "patientId": patientId as Any,
            ],
            session: activeSession
        )
    }

    private func ensureValidSession() async throws -> SupabaseRemoteSession {
        guard let session else { throw SupabaseSyncError.missingSession }
        if session.isExpired {
            store(session: nil)
            throw SupabaseSyncError.missingSession
        }
        return session
    }

    private func upsert(
        path: String,
        queryItems: [URLQueryItem],
        bodyObject: [String: Any?],
        session: SupabaseRemoteSession
    ) async throws {
        var request = URLRequest(url: makeURL(path: path, queryItems: queryItems))
        request.httpMethod = "POST"
        authorized(&request, session: session)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("resolution=merge-duplicates,return=minimal", forHTTPHeaderField: "Prefer")
        request.httpBody = try JSONSerialization.data(withJSONObject: sanitize(bodyObject))
        _ = try await perform(request)
    }

    private func delete(
        path: String,
        queryItems: [URLQueryItem],
        bodyObject: [String: Any?]? = nil,
        session: SupabaseRemoteSession
    ) async throws {
        var request = URLRequest(url: makeURL(path: path, queryItems: queryItems))
        request.httpMethod = "DELETE"
        authorized(&request, session: session)
        if let bodyObject {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: sanitize(bodyObject))
        }
        request.setValue("return=minimal", forHTTPHeaderField: "Prefer")
        _ = try await perform(request)
    }

    private func makeURL(path: String, queryItems: [URLQueryItem]) -> URL {
        let cleanedPath = path.hasPrefix("/") ? String(path.dropFirst()) : path
        var components = URLComponents(url: baseURL.appendingPathComponent(cleanedPath), resolvingAgainstBaseURL: false)!
        components.queryItems = queryItems.isEmpty ? nil : queryItems
        return components.url!
    }

    private func sanitize(_ object: [String: Any?]) -> [String: Any] {
        object.reduce(into: [String: Any]()) { partial, pair in
            guard let value = pair.value else { return }
            partial[pair.key] = value
        }
    }

    private func authorized(_ request: inout URLRequest, session: SupabaseRemoteSession) {
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
    }

    private func decode<T: Decodable>(_ request: URLRequest) async throws -> T {
        let (data, _) = try await perform(request)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw SupabaseSyncError.invalidResponse
        }
    }

    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw SupabaseSyncError.invalidResponse
        }

        guard (200..<300).contains(http.statusCode) else {
            let message = parseErrorMessage(from: data)
            throw SupabaseSyncError.unexpectedStatus(http.statusCode, message)
        }

        return (data, http)
    }

    private func parseErrorMessage(from data: Data) -> String {
        guard !data.isEmpty else { return "" }
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let message = object["message"] as? String, !message.isEmpty {
                return message
            }
            if let error = object["error_description"] as? String, !error.isEmpty {
                return error
            }
            if let error = object["error"] as? String, !error.isEmpty {
                return error
            }
            if let hint = object["hint"] as? String, !hint.isEmpty {
                return hint
            }
        }
        return String(decoding: data, as: UTF8.self)
    }

    private func store(session: SupabaseRemoteSession?) {
        self.session = session
        if let session, let data = try? JSONEncoder().encode(session) {
            defaults.set(data, forKey: sessionKey)
        } else {
            defaults.removeObject(forKey: sessionKey)
        }
    }
}
