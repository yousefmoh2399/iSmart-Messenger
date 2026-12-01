import Foundation

enum ShareInbox {
    static func directory() throws -> URL {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "ShareAppGroup") as? String,
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let inbox = container.appendingPathComponent("ShareInbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        return inbox
    }

    static func takeNext() throws -> [String: Any]? {
        let files = FileManager.default
        let inbox = try directory()
        let entries = try files.contentsOfDirectory(
            at: inbox, includingPropertiesForKeys: [.creationDateKey], options: .skipsHiddenFiles
        ).sorted {
            ($0.shareCreationDate, $0.lastPathComponent) < ($1.shareCreationDate, $1.lastPathComponent)
        }
        for entry in entries {
            let manifest = entry.appendingPathComponent("share.json")
            guard let data = try? Data(contentsOf: manifest),
                  let payload = try? JSONDecoder().decode(Payload.self, from: data) else { continue }
            let caches = try files.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let imports = caches.appendingPathComponent("IncomingShares", isDirectory: true)
            try files.createDirectory(at: imports, withIntermediateDirectories: true)
            let destination = imports.appendingPathComponent(entry.lastPathComponent)
            try files.moveItem(at: entry, to: destination)
            return [
                "text": payload.text,
                "paths": payload.paths.map { destination.appendingPathComponent($0).path }
            ]
        }
        return nil
    }

    struct Payload: Codable {
        let text: String
        let paths: [String]
    }
}

private extension URL {
    var shareCreationDate: Date {
        (try? resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
    }
}
