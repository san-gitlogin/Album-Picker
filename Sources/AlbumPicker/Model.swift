import Foundation
import ImageIO

enum Flag: String, Codable { case none, pick, reject }

enum Album: String, Codable, CaseIterable {
    case family, couple
    var title: String { self == .family ? "Family" : "Couple" }
    var other: Album { self == .family ? .couple : .family }
}

/// The reviewer's decision about one photo. Stored apart from the originals, never written into them.
struct Mark: Codable, Equatable {
    var flag: Flag = .none
    var album: Album = .family
    var stars: Int = 0
    /// View-only rotation in degrees (0/90/180/270) for photos the camera saved sideways. Files are never rotated.
    var rotation: Int = 0
    /// Part of the couple/individual photoshoot: kept out of what is shared with family. Independent of picks.
    var shoot: Bool = false
    var isEmpty: Bool { flag == .none && stars == 0 && rotation == 0 && !shoot }

    init(flag: Flag = .none, album: Album = .family, stars: Int = 0, rotation: Int = 0, shoot: Bool = false) {
        self.flag = flag; self.album = album; self.stars = stars; self.rotation = rotation; self.shoot = shoot
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        flag = try c.decodeIfPresent(Flag.self, forKey: .flag) ?? .none
        album = try c.decodeIfPresent(Album.self, forKey: .album) ?? .family
        stars = try c.decodeIfPresent(Int.self, forKey: .stars) ?? 0
        rotation = try c.decodeIfPresent(Int.self, forKey: .rotation) ?? 0
        shoot = try c.decodeIfPresent(Bool.self, forKey: .shoot) ?? false
    }
}

enum Source: String, Codable {
    case traditional, candid, other
    var title: String {
        switch self {
        case .traditional: return "Traditional"
        case .candid: return "Candid"
        case .other: return "Other"
        }
    }
}

struct PhotoMeta: Codable {
    var date: Date?
    var width: Int
    var height: Int
    var camera: String?
    var lens: String?
    var focal: Double?
    var aperture: Double?
    var exposure: Double?
    var iso: Int?
}

/// One shot. A RAW and its in-camera JPG with the same name in the same folder are one photo.
final class Photo: Identifiable {
    let id: String          // path relative to the library root, without extension
    let name: String        // file stem, e.g. _IMG1234
    let source: Source
    let group: String       // e.g. "Card 01" for candid cards, "" when the source has one folder
    let jpg: URL?
    let raw: URL?
    let jpgSize: Int64
    let rawSize: Int64
    let modified: Date
    var meta: PhotoMeta?

    init(id: String, name: String, source: Source, group: String, jpg: URL?, raw: URL?,
         jpgSize: Int64, rawSize: Int64, modified: Date) {
        self.id = id; self.name = name; self.source = source; self.group = group
        self.jpg = jpg; self.raw = raw; self.jpgSize = jpgSize; self.rawSize = rawSize
        self.modified = modified
    }

    /// The file used for thumbnails and previews: the camera JPG when there is one (instant), else the RAW.
    var displayURL: URL { jpg ?? raw! }
    var hasRaw: Bool { raw != nil }
    var label: String { group.isEmpty ? source.title : "\(source.title) · \(group)" }
    var files: [URL] { [jpg, raw].compactMap { $0 } }
}

enum Scanner {
    static let jpgExts: Set<String> = ["jpg", "jpeg", "heic", "heif", "png", "tif", "tiff"]
    static let rawExts: Set<String> = ["cr3", "cr2", "crw", "nef", "nrw", "arw", "srf", "sr2", "dng",
                                       "raf", "orf", "rw2", "pef", "srw", "x3f", "3fr", "iiq"]

    static func scan(root: URL) -> [Photo] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let en = fm.enumerator(at: root, includingPropertiesForKeys: keys,
                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        struct Pair { var jpg: URL?; var raw: URL?; var jpgSize: Int64 = 0; var rawSize: Int64 = 0; var mod = Date.distantPast }
        var pairs: [String: Pair] = [:]
        let rootPath = root.standardizedFileURL.path
        for case let url as URL in en {
            let fileName = url.lastPathComponent
            if fileName.hasPrefix("._") || fileName.hasPrefix(".") { continue }
            let ext = url.pathExtension.lowercased()
            let isJpg = jpgExts.contains(ext), isRaw = rawExts.contains(ext)
            guard isJpg || isRaw else { continue }
            let rv = try? url.resourceValues(forKeys: Set(keys))
            guard rv?.isRegularFile == true else { continue }
            let size = Int64(rv?.fileSize ?? 0)
            let key = url.standardizedFileURL.deletingPathExtension().path
            var p = pairs[key] ?? Pair()
            if isJpg {
                // Prefer a real JPEG over a HEIC/TIFF sibling with the same stem.
                if p.jpg == nil || ext == "jpg" || ext == "jpeg" { p.jpg = url; p.jpgSize = size }
            } else {
                p.raw = url; p.rawSize = size
            }
            if let m = rv?.contentModificationDate, m > p.mod { p.mod = m }
            pairs[key] = p
        }
        var photos: [Photo] = []
        photos.reserveCapacity(pairs.count)
        for (key, p) in pairs {
            var rel = String(key.dropFirst(rootPath.count))
            while rel.hasPrefix("/") { rel.removeFirst() }
            let comps = rel.split(separator: "/").map(String.init)
            let top = comps.first?.lowercased() ?? ""
            let source: Source = top.contains("candid") ? .candid
                : (top.contains("trad") || top.contains("tard")) ? .traditional : .other
            // Group = a "Card NN" style folder directly under the source folder, if there is one.
            var group = ""
            if comps.count > 2 {
                let second = comps[1]
                let upper = second.uppercased()
                if !(upper == "DCIM" || upper.hasSuffix("CANON") || upper.hasSuffix("MISC")) { group = second }
            }
            if source == .other, let first = comps.first, comps.count > 1 { group = first }
            let name = comps.last ?? rel
            photos.append(Photo(id: rel, name: name, source: source, group: group, jpg: p.jpg, raw: p.raw,
                                jpgSize: p.jpgSize, rawSize: p.rawSize, modified: p.mod))
        }
        photos.sort { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
        return photos
    }

    private static let exifDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return f
    }()

    /// Reads only the file header (no pixel decode).
    static func readMeta(_ url: URL) -> PhotoMeta? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return nil }
        var w = props[kCGImagePropertyPixelWidth] as? Int ?? 0
        var h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        if orientation >= 5 { swap(&w, &h) }
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        var date: Date?
        if let s = exif[kCGImagePropertyExifDateTimeOriginal] as? String ?? tiff[kCGImagePropertyTIFFDateTime] as? String,
           var d = exifDate.date(from: s) {
            if let sub = exif[kCGImagePropertyExifSubsecTimeOriginal] as? String, let v = Double("0." + sub) {
                d.addTimeInterval(v)
            }
            date = d
        }
        var camera = tiff[kCGImagePropertyTIFFModel] as? String
        camera = camera?.trimmingCharacters(in: .whitespaces)
        return PhotoMeta(
            date: date, width: w, height: h, camera: camera,
            lens: (exif[kCGImagePropertyExifLensModel] as? String)?.trimmingCharacters(in: .whitespaces),
            focal: exif[kCGImagePropertyExifFocalLength] as? Double,
            aperture: exif[kCGImagePropertyExifFNumber] as? Double,
            exposure: exif[kCGImagePropertyExifExposureTime] as? Double,
            iso: (exif[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first)
    }

    static let displayDate: DateFormatter = {
        let f = DateFormatter()
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "d MMM yyyy, h:mm:ss a"
        return f
    }()
}

/// FNV-1a, stable across launches (Swift's Hasher is seeded per process).
func stableHash(_ s: String) -> String {
    var h: UInt64 = 0xcbf29ce484222325
    for b in s.utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
    return String(h, radix: 16)
}
