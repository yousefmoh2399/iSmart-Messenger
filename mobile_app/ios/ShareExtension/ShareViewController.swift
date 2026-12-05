import UIKit
import UniformTypeIdentifiers

@MainActor
final class ShareViewController: UIViewController {
    private var presentedConfirmation = false

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !presentedConfirmation else { return }
        presentedConfirmation = true
        let confirmation = UIAlertController(
            title: "iSmart Messenger",
            message: "احفظ المحتوى وافتح iSmart Messenger لاختيار المحادثة.",
            preferredStyle: .alert
        )
        confirmation.addAction(UIAlertAction(title: "إلغاء", style: .cancel) { [weak self] _ in
            self?.finish()
        })
        confirmation.addAction(UIAlertAction(title: "حفظ", style: .default) { [weak self] _ in
            Task { await self?.save() }
        })
        present(confirmation, animated: true)
    }

    private func save() async {
        view.backgroundColor = .systemBackground
        let progress = UIActivityIndicatorView(style: .large)
        progress.center = view.center
        progress.autoresizingMask = [.flexibleTopMargin, .flexibleBottomMargin, .flexibleLeftMargin, .flexibleRightMargin]
        view.addSubview(progress)
        progress.startAnimating()

        do {
            let input = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
            let inbox = try ShareInbox.directory()
            let identifier = UUID().uuidString
            let staging = inbox.appendingPathComponent("." + identifier, isDirectory: true)
            let manager = FileManager.default
            try manager.createDirectory(at: staging, withIntermediateDirectories: false)
            defer { try? manager.removeItem(at: staging) }

            var text: [String] = []
            var paths: [String] = []
            for item in input {
                for provider in item.attachments ?? [] {
                    if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                       !provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
                       let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL,
                       !url.isFileURL {
                        text.append(url.absoluteString)
                    } else if let type = provider.registeredTypeIdentifiers.first(where: { identifier in
                        guard let type = UTType(identifier) else { return false }
                        let isDocument = type.conforms(to: .content) || type.conforms(to: .archive) ||
                            type.conforms(to: .data)
                        return isDocument && !type.conforms(to: .plainText)
                    }) {
                        let subfolder = String(paths.count)
                        let directory = staging.appendingPathComponent(subfolder, isDirectory: true)
                        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
                        let name = try await copyFile(provider: provider, type: type, to: directory)
                        paths.append(subfolder + "/" + name)
                    } else if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
                              let url = try await provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) as? URL,
                              url.isFileURL {
                        let subfolder = String(paths.count)
                        let directory = staging.appendingPathComponent(subfolder, isDirectory: true)
                        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        try manager.copyItem(at: url, to: directory.appendingPathComponent(url.lastPathComponent))
                        paths.append(subfolder + "/" + url.lastPathComponent)
                    } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                              let value = try await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
                        text.append(value)
                    }
                }
            }

            let uniqueText = NSOrderedSet(array: text).array.compactMap { $0 as? String }
                .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !uniqueText.isEmpty || !paths.isEmpty else { throw CocoaError(.fileReadUnknown) }
            let payload = ShareInbox.Payload(text: uniqueText, paths: paths)
            try JSONEncoder().encode(payload).write(to: staging.appendingPathComponent("share.json"), options: .atomic)
            try manager.moveItem(at: staging, to: inbox.appendingPathComponent(identifier))
            finish()
        } catch {
            progress.stopAnimating()
            let failure = UIAlertController(
                title: "تعذّر حفظ المشاركة",
                message: "جرّب المشاركة مرة أخرى من التطبيق المصدر.",
                preferredStyle: .alert
            )
            failure.addAction(UIAlertAction(title: "تم", style: .default) { [weak self] _ in self?.finish() })
            present(failure, animated: true)
        }
    }

    private func copyFile(provider: NSItemProvider, type: String, to directory: URL) async throws -> String {
        let suggestedName = provider.suggestedName
        return try await withCheckedThrowingContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                do {
                    guard let url else { throw error ?? CocoaError(.fileReadUnknown) }
                    var filename = suggestedName.map { ($0 as NSString).lastPathComponent }
                    if filename == "" || filename == "." || filename == ".." { filename = nil }
                    var name = filename ?? url.lastPathComponent
                    if (name as NSString).pathExtension.isEmpty {
                        let suffix = url.pathExtension.isEmpty ? UTType(type)?.preferredFilenameExtension : url.pathExtension
                        if let suffix { name += "." + suffix }
                    }
                    try FileManager.default.copyItem(at: url, to: directory.appendingPathComponent(name))
                    continuation.resume(returning: name)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func finish() {
        extensionContext?.completeRequest(returningItems: nil)
    }
}
