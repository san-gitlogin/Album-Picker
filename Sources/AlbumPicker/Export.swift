import AppKit
import CryptoKit
import Foundation

enum ExportScope: String, CaseIterable, Identifiable {
    case family = "Family picks", couple = "Couple picks", all = "All picks"
    var id: String { rawValue }
    var album: Album? { self == .family ? .family : self == .couple ? .couple : nil }
}

struct ExportOptions {
    var scope: ExportScope = .family
    var writeList = true
    var copyFiles = true
    var includeRAW = true
    var destination: URL
}

struct ExportResult {
    var photos = 0
    var copied = 0
    var skippedIdentical = 0
    var bytes: Int64 = 0
    var folder: URL
    var errors: [String] = []
}

/// Copies picks out of the library. Originals are only ever opened for reading.
final class Exporter {
    private(set) var cancelled = false
    func cancel() { cancelled = true }

    static func defaultDestination(for root: URL) -> URL {
        root.deletingLastPathComponent().appendingPathComponent("\(root.lastPathComponent) – Album Selection", isDirectory: true)
    }

    /// Refuses destinations inside the photo library, so an export can never mix into the originals.
    static func validate(_ dest: URL, root: URL) -> String? {
        let d = canonical(dest) + "/", r = canonical(root) + "/"
        if d.hasPrefix(r) { return "Choose a folder outside the original photos folder." }
        return nil
    }

    /// Real path of the deepest part that exists, plus the rest. `resolvingSymlinksInPath` treats existing
    /// and not-yet-existing paths differently (/private/tmp vs /tmp), which once let a folder inside the
    /// originals through.
    static func canonical(_ url: URL) -> String {
        var existing = url.standardizedFileURL
        var rest: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path), existing.path != "/" {
            rest.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        let base = realpath(existing.path, &buf) != nil ? String(cString: buf) : existing.path
        return ([base] + rest).joined(separator: "/").replacingOccurrences(of: "//", with: "/")
    }

    static func files(for photos: [Photo], includeRAW: Bool) -> [URL] {
        photos.flatMap { p -> [URL] in
            var f: [URL] = []
            if let j = p.jpg { f.append(j) }
            if let r = p.raw, includeRAW || p.jpg == nil { f.append(r) }
            return f
        }
    }

    /// Snapshot of what to export, taken on the main thread.
    struct Plan {
        var albums: [(Album, [Photo])]
        var stars: [String: Int]
    }

    static func plan(_ scope: ExportScope, model: AppModel) -> Plan {
        let albums: [Album] = scope.album.map { [$0] } ?? Album.allCases
        var out: [(Album, [Photo])] = []
        var stars: [String: Int] = [:]
        for a in albums {
            let list = model.picks(a)
            for p in list { stars[p.id] = model.mark(p).stars }
            if !list.isEmpty { out.append((a, list)) }
        }
        return Plan(albums: out, stars: stars)
    }

    func run(_ o: ExportOptions, plan snapshot: Plan, progress: @escaping (Double, String) -> Void) -> ExportResult {
        let fm = FileManager.default
        var result = ExportResult(folder: o.destination)
        let plan = snapshot.albums
        result.photos = plan.reduce(0) { $0 + $1.1.count }
        do {
            try fm.createDirectory(at: o.destination, withIntermediateDirectories: true)
        } catch {
            result.errors.append("Could not create \(o.destination.path): \(error.localizedDescription)")
            return result
        }

        if o.writeList { writeLists(plan, stars: snapshot.stars, to: o.destination, scope: o.scope, errors: &result.errors) }
        guard o.copyFiles else { return result }

        var jobs: [(URL, URL)] = []
        for (album, list) in plan {
            let folder = o.destination.appendingPathComponent(album.title, isDirectory: true)
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            for src in Exporter.files(for: list, includeRAW: o.includeRAW) {
                jobs.append((src, folder.appendingPathComponent(src.lastPathComponent)))
            }
        }
        let total = jobs.reduce(Int64(0)) { $0 + Int64((try? $1.0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        let space = try? o.destination.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        if let free = space?.volumeAvailableCapacity.map(Int64.init), free > 0, free < total {
            result.errors.append("Not enough free space: need \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file)), have \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)).")
            return result
        }
        var done: Int64 = 0
        for (i, (src, dst)) in jobs.enumerated() {
            if cancelled { result.errors.append("Cancelled after \(i) of \(jobs.count) files. Run the export again to finish; finished files are kept."); break }
            progress(total > 0 ? Double(done) / Double(total) : 0, "\(i + 1) of \(jobs.count) · \(src.lastPathComponent)")
            do {
                let size = Int64((try src.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                if fm.fileExists(atPath: dst.path),
                   Int64((try? dst.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1) == size,
                   try Exporter.sha256(of: src) == Exporter.sha256(of: dst) {
                    result.skippedIdentical += 1
                } else {
                    try copyVerified(src, to: dst) { chunk in
                        done += chunk
                        progress(total > 0 ? Double(done) / Double(total) : 0, "\(i + 1) of \(jobs.count) · \(src.lastPathComponent)")
                    }
                    result.copied += 1
                    result.bytes += size
                    continue
                }
                done += size
            } catch {
                result.errors.append("\(src.lastPathComponent): \(error.localizedDescription)")
            }
        }
        progress(1, "Done")
        return result
    }

    struct VerifyError: LocalizedError {
        var errorDescription: String? { "the copy did not match the original (checksum differs); it was removed" }
    }

    /// Streams src → dst.partial while hashing, re-reads the copy to hash it, then renames into place.
    private func copyVerified(_ src: URL, to dst: URL, chunk: (Int64) -> Void) throws {
        let fm = FileManager.default
        let tmp = dst.deletingLastPathComponent().appendingPathComponent(".\(dst.lastPathComponent).partial")
        try? fm.removeItem(at: tmp)
        guard fm.createFile(atPath: tmp.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let input = try FileHandle(forReadingFrom: src)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: tmp)
        var hasher = SHA256()
        do {
            while true {
                if cancelled { throw CocoaError(.userCancelled) }
                guard let data = try input.read(upToCount: 8 << 20), !data.isEmpty else { break }
                hasher.update(data: data)
                try output.write(contentsOf: data)
                chunk(Int64(data.count))
            }
            try output.synchronize()
            try output.close()
        } catch {
            try? output.close()
            try? fm.removeItem(at: tmp)
            throw error
        }
        let expected = hasher.finalize()
        guard try Exporter.sha256(of: tmp) == expected else {
            try? fm.removeItem(at: tmp)
            throw VerifyError()
        }
        if let attrs = try? fm.attributesOfItem(atPath: src.path), let date = attrs[.modificationDate] {
            try? fm.setAttributes([.modificationDate: date], ofItemAtPath: tmp.path)
        }
        try? fm.removeItem(at: dst)
        try fm.moveItem(at: tmp, to: dst)
    }

    static func sha256(of url: URL) throws -> SHA256.Digest {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hasher = SHA256()
        while let data = try h.read(upToCount: 8 << 20), !data.isEmpty { hasher.update(data: data) }
        return hasher.finalize()
    }

    private func writeLists(_ plan: [(Album, [Photo])], stars: [String: Int], to dir: URL, scope: ExportScope, errors: inout [String]) {
        func csvField(_ s: String) -> String {
            s.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" }) ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
        }
        var csv = "No.,Album,Photo,JPG file,RAW file,Type,Card,Captured,Stars,Folder\n"
        var n = 0
        for (album, list) in plan {
            var txt = ""
            for p in list {
                n += 1
                let folder = p.displayURL.deletingLastPathComponent().path
                let date = p.meta?.date.map { Scanner.displayDate.string(from: $0) } ?? ""
                let row = [String(n), album.title, p.name, p.jpg?.lastPathComponent ?? "", p.raw?.lastPathComponent ?? "",
                           p.source.title, p.group, date, String(stars[p.id] ?? 0), folder]
                csv += row.map(csvField).joined(separator: ",") + "\n"
                txt += p.name + "\n"
            }
            do {
                try txt.write(to: dir.appendingPathComponent("\(album.title) – \(list.count) photos.txt"), atomically: true, encoding: .utf8)
            } catch { errors.append("Could not write the \(album.title) list: \(error.localizedDescription)") }
        }
        let name = scope == .all ? "Selection" : scope.album!.title
        do {
            try csv.write(to: dir.appendingPathComponent("\(name) – \(n) photos.csv"), atomically: true, encoding: .utf8)
        } catch { errors.append("Could not write the CSV: \(error.localizedDescription)") }
    }
}

// MARK: - Importing a list (e.g. the photographers' couple selection)

struct ImportReport {
    var matched: [Photo] = []
    var unmatched: [String] = []
}

enum Importer {
    /// Accepts a text/CSV list of names or numbers, or a folder of image files.
    /// Matches "_IMG1234", "IMG1234", "_IMG1234.JPG" and, when unambiguous, a bare number like "1234".
    static func read(_ url: URL, photos: [Photo]) -> ImportReport {
        var tokens: [String] = []
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        if isDir.boolValue {
            let en = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            while let f = en?.nextObject() as? URL {
                let ext = f.pathExtension.lowercased()
                if Scanner.jpgExts.contains(ext) || Scanner.rawExts.contains(ext) { tokens.append(f.deletingPathExtension().lastPathComponent) }
            }
        } else if let text = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .isoLatin1)) {
            let parts = text.components(separatedBy: CharacterSet(charactersIn: ",;\t\n\r \""))
            for var t in parts {
                t = t.trimmingCharacters(in: .whitespaces)
                guard !t.isEmpty else { continue }
                let ext = (t as NSString).pathExtension.lowercased()
                if Scanner.jpgExts.contains(ext) || Scanner.rawExts.contains(ext) { t = (t as NSString).deletingPathExtension }
                tokens.append(t)
            }
        }
        func norm(_ s: String) -> String { s.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "_- ")) }
        var byName: [String: Photo] = [:]
        var byNumber: [String: [Photo]] = [:]
        for p in photos {
            byName[norm(p.name)] = p
            let digits = String(p.name.reversed().prefix { $0.isNumber }.reversed())
            if !digits.isEmpty { byNumber[digits, default: []].append(p) }
        }
        var report = ImportReport()
        var seen = Set<String>()
        for t in tokens {
            let k = norm(t)
            var hit = byName[k]
            if hit == nil, k.allSatisfy(\.isNumber), let list = byNumber[k], list.count == 1 { hit = list[0] }
            if let hit {
                if seen.insert(hit.id).inserted { report.matched.append(hit) }
            } else if k.count >= 3, k.contains(where: \.isNumber), k != "no", !report.unmatched.contains(t) {
                // Skip header words like "Photo" or "Album"; report only things that look like file names/numbers.
                report.unmatched.append(t)
            }
        }
        return report
    }
}
