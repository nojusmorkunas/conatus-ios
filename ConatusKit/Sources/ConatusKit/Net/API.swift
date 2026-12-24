import Foundation

// The parts of the Conatus API the app uses, as Android's Api.kt. Writes send raw JSON text, so a
// retry sends exactly the same bytes.

/// An HTTP answer that wasn't a success.
public struct HTTPError: Error, Sendable {
    public var status: Int
    public var body: Data
    public var retryAfter: String?

    /// The server's own words for what went wrong, if it said.
    public var serverMessage: String? { String(data: body, encoding: .utf8).flatMap(errorMessage(from:)) }
}

/// Plain http to something that isn't on the local network.
public struct InsecureServerError: Error, Sendable {}

public struct ConatusAPI: Sendable {
    public let baseURL: URL
    private let session: URLSession
    private let token: @Sendable () -> String?

    /// [baseURL] ends in a slash, as normalizeServerURL makes it. [token] is the device token, or nil.
    public init(baseURL: URL, session: URLSession = .shared, token: @escaping @Sendable () -> String? = { nil }) {
        self.baseURL = baseURL
        self.session = session
        self.token = token
    }

    // MARK: Plumbing

    private func url(_ path: String, query: [(String, String?)] = []) -> URL {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        let items = query.compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } }
        if !items.isEmpty { components.queryItems = items }
        return components.url!
    }

    /// Sends a request and returns the body of a 2xx answer, or throws HTTPError, InsecureServerError or a URLError.
    @discardableResult
    func send(
        _ method: String, _ path: String, query: [(String, String?)] = [], body: String? = nil,
        idempotencyKey: String? = nil, authorization: String? = nil
    ) async throws -> Data {
        try await send(method, path, query: query, data: body.map { Data($0.utf8) }, contentType: "application/json", idempotencyKey: idempotencyKey, authorization: authorization)
    }

    /// The same with a body that isn't text. [timeout] is how long the server may stay silent.
    @discardableResult
    private func send(
        _ method: String, _ path: String, query: [(String, String?)] = [], data body: Data?, contentType: String,
        timeout: TimeInterval = 30, idempotencyKey: String? = nil, authorization: String? = nil
    ) async throws -> Data {
        let target = url(path, query: query)
        if target.scheme == "http", let host = target.host, !(await allowsPlainHttp(host: host)) { throw InsecureServerError() }
        var request = URLRequest(url: target)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        if let idempotencyKey { request.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key") }
        if let authorization = authorization ?? token().map({ "Bearer \($0)" }) {
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else {
            throw HTTPError(status: http.statusCode, body: data, retryAfter: http.value(forHTTPHeaderField: "Retry-After"))
        }
        return data
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        try JSONDecoder().decode(type, from: data)
    }

    private func get<T: Decodable>(_ path: String, query: [(String, String?)] = [], authorization: String? = nil) async throws -> T {
        try decode(T.self, try await send("GET", path, query: query, authorization: authorization))
    }

    // MARK: Endpoints

    public func health() async throws -> HealthDTO { try await get("api/health") }

    public func deviceToken(username: String, password: String, deviceName: String) async throws -> DeviceTokenDTO {
        let body: JSONObject = ["username": .string(username), "password": .string(password), "deviceName": .string(deviceName)]
        return try decode(DeviceTokenDTO.self, try await send("POST", "api/v1/auth/device-token", body: body.text))
    }

    public func deviceToken(code: String, codeVerifier: String) async throws -> DeviceTokenDTO {
        let body: JSONObject = ["code": .string(code), "codeVerifier": .string(codeVerifier)]
        return try decode(DeviceTokenDTO.self, try await send("POST", "api/v1/auth/device-token", body: body.text))
    }

    /// Revokes the token it's sent with. Servers before 1.3.3 don't have it.
    public func revokeDeviceToken(_ token: String) async throws {
        try await send("DELETE", "api/v1/auth/device-token", authorization: "Bearer \(token)")
    }

    /// [token] is only for checking a brand-new token before it's stored.
    public func context(token: String? = nil) async throws -> ContextDTO {
        try await get("api/v1/context", authorization: token.map { "Bearer \($0)" })
    }

    public func tasks(updatedSince: String?, cursor: String?, limit: Int = 100) async throws -> TaskPageDTO {
        try await get("api/v1/tasks", query: [("updatedSince", updatedSince), ("cursor", cursor), ("includeDeleted", "true"), ("limit", String(limit))])
    }

    public func task(_ id: String) async throws -> TaskDTO { try await get("api/v1/tasks/\(id)") }

    public func createTask(idempotencyKey: String, body: String) async throws -> CreatedDTO {
        try decode(CreatedDTO.self, try await send("POST", "api/v1/tasks", body: body, idempotencyKey: idempotencyKey))
    }

    public func updateTask(_ id: String, body: String) async throws { try await send("PATCH", "api/v1/tasks/\(id)", body: body) }
    public func deleteTask(_ id: String) async throws { try await send("DELETE", "api/v1/tasks/\(id)") }
    public func restoreTask(_ id: String) async throws { try await send("POST", "api/v1/trash/tasks/\(id)/restore") }
    public func restoreProject(_ id: String) async throws { try await send("POST", "api/v1/trash/projects/\(id)/restore") }

    public func projects() async throws -> [ProjectDTO] { try await get("api/v1/projects") }
    public func sections() async throws -> [SectionDTO] { try await get("api/v1/sections") }
    public func labels() async throws -> [LabelDTO] { try await get("api/v1/labels") }

    // Projects, sections and labels: create returns the new item; the rest only need to succeed.
    public func createProject(idempotencyKey: String?, body: String) async throws -> CreatedDTO {
        try decode(CreatedDTO.self, try await send("POST", "api/v1/projects", body: body, idempotencyKey: idempotencyKey))
    }

    public func updateProject(_ id: String, body: String) async throws { try await send("PATCH", "api/v1/projects/\(id)", body: body) }
    public func deleteProject(_ id: String) async throws { try await send("DELETE", "api/v1/projects/\(id)") }

    public func createSection(idempotencyKey: String?, body: String) async throws -> CreatedDTO {
        try decode(CreatedDTO.self, try await send("POST", "api/v1/sections", body: body, idempotencyKey: idempotencyKey))
    }

    public func updateSection(_ id: String, body: String) async throws { try await send("PATCH", "api/v1/sections/\(id)", body: body) }
    public func deleteSection(_ id: String) async throws { try await send("DELETE", "api/v1/sections/\(id)") }

    public func createLabel(idempotencyKey: String?, body: String) async throws -> CreatedDTO {
        try decode(CreatedDTO.self, try await send("POST", "api/v1/labels", body: body, idempotencyKey: idempotencyKey))
    }

    public func updateLabel(_ id: String, body: String) async throws { try await send("PATCH", "api/v1/labels/\(id)", body: body) }
    public func deleteLabel(_ id: String) async throws { try await send("DELETE", "api/v1/labels/\(id)") }

    public func filters() async throws -> [FilterDTO] { try await get("api/v1/filters") }

    public func createFilter(idempotencyKey: String?, body: String) async throws -> CreatedDTO {
        try decode(CreatedDTO.self, try await send("POST", "api/v1/filters", body: body, idempotencyKey: idempotencyKey))
    }

    public func updateFilter(_ id: String, body: String) async throws { try await send("PATCH", "api/v1/filters/\(id)", body: body) }
    public func deleteFilter(_ id: String) async throws { try await send("DELETE", "api/v1/filters/\(id)") }

    // Files and members change on the server only, so these need a connection.
    public func attachments(taskId: String) async throws -> [AttachmentDTO] {
        try await get("api/v1/attachments", query: [("taskId", taskId)])
    }

    /// Adds [data] to a task as a file. [filename] has no quotes or line breaks in it (see safeFileName).
    public func addAttachment(taskId: String, filename: String, contentType: String, data: Data) async throws -> AttachmentDTO {
        let boundary = "conatus-\(UUID().uuidString)"
        var body = Data()
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"taskId\"\r\n\r\n\(taskId)\r\n".utf8))
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\nContent-Type: \(contentType)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return try decode(AttachmentDTO.self, try await send("POST", "api/v1/attachments", data: body, contentType: "multipart/form-data; boundary=\(boundary)", timeout: 120))
    }

    public func attachment(_ id: String) async throws -> Data { try await send("GET", "api/v1/attachments/\(id)") }
    public func deleteAttachment(_ id: String) async throws { try await send("DELETE", "api/v1/attachments/\(id)") }

    public func members(projectId: String) async throws -> MembersDTO { try await get("api/v1/projects/\(projectId)/collaborators") }

    public func addMember(projectId: String, username: String, role: Role) async throws {
        let body: JSONObject = ["username": .string(username), "role": .string(role.rawValue)]
        try await send("POST", "api/v1/projects/\(projectId)/collaborators", body: body.text)
    }

    public func changeRole(projectId: String, userId: String, role: Role) async throws {
        let body: JSONObject = ["userId": .string(userId), "role": .string(role.rawValue)]
        try await send("PATCH", "api/v1/projects/\(projectId)/collaborators", body: body.text)
    }

    /// Makes one of the project's members its owner.
    public func handOver(projectId: String, to userId: String) async throws {
        let body: JSONObject = ["ownerId": .string(userId)]
        try await send("PATCH", "api/v1/projects/\(projectId)/collaborators", body: body.text)
    }

    public func removeMember(projectId: String, userId: String) async throws {
        let body: JSONObject = ["userId": .string(userId)]
        try await send("DELETE", "api/v1/projects/\(projectId)/collaborators", body: body.text)
    }

    // Comments and reminders can only be listed per task (or project, for comments).
    public func comments(taskId: String? = nil, projectId: String? = nil) async throws -> [CommentDTO] {
        try await get("api/v1/comments", query: [("taskId", taskId), ("projectId", projectId)])
    }

    public func createComment(body: String) async throws -> CreatedDTO {
        try decode(CreatedDTO.self, try await send("POST", "api/v1/comments", body: body))
    }

    public func updateComment(_ id: String, body: String) async throws { try await send("PATCH", "api/v1/comments/\(id)", body: body) }
    public func deleteComment(_ id: String) async throws { try await send("DELETE", "api/v1/comments/\(id)") }

    public func reminders(taskId: String) async throws -> [ReminderDTO] {
        try await get("api/v1/reminders", query: [("taskId", taskId)])
    }

    /// Reminders whose time has come and that nobody has seen yet, across every task.
    public func dueReminders() async throws -> [ReminderDTO] { try await get("api/v1/reminders", query: [("due", "1")]) }

    /// Every reminder nobody has seen yet, including ones still to come. Older servers answer 400.
    public func pendingReminders() async throws -> [ReminderDTO] { try await get("api/v1/reminders", query: [("pending", "1")]) }

    public func createReminder(body: String) async throws -> CreatedDTO {
        try decode(CreatedDTO.self, try await send("POST", "api/v1/reminders", body: body))
    }

    /// Takes {"seen": true}, or {"remindAt": …} to move it (a snooze). Older servers only take the first.
    public func updateReminder(_ id: String, body: String) async throws { try await send("PATCH", "api/v1/reminders/\(id)", body: body) }
    public func deleteReminder(_ id: String) async throws { try await send("DELETE", "api/v1/reminders/\(id)") }

    public func updateSettings(body: String) async throws { try await send("PATCH", "api/v1/settings", body: body) }

    /// Where the server posts a wake-up when something changes elsewhere. One per sign-in. Older servers answer 404.
    public func setPushAddress(_ url: String) async throws {
        let body: JSONObject = ["url": .string(url)]
        try await send("PUT", "api/v1/push/subscription", body: body.text)
    }

    public func deletePushAddress() async throws { try await send("DELETE", "api/v1/push/subscription") }
}

// MARK: Errors in words

/// What went wrong talking to the server, worded for the person holding the phone.
public enum ApiProblem: Error, Equatable, Sendable {
    case offline(String)
    case unauthorized(String)
    case server(status: Int, message: String)

    public var message: String {
        switch self {
        case let .offline(message), let .unauthorized(message), let .server(_, message): message
        }
    }
}

public func apiProblem(from error: Error) -> ApiProblem {
    switch error {
    case let problem as ApiProblem:
        return problem
    case let http as HTTPError:
        let serverMessage = http.serverMessage
        switch http.status {
        case 401:
            return .unauthorized(serverMessage ?? "The server didn't accept this sign-in.")
        case 429:
            if let wait = http.retryAfter.flatMap(Int.init) {
                return .server(status: 429, message: "Too many attempts. Try again in \((wait + 59) / 60) minutes.")
            }
            return .server(status: 429, message: "Too many attempts. Try again later.")
        default:
            return .server(status: http.status, message: serverMessage ?? "The server answered with error \(http.status).")
        }
    case is InsecureServerError:
        return .offline("This server needs HTTPS. Plain http only works for a server on your own network.")
    case let url as URLError:
        if url.code == .appTransportSecurityRequiresSecureConnection {
            // The name reaches a private address, but iOS only lets plain http through to certain kinds of name.
            return .offline("iOS only allows plain http to an IP address or a name ending in .local. Use the server's IP address, or HTTPS.")
        }
        return .offline("Couldn't reach the server. Check the address and your connection.")
    case is DecodingError:
        return .server(status: 0, message: "The server sent something this app doesn't understand. Is it a Conatus server, version \(Conatus.minimumServerVersion) or newer?")
    default:
        return .server(status: 0, message: "Something unexpected went wrong: \(type(of: error)).")
    }
}

/// The server replies `{ "error": "..." }`, or field errors as an object for invalid input.
public func errorMessage(from body: String) -> String? {
    guard case let .object(object)? = JSON.parse(body), let error = object["error"] else { return nil }
    switch error {
    case let .string(message):
        return message
    case let .object(fields):
        // Field errors: each field with its messages. An empty object (the server lost the reason) reads as none.
        let text = fields.entries.map { field, messages -> String in
            let list = messages.arrayValue?.compactMap(\.stringValue).joined(separator: ", ") ?? messages.description
            return "\(field): \(list)"
        }.joined(separator: "; ")
        return text.isEmpty ? nil : text
    default:
        return nil
    }
}
