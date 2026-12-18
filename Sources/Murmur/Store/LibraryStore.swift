import Foundation

/// Stores recordings in ~/Library/Application Support/Murmur/Recordings/<id>/.
final class LibraryStore {
    static let shared = LibraryStore()

    let root: URL
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        root = support.appendingPathComponent("Murmur", isDirectory: true)
        try? FileManager.default.createDirectory(at: recordingsDir, withIntermediateDirectories: true)
    }

    var recordingsDir: URL { root.appendingPathComponent("Recordings", isDirectory: true) }
    var templatesURL: URL { root.appendingPathComponent("templates.json") }
    var foldersURL: URL { root.appendingPathComponent("folders.json") }

    func loadFolders() -> [Folder] {
        guard let data = try? Data(contentsOf: foldersURL) else { return [] }
        return (try? decoder.decode([Folder].self, from: data)) ?? []
    }

    func saveFolders(_ folders: [Folder]) {
        guard let data = try? encoder.encode(folders) else { return }
        try? data.write(to: foldersURL, options: .atomic)
    }

    func folder(for id: UUID) -> URL {
        let url = recordingsDir.appendingPathComponent(id.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    func micURL(_ id: UUID) -> URL { folder(for: id).appendingPathComponent("mic.caf") }
    func systemURL(_ id: UUID) -> URL { folder(for: id).appendingPathComponent("system.caf") }
    func importedURL(_ id: UUID, ext: String) -> URL { folder(for: id).appendingPathComponent("imported.\(ext)") }

    func loadAll() -> [Recording] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: recordingsDir, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { dir in
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("recording.json")) else { return nil }
            return try? decoder.decode(Recording.self, from: data)
        }
        .sorted { $0.createdAt > $1.createdAt }
    }

    func save(_ rec: Recording) {
        guard let data = try? encoder.encode(rec) else { return }
        try? data.write(to: folder(for: rec.id).appendingPathComponent("recording.json"), options: .atomic)
    }

    func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: recordingsDir.appendingPathComponent(id.uuidString))
    }

    func deleteAudio(_ id: UUID) {
        let dir = folder(for: id)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for f in files where f.lastPathComponent != "recording.json" {
            try? FileManager.default.removeItem(at: f)
        }
    }

    func audioFiles(_ id: UUID) -> [URL] {
        let dir = folder(for: id)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.lastPathComponent != "recording.json" }
    }

    func loadTemplates() -> [SummaryTemplate] {
        var stored: [SummaryTemplate] = []
        if let data = try? Data(contentsOf: templatesURL),
           let t = try? decoder.decode([SummaryTemplate].self, from: data) {
            stored = t
        }
        // Built-ins always exist; a stored copy means the user edited it.
        var result = SummaryTemplate.builtIns.map { b in stored.first { $0.id == b.id } ?? b }
        result += stored.filter { s in !SummaryTemplate.builtIns.contains { $0.id == s.id } }
        return result
    }

    func saveTemplates(_ templates: [SummaryTemplate]) {
        guard let data = try? encoder.encode(templates) else { return }
        try? data.write(to: templatesURL, options: .atomic)
    }
}
