import Foundation
import UniformTypeIdentifiers

/// The biggest file the server takes.
public let maxAttachment = 10 * 1024 * 1024

/// "1.4 MB", as the web shows a file's size.
public func sizeLabel(_ bytes: Int64) -> String {
    if bytes < 1024 { return "\(bytes) B" }
    let kilobytes = Double(bytes) / 1024
    return kilobytes < 1024 ? String(format: "%.1f KB", kilobytes) : String(format: "%.1f MB", kilobytes / 1024)
}

/// A name that stays inside the folder it's put in, whatever the server calls the file, and short enough for the file system.
public func safeFileName(_ name: String) -> String {
    let safe = String(String.UnicodeScalarView(name.unicodeScalars.map { "/\\:".unicodeScalars.contains($0) || $0.properties.generalCategory == .control ? "_" : $0 }))
    let kept = String(String.UnicodeScalarView(safe.drop { $0 == "." }.unicodeScalars.suffix(60)))
    return kept.trimmingCharacters(in: .whitespaces).isEmpty ? "attachment" : kept
}

public struct AttachmentError: Error, Equatable {
    public let message: String
    static let tooBig = AttachmentError(message: "Files can be up to 10 MB.")
}

/// Files on tasks. They live on the server only, so everything here needs a connection.
public struct Attachments: Sendable {
    private let folder: URL
    private let api: @Sendable () -> ConatusAPI?

    public init(folder: URL, api: @escaping @Sendable () -> ConatusAPI?) {
        self.folder = folder
        self.api = api
    }

    /// Nil without a server.
    public func list(taskId: String) async throws -> [AttachmentDTO]? { try await api()?.attachments(taskId: taskId) }

    /// Uploads the file the system's picker gave.
    public func add(taskId: String, file: URL) async throws -> AttachmentDTO? {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        // Checked before reading, so a huge file is never held in memory.
        if let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > maxAttachment { throw AttachmentError.tooBig }
        let type = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType
        return try await add(taskId: taskId, name: file.lastPathComponent, contentType: type ?? "application/octet-stream", data: Data(contentsOf: file))
    }

    public func add(taskId: String, name: String, contentType: String, data: Data) async throws -> AttachmentDTO? {
        if data.count > maxAttachment { throw AttachmentError.tooBig }
        return try await api()?.addAttachment(taskId: taskId, filename: name, contentType: contentType, data: data)
    }

    /// Downloads a file, unless it's here already, and says where it is.
    public func open(_ attachment: AttachmentDTO) async throws -> URL? {
        // Its own folder, so two files with the same name don't mix. A file on the server never changes.
        let target = place(attachment).appendingPathComponent(safeFileName(attachment.filename))
        if !FileManager.default.fileExists(atPath: target.path) {
            guard let data = try await api()?.attachment(attachment.id) else { return nil }
            try FileManager.default.createDirectory(at: place(attachment), withIntermediateDirectories: true)
            // Atomic, so a write that breaks off isn't opened later.
            try data.write(to: target, options: .atomic)
        }
        return target
    }

    public func delete(_ attachment: AttachmentDTO) async throws {
        try await api()?.deleteAttachment(attachment.id)
        try? FileManager.default.removeItem(at: place(attachment))
    }

    /// Takes the downloaded files off the device, when the account they belong to signs out.
    public func clear() { try? FileManager.default.removeItem(at: folder) }

    private func place(_ attachment: AttachmentDTO) -> URL { folder.appendingPathComponent(safeFileName(attachment.id)) }
}
