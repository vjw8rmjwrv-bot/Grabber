import SwiftUI
import UIKit

enum MediaFormat: String, Codable { case mp4, mp3 }

struct AppError: LocalizedError {
    let m: String
    init(_ m: String) { self.m = m }
    var errorDescription: String? { m }
}

struct DownloadItem: Identifiable, Codable {
    enum State: String, Codable { case queued, resolving, downloading, done, failed }
    var id = UUID()
    var source: String
    var format: MediaFormat
    var title: String?
    var thumb: String?
    var fileName: String?
    var state: State = .queued
    var progress = 0.0
    var error: String?
    var date = Date()
}

enum LinkParser {
    static func parse(_ t: String) -> [String] {
        var seen = Set<String>()
        let seps = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ","))
        return t.components(separatedBy: seps).compactMap { raw -> String? in
            guard raw.contains("youtube.com/") || raw.contains("youtu.be/") else { return nil }
            let s = raw.hasPrefix("http") ? raw : "https://" + raw
            return seen.insert(s).inserted ? s : nil
        }
    }
}

struct ResolvedMedia: Decodable { let title: String; let thumbnail: String?; let download: URL }

enum Resolver {
    static func resolve(base: String, link: String, format: MediaFormat) async throws -> ResolvedMedia {
        var b = base.trimmingCharacters(in: .whitespaces)
        while b.hasSuffix("/") { b.removeLast() }
        guard !b.isEmpty, var c = URLComponents(string: b + "/resolve") else {
            throw AppError("Set your extractor server URL in Settings.")
        }
        c.queryItems = [URLQueryItem(name: "url", value: link), URLQueryItem(name: "format", value: format.rawValue)]
        guard let u = c.url else { throw AppError("Invalid server URL.") }
        let (d, resp) = try await URLSession.shared.data(from: u)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw AppError("Server returned an error.") }
        return try JSONDecoder().decode(ResolvedMedia.self, from: d)
    }
}

final class FileDownloader: NSObject, URLSessionDownloadDelegate {
    private var cont: CheckedContinuation<URL, Error>?
    private var onProgress: (Double) -> Void = { _ in }
    private var session: URLSession?

    func download(_ url: URL, progress: @escaping (Double) -> Void) async throws -> URL {
        onProgress = progress
        return try await withCheckedThrowingContinuation { c in
            cont = c
            let s = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
            session = s
            s.downloadTask(with: url).resume()
        }
    }
    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten w: Int64, totalBytesExpectedToWrite e: Int64) {
        if e > 0 { onProgress(Double(w) / Double(e)) }
    }
    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo loc: URL) {
        if let code = (downloadTask.response as? HTTPURLResponse)?.statusCode, code >= 400 {
            finish(.failure(AppError("Download failed (HTTP \(code)).")))
            return
        }
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do { try FileManager.default.moveItem(at: loc, to: dest); finish(.success(dest)) } catch { finish(.failure(error)) }
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)) }
    }
    private func finish(_ r: Result<URL, Error>) {
        guard let c = cont else { return }
        cont = nil
        session?.finishTasksAndInvalidate(); session = nil
        c.resume(with: r)
    }
}

/// Minimal ID3v2.3 writer: title + front cover.
enum ID3 {
    static func tagged(_ audio: Data, title: String, cover: Data?) -> Data {
        var body = audio
        if body.prefix(3) == Data("ID3".utf8), body.count > 10 {
            let n = body[6..<10].reduce(0) { ($0 << 7) | Int($1 & 0x7F) }
            body = body.dropFirst(10 + n)
        }
        var frames = Data()
        var t = Data([0x01, 0xFF, 0xFE]); t.append(title.data(using: .utf16LittleEndian) ?? Data()); t.append(contentsOf: [0, 0])
        frames.append(frame("TIT2", t))
        if let cover {
            var p = Data([0x00]); p.append(Data("image/jpeg".utf8)); p.append(contentsOf: [0x00, 0x03, 0x00]); p.append(cover)
            frames.append(frame("APIC", p))
        }
        var out = Data("ID3".utf8); out.append(contentsOf: [3, 0, 0])
        let n = frames.count
        out.append(contentsOf: [UInt8((n >> 21) & 0x7F), UInt8((n >> 14) & 0x7F), UInt8((n >> 7) & 0x7F), UInt8(n & 0x7F)])
        out.append(frames); out.append(body)
        return out
    }
    private static func frame(_ id: String, _ body: Data) -> Data {
        var d = Data(id.utf8)
        let n = body.count
        d.append(contentsOf: [UInt8((n >> 24) & 255), UInt8((n >> 16) & 255), UInt8((n >> 8) & 255), UInt8(n & 255), 0, 0])
        d.append(body); return d
    }
}

@MainActor
final class DownloadManager: ObservableObject {
    @Published var items: [DownloadItem] = []
    @Published var session = Set<UUID>()
    private var backend = ""
    private var working = false

    static var folder: URL {
        let u = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Downloads")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static func fileURL(_ n: String) -> URL { folder.appendingPathComponent(n) }
    private static var historyURL: URL { Media.dir.deletingLastPathComponent().appendingPathComponent("history.json") }

    init() {
        if let d = try? Data(contentsOf: Self.historyURL), let v = try? JSONDecoder().decode([DownloadItem].self, from: d) { items = v }
    }
    private func save() {
        let done = items.filter { $0.state == .done }
        if let d = try? JSONEncoder().encode(done) { try? d.write(to: Self.historyURL) }
    }
    func enqueue(_ links: [String], _ f: MediaFormat, backend: String) {
        self.backend = backend
        for l in links { let it = DownloadItem(source: l, format: f); items.append(it); session.insert(it.id) }
        pump()
    }
    func retry(_ it: DownloadItem, backend: String) {
        self.backend = backend
        update(it.id) { $0.state = .queued; $0.error = nil; $0.progress = 0 }
        pump()
    }
    func remove(_ it: DownloadItem) { items.removeAll { $0.id == it.id }; session.remove(it.id); save() }
    func delete(_ it: DownloadItem) {
        if let n = it.fileName { try? FileManager.default.removeItem(at: Self.fileURL(n)) }
        remove(it)
    }
    func clearHistory() { items.filter { $0.state == .done }.forEach { delete($0) } }

    private func update(_ id: UUID, _ f: (inout DownloadItem) -> Void) {
        if let i = items.firstIndex(where: { $0.id == id }) { f(&items[i]) }
    }
    private func pump() {
        guard !working else { return }
        working = true
        Task {
            while let next = items.first(where: { $0.state == .queued }) { await run(next.id) }
            working = false
        }
    }
    private static func uniqueName(_ title: String, _ ext: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|")
        var base = title.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        if base.isEmpty { base = "download" }
        base = String(base.prefix(80))
        var name = "\(base).\(ext)", n = 1
        while FileManager.default.fileExists(atPath: fileURL(name).path) { n += 1; name = "\(base) (\(n)).\(ext)" }
        return name
    }
    private func run(_ id: UUID) async {
        guard let item = items.first(where: { $0.id == id }) else { return }
        update(id) { $0.state = .resolving }
        do {
            let info = try await Resolver.resolve(base: backend, link: item.source, format: item.format)
            update(id) { $0.title = info.title; $0.thumb = info.thumbnail; $0.state = .downloading }
            let tmp = try await FileDownloader().download(info.download) { p in
                Task { @MainActor in self.update(id) { $0.progress = p } }
            }
            let name = Self.uniqueName(info.title, item.format.rawValue)
            let dest = Self.fileURL(name)
            if item.format == .mp3 {
                var cover: Data?
                if let t = info.thumbnail, let u = URL(string: t), let res = try? await URLSession.shared.data(from: u),
                   let img = UIImage(data: res.0) { cover = img.jpegData(compressionQuality: 0.9) }
                let d = ID3.tagged(try Data(contentsOf: tmp), title: info.title, cover: cover)
                try d.write(to: dest)
                try? FileManager.default.removeItem(at: tmp)
            } else {
                try FileManager.default.moveItem(at: tmp, to: dest)
            }
            update(id) { $0.state = .done; $0.progress = 1; $0.fileName = name; $0.date = Date() }
        } catch {
            update(id) { $0.state = .failed; $0.error = error.localizedDescription }
        }
        save()
    }
}
