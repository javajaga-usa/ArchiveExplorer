import Foundation

/// Every archive family the app can detect and extract.
enum ArchiveKind: String, CaseIterable, Identifiable, Codable {
    case zip, rar, sevenZip, tar, tarGz, tarBz2, tarXz, tarZst, tarLz4, gzip, bzip2, xz, zstd
    case iso, dmg, cpio, xar, pkg, lzma, lz4, ar, cab, lha, warc, jar

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .zip: return "ZIP"
        case .rar: return "RAR"
        case .sevenZip: return "7-Zip"
        case .tar: return "TAR"
        case .tarGz: return "TAR.GZ"
        case .tarBz2: return "TAR.BZ2"
        case .tarXz: return "TAR.XZ"
        case .tarZst: return "TAR.ZST"
        case .tarLz4: return "TAR.LZ4"
        case .gzip: return "GZIP"
        case .bzip2: return "BZIP2"
        case .xz: return "XZ"
        case .zstd: return "Zstandard"
        case .iso: return "ISO image"
        case .dmg: return "Disk image"
        case .cpio: return "CPIO"
        case .xar: return "XAR"
        case .pkg: return "Installer package"
        case .lzma: return "LZMA"
        case .lz4: return "LZ4"
        case .ar: return "AR"
        case .cab: return "Cabinet"
        case .lha: return "LHA"
        case .warc: return "WARC"
        case .jar: return "JAR"
        }
    }

    var systemImage: String {
        switch self {
        case .dmg, .iso: return "opticaldiscdrive"
        case .pkg: return "shippingbox"
        case .jar: return "cup.and.saucer"
        default: return "doc.zipper"
        }
    }

    /// Lower-cased extensions, longest first so `.tar.gz` wins over `.gz`.
    static let extensionMap: [(ext: String, kind: ArchiveKind)] = [
        ("tar.gz", .tarGz), ("tgz", .tarGz),
        ("tar.bz2", .tarBz2), ("tbz", .tarBz2), ("tbz2", .tarBz2),
        ("tar.xz", .tarXz), ("txz", .tarXz),
        ("tar.zst", .tarZst), ("tzst", .tarZst),
        ("tar.lz4", .tarLz4), ("tlz4", .tarLz4), ("tar.lzma", .tar),
        ("zip", .zip), ("zipx", .zip), ("ipa", .zip), ("apk", .zip),
        ("jar", .jar), ("war", .jar), ("ear", .jar),
        ("rar", .rar),
        ("7z", .sevenZip),
        ("tar", .tar),
        ("gz", .gzip), ("bz2", .bzip2), ("xz", .xz), ("zst", .zstd),
        ("lzma", .lzma), ("lz4", .lz4),
        ("iso", .iso), ("img", .iso),
        ("dmg", .dmg), ("sparseimage", .dmg), ("sparsebundle", .dmg),
        ("cpio", .cpio),
        ("xar", .xar), ("pkg", .pkg), ("mpkg", .pkg),
        // `.a` (static libraries) is deliberately not listed: they are build output, not archives.
        ("deb", .ar),
        ("cab", .cab), ("lha", .lha), ("lzh", .lha),
        ("warc", .warc),
    ]

    static func kind(forFileName name: String) -> ArchiveKind? {
        let lower = name.lowercased()
        for entry in extensionMap where lower.hasSuffix("." + entry.ext) {
            return entry.kind
        }
        return nil
    }

    /// Identify a file by its magic bytes when the extension is missing or misleading.
    static func kind(forSignature bytes: [UInt8]) -> ArchiveKind? {
        func starts(_ sig: [UInt8]) -> Bool { bytes.count >= sig.count && Array(bytes[0..<sig.count]) == sig }
        if starts([0x50, 0x4B, 0x03, 0x04]) || starts([0x50, 0x4B, 0x05, 0x06]) { return .zip }
        if starts([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07]) { return .rar }
        if starts([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]) { return .sevenZip }
        if starts([0x1F, 0x8B]) { return .gzip }
        if starts([0x42, 0x5A, 0x68]) { return .bzip2 }
        if starts([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]) { return .xz }
        if starts([0x28, 0xB5, 0x2F, 0xFD]) { return .zstd }
        if starts([0x04, 0x22, 0x4D, 0x18]) { return .lz4 }
        if starts([0x78, 0x61, 0x72, 0x21]) { return .xar }
        if starts([0x4D, 0x53, 0x43, 0x46]) { return .cab }
        if starts([0x21, 0x3C, 0x61, 0x72, 0x63, 0x68, 0x3E]) { return .ar }
        if starts([0x30, 0x37, 0x30, 0x37, 0x30]) { return .cpio }
        if bytes.count >= 262 && Array(bytes[257..<262]) == [0x75, 0x73, 0x74, 0x61, 0x72] { return .tar }
        return nil
    }
}
