import Foundation

/// Recognises the volumes of split archives and folds each set into one row.
///
/// Supported naming schemes (case-insensitive):
/// - `name.part1.rar`, `name.part2.rar`, …        (RAR 3+ volumes; head = lowest part)
/// - `name.rar`, `name.r00`, `name.r01`, …        (old-style RAR; head = .rar)
/// - `name.zip`, `name.z01`, `name.z02`, …        (split ZIP; head = .zip)
/// - `name.7z.001`, `name.7z.002`, … and any `name.ext.001` set   (head = .001)
///
/// 7-Zip and The Unarchiver open the head and find the other volumes themselves, so
/// extraction only ever passes the head.
enum MultiPart {

    enum Scheme: String { case rarPart, rarOld, zipSplit, numbered }

    struct Volume: Equatable {
        /// Identifies the set: same folder + same key = same archive.
        let key: String
        /// Sort position within the set; the head has the lowest.
        let index: Int
        let scheme: Scheme
        /// True when this volume is the one tools must be pointed at.
        var isHead: Bool {
            switch scheme {
            case .rarOld, .zipSplit: return index == 0
            case .numbered: return index == 1
            case .rarPart: return false   // decided by the lowest number in the set
            }
        }
    }

    /// Parses a file name as a volume of a split set, or nil when it isn't one.
    /// Plain `.rar` / `.zip` names are returned too (as possible heads), because only
    /// the presence of `.r00` / `.z01` siblings tells whether they start a set.
    static func volume(forFileName name: String) -> Volume? {
        let lower = name.lowercased()
        let ext = (lower as NSString).pathExtension
        let stem = (lower as NSString).deletingPathExtension

        if ext == "rar" {
            let stemExt = (stem as NSString).pathExtension
            if stemExt.hasPrefix("part"), let n = Int(stemExt.dropFirst(4)), stemExt.count > 4 {
                return Volume(key: (stem as NSString).deletingPathExtension + ".partN.rar", index: n, scheme: .rarPart)
            }
            return Volume(key: stem + ".rNN", index: 0, scheme: .rarOld)
        }
        if ext.count == 3, ext.first == "r", let n = Int(ext.dropFirst()) {
            return Volume(key: stem + ".rNN", index: n + 1, scheme: .rarOld)
        }
        if ext == "zip" {
            return Volume(key: stem + ".zNN", index: 0, scheme: .zipSplit)
        }
        if ext.count == 3, ext.first == "z", let n = Int(ext.dropFirst()), n > 0 {
            return Volume(key: stem + ".zNN", index: n, scheme: .zipSplit)
        }
        if ext.count == 3, ext.allSatisfy(\.isNumber), let n = Int(ext), n > 0, !stem.isEmpty {
            return Volume(key: stem + ".NNN", index: n, scheme: .numbered)
        }
        return nil
    }

    /// True for names the extension map doesn't know but that are volumes of a set
    /// (`.r00`, `.z01`, `.001`); the scanner collects these so they can be grouped.
    static func isExtraVolumeName(_ name: String) -> Bool {
        guard let v = volume(forFileName: name) else { return false }
        switch v.scheme {
        case .rarOld, .zipSplit: return v.index > 0
        case .numbered: return true
        case .rarPart: return false   // already matched as .rar
        }
    }

    /// The archive kind of a numbered set, from the name before `.001`
    /// (`photos.7z.001` → 7z). Nil when the inner name isn't an archive name.
    static func kindForNumbered(_ name: String) -> ArchiveKind? {
        ArchiveKind.kind(forFileName: (name as NSString).deletingPathExtension)
    }

    /// Folds the volumes of each set into a single item (the head) whose size is the
    /// total of all parts. Volumes whose set has no head are dropped for numbered sets
    /// (e.g. `movie.mkv.002` without a readable `.001`); for RAR/ZIP the lowest volume
    /// stands in as the head so the user still sees the set.
    static func group(_ items: [ArchiveItem]) -> [ArchiveItem] {
        var out: [ArchiveItem] = []
        var sets: [String: [(item: ArchiveItem, vol: Volume)]] = [:]
        var order: [String] = []
        for item in items {
            guard !item.isMultiPart, let vol = volume(forFileName: item.name) else { out.append(item); continue }
            let key = item.url.deletingLastPathComponent().path + "/" + vol.key + "|" + vol.scheme.rawValue
            if sets[key] == nil { order.append(key) }
            sets[key, default: []].append((item, vol))
        }
        for key in order {
            let members = sets[key]!.sorted { $0.vol.index < $1.vol.index }
            if members.count == 1 {
                let m = members[0]
                // A lone `.r00` / `.z01` / `.002` is a stray volume, not an archive of its own.
                if m.vol.index == 0 || m.vol.scheme == .rarPart || (m.vol.scheme == .numbered && m.vol.index == 1) {
                    out.append(m.item)
                }
                continue
            }
            let head = members[0]
            if head.vol.scheme == .numbered && head.vol.index != 1 { continue }
            // Old-style RAR and split ZIP volumes are numbered 0, 1, 2… with no gaps. A gap
            // means the "volumes" are unrelated files that only look like them (e.g.
            // `game.zip` next to a `game.z64` ROM): list the head on its own.
            if head.vol.scheme == .rarOld || head.vol.scheme == .zipSplit {
                let contiguous = members.enumerated().allSatisfy { $0.element.vol.index == $0.offset }
                if !contiguous {
                    if head.vol.index == 0 { out.append(head.item) }
                    continue
                }
            }
            let total = members.reduce(Int64(0)) { $0 + $1.item.size }
            let newest = members.map(\.item.modified).max() ?? head.item.modified
            out.append(ArchiveItem(url: head.item.url, kind: head.item.kind, size: total,
                                   modified: newest, parts: members.map(\.item.url)))
        }
        return out
    }
}
