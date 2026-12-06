import ConatusKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WidgetKit

/// Text or a link shared from another app becomes a task, read as quick add reads it.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let host = UIHostingController(rootView: ShareView(extensionContext: extensionContext))
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)
    }
}

struct ShareView: View {
    let extensionContext: NSExtensionContext?

    @State private var text = ""
    @State private var context: QuickAddContext?
    @State private var problem: String?
    @State private var saving = false
    private let store = SharedData.store()

    private var tooLongProblem: String? {
        context.flatMap { tooLong($0.preview(text).parsed.content, limit: MaxLength.title) }
    }

    private var canAdd: Bool {
        store.session != .noServer && context != nil && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !saving && tooLongProblem == nil
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                if store.session == .noServer {
                    Text("Open Conatus once to get started, then share to it again.")
                        .font(.conatus(.bodyMedium)).foregroundStyle(Palette.onSurfaceVariant)
                } else if let context {
                    QuickAddField(text: $text, context: context, onSubmit: add)
                    Text(tooLongProblem ?? "Dates, repeats, #project, @label and p1 to p4 are read from the text.")
                        .font(.conatus(.bodySmall)).foregroundStyle(tooLongProblem == nil ? Palette.onSurfaceVariant : Palette.error)
                    QuickAddChips(text: text, context: context, into: "Inbox")
                }
                if let problem { Text(problem).font(.conatus(.bodySmall)).foregroundStyle(Palette.error) }
                Spacer()
            }
            .padding(20)
            .background(Palette.sheet)
            .navigationTitle("Add to Conatus")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { finish() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add", action: add).disabled(!canAdd)
                }
            }
        }
        .tint(Palette.primary)
        .task { await load() }
    }

    /// The shared text, a link after it, and the account's projects and labels for reading it.
    private func load() async {
        guard store.session != .noServer else { return }
        // Without the database there's nothing to read against; adding then says it couldn't.
        let lookups = try? await SharedData.openDatabase().read { try QuickAddLookups.fetch($0) }
        context = QuickAddContext(
            projects: lookups?.projectNames ?? [], labels: lookups?.labelNames ?? [], today: store.today(), dateFormat: store.datePrefs.format
        )
        var parts: [String] = []
        for item in extensionContext?.inputItems.compactMap({ $0 as? NSExtensionItem }) ?? [] {
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                   let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL {
                    parts.append(url.absoluteString)
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                          let string = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
                    parts.insert(String(string.prefix(4_000)), at: 0)
                }
            }
            if parts.isEmpty, let title = item.attributedContentText?.string { parts.append(String(title.prefix(4_000))) }
        }
        text = String(parts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines).prefix(4_000))
    }

    private func add() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard store.session != .noServer, !trimmed.isEmpty, !saving, tooLongProblem == nil else { return }
        saving = true
        Task {
            do {
                let db = try SharedData.openDatabase()
                if store.session == .local {
                    _ = try await db.write { try $0.inbox() }
                }
                try await SharedData.writes(db: db, store: store).quickAdd(trimmed)
                SharedData.recordExternalWrite()
                WidgetCenter.shared.reloadAllTimelines()
                finish()
            } catch {
                problem = "Couldn't add the task. Try again from the app."
                saving = false
            }
        }
    }

    private func finish() {
        extensionContext?.completeRequest(returningItems: nil)
    }
}
