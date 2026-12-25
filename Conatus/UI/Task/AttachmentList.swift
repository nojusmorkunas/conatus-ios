import ConatusKit
import CoreTransferable
import PhotosUI
import QuickLook
import SwiftUI

/// A task's files: a tap opens one, and whoever may comment can add one. Nothing shows while the
/// server can't be reached, since that's where the files are.
struct AttachmentList: View {
    let taskId: String
    let row: TaskRow

    @Environment(AppModel.self) private var model
    /// Nil until the server has answered, and without one.
    @State private var files: [AttachmentDTO]?
    @State private var busy: Work?
    @State private var problem: String?
    @State private var choosingFile = false
    @State private var choosingPhoto = false
    @State private var photo: PhotosPickerItem?
    @State private var opened: URL?
    @State private var deleting: AttachmentDTO?

    private enum Work: Equatable { case adding, file(String) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let files, row.canComment || !files.isEmpty {
                SectionHeading(title: "Attachments", count: files.isEmpty ? nil : files.count)
                ForEach(files) { line($0) }
                if row.canComment { add }
                if let problem { Text(problem).textStyle(.bodySmall).foregroundStyle(Palette.error).padding(.vertical, 4) }
            }
        }
        .animation(.snappy, value: files)
        .animation(.snappy, value: problem)
        .task {
            // A task the server doesn't have yet has no files.
            guard !taskId.isLocalId else { return }
            files = try? await model.container.attachments.list(taskId: taskId)
        }
        .quickLookPreview($opened)
        .confirmationDialog(
            "Delete file?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible, presenting: deleting
        ) { file in
            Button("Cancel", role: .cancel) {}
            Button("Delete file", role: .destructive) { delete(file) }
        } message: { file in
            Text("This will permanently delete “\(file.filename)”. This can't be undone.")
        }
    }

    private func line(_ file: AttachmentDTO) -> some View {
        HStack(spacing: 10) {
            Button { open(file) } label: {
                HStack(spacing: 10) {
                    Image(systemName: "paperclip").foregroundStyle(Palette.muted).frame(width: 20)
                    Text(file.filename).textStyle(.bodyMedium).foregroundStyle(Palette.onSurface).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    if busy == .file(file.id) {
                        ProgressView().controlSize(.small).accessibilityLabel("Working on \(file.filename)")
                    } else if let size = file.size {
                        Text(sizeLabel(size)).font(.conatus(.labelSmall)).foregroundStyle(Palette.muted)
                    }
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(busy != nil)
            .accessibilityHint("Opens the file")
            // Your own, or anyone's when you may edit the task.
            if row.canEdit || (row.canComment && file.userId == model.userId) {
                Button { deleting = file } label: {
                    Image(systemName: "xmark").font(.icon(13)).foregroundStyle(Palette.onSurfaceVariant).frame(width: 36, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(busy != nil)
                .accessibilityLabel("Delete \(file.filename)")
            }
        }
    }

    private var add: some View {
        Menu {
            Button { choosingFile = true } label: { Label("Choose a file", systemImage: "folder") }
            Button { choosingPhoto = true } label: { Label("Choose a photo or video", systemImage: "photo.on.rectangle") }
        } label: {
            AddLine(title: busy == .adding ? "Adding the file" : "Attach a file", symbol: "paperclip")
                .overlay(alignment: .trailing) { if busy == .adding { ProgressView().controlSize(.small) } }
        }
        .buttonStyle(.plain)
        .disabled(busy != nil)
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.item]) { picked in
            if case let .success(file) = picked { work(.adding) { try await upload(file) } }
        }
        // Compatible, so a photo opens on the web and on Android too.
        .photosPicker(isPresented: $choosingPhoto, selection: $photo, matching: .any(of: [.images, .videos]), preferredItemEncoding: .compatible)
        .onChange(of: photo) { _, item in
            guard let item else { return }
            photo = nil
            work(.adding) {
                guard let picked = try await item.loadTransferable(type: PickedMedia.self) else { return }
                defer { try? FileManager.default.removeItem(at: picked.file.deletingLastPathComponent()) }
                try await upload(picked.file)
            }
        }
    }

    private func upload(_ file: URL) async throws {
        if let added = try await model.container.attachments.add(taskId: taskId, file: file) { files = (files ?? []) + [added] }
    }

    private func open(_ file: AttachmentDTO) {
        work(.file(file.id)) { opened = try await model.container.attachments.open(file) }
    }

    private func delete(_ file: AttachmentDTO) {
        work(.file(file.id)) {
            try await model.container.attachments.delete(file)
            files?.removeAll { $0.id == file.id }
        }
    }

    private func work(_ kind: Work, _ action: @escaping @MainActor () async throws -> Void) {
        guard busy == nil else { return }
        busy = kind
        problem = nil
        Task {
            do { try await action() } catch { problem = (error as? AttachmentError)?.message ?? apiProblem(from: error).message }
            busy = nil
        }
    }
}

/// A photo or video as the photo picker hands it over: a file with its own name, copied since the picker's goes away.
nonisolated private struct PickedMedia: Transferable {
    let file: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { try PickedMedia(copying: $0.file) }
        FileRepresentation(importedContentType: .movie) { try PickedMedia(copying: $0.file) }
    }

    init(copying received: URL) throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appending(path: received.lastPathComponent)
        try FileManager.default.copyItem(at: received, to: file)
    }
}
