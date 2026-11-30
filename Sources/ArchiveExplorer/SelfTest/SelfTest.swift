import Foundation

/// Built-in test suite: `ArchiveExplorer --self-test` (or the binary inside the .app).
/// Unit checks for naming, kind detection, multi-part grouping and media classification,
/// then end-to-end extractions of sample archives created in a temporary folder.
enum SelfTest {
    private static var passed = 0
    private static var failed: [String] = []
    private static var skipped: [String] = []

    private static func check(_ ok: Bool, _ name: String, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1; print("  ✓ \(name)") } else {
            let d = detail()
            failed.append(name); print("  ✗ \(name)\(d.isEmpty ? "" : " — \(d)")")
        }
    }

    static func run() -> Bool {
        print("Archive Explorer self-test")
        print("7-Zip: \(ExternalArchiveTool.sevenZip?.path ?? "none") · unar: \(ExternalArchiveTool.unar?.path ?? "none")")
        unitTests()
        integrationTests()
        print("\n\(passed) passed, \(failed.count) failed, \(skipped.count) skipped")
        for s in skipped { print("  skipped: \(s)") }
        for f in failed { print("  FAILED: \(f)") }
        return failed.isEmpty
    }

    // MARK: - Unit

    private static func unitTests() {
        print("\n[UniqueName]")
        for (input, expected) in [("photos.tar.gz", "photos"), ("photos.tgz", "photos"), ("a.b.zip", "a.b"),
                                  ("Backup.7z", "Backup"), ("noext", "noext"), ("x.tar.zst", "x"), (".zip", ".zip")] {
            check(UniqueName.baseName(for: input) == expected, "baseName(\(input)) == \(expected)",
                  UniqueName.baseName(for: input))
        }
        check(UniqueName.folderBaseName(for: "trip.part1.rar") == "trip", "folderBaseName strips .partN.rar")
        check(UniqueName.folderBaseName(for: "trip.7z.001") == "trip", "folderBaseName strips .7z.001")

        print("\n[ArchiveKind]")
        let names: [(String, ArchiveKind)] = [("a.zip", .zip), ("a.TAR.GZ", .tarGz), ("a.tar.zst", .tarZst),
            ("a.tar.lz4", .tarLz4), ("a.7z", .sevenZip), ("a.rar", .rar), ("a.zst", .zstd), ("a.lz4", .lz4),
            ("a.deb", .ar), ("a.dmg", .dmg), ("a.xz", .xz)]
        for (n, k) in names { check(ArchiveKind.kind(forFileName: n) == k, "kind(\(n)) == \(k)") }
        check(ArchiveKind.kind(forFileName: "libfoo.a") == nil, ".a static libraries are not archives")
        check(ArchiveKind.kind(forSignature: [0x50, 0x4B, 0x03, 0x04]) == .zip, "zip signature")
        check(ArchiveKind.kind(forSignature: [0x28, 0xB5, 0x2F, 0xFD]) == .zstd, "zstd signature")

        print("\n[MultiPart]")
        func item(_ p: String, _ k: ArchiveKind, _ size: Int64 = 10) -> ArchiveItem {
            ArchiveItem(url: URL(fileURLWithPath: p), kind: k, size: size, modified: Date(timeIntervalSince1970: 0))
        }
        let rar = MultiPart.group([item("/d/t.part2.rar", .rar), item("/d/t.part1.rar", .rar), item("/d/t.part3.rar", .rar)])
        check(rar.count == 1 && rar[0].name == "t.part1.rar" && rar[0].size == 30 && rar[0].parts.count == 3,
              ".partN.rar grouped under part1 with total size")
        let mixed = MultiPart.group([
            item("/d/a.rar", .rar), item("/d/a.r00", .rar), item("/d/a.r01", .rar),
            item("/d/b.zip", .zip), item("/d/b.z01", .zip),
            item("/d/c.7z.001", .sevenZip), item("/d/c.7z.002", .sevenZip),
            item("/d/single.zip", .zip), item("/e/a.r00", .rar),
        ]).sorted { $0.url.path < $1.url.path }
        check(mixed.map(\.name) == ["a.rar", "b.zip", "c.7z.001", "single.zip"], ".rNN / .zNN / .001 heads",
              mixed.map(\.name).joined(separator: ","))
        check(mixed.map(\.parts.count) == [3, 2, 2, 1], "part counts")
        check(MultiPart.group([item("/d/m.mkv.002", .sevenZip)]).isEmpty, "numbered set without .001 dropped")

        print("\n[MediaInspector]")
        check(MediaInspector.classify(entries: ["trip/a.JPG", "trip/b.heic", "trip/notes.txt"]) == .contains, "photos are media")
        check(MediaInspector.classify(entries: ["src/app.ts", "src/index.ts"]) == .none, ".ts is TypeScript, not video")
        check(MediaInspector.classify(entries: ["cam/00001.MTS", "cam/00002.m2ts"]) == .contains, ".mts/.m2ts still video")
        check(MediaInspector.classify(entries: ["app/package.json", "app/icon.png", "app/logo.png"]) == .none, "code project with icons")
        check(MediaInspector.classify(entries: ["Payload/App.app/icon.png"]) == .none, "iOS Payload/ is software")
        check(MediaInspector.classify(entries: ["classes.dex", "res/a.png"]) == .none, "Android classes.dex is software")
        check(MediaInspector.classify(entries: ["setup.exe", "a.jpg", "b.jpg"]) == .none, "archive with .exe is software")
        check(MediaInspector.inspect(item("/x/a.ipa", .zip)) == .none, ".ipa by name is software")

        print("\n[ProcessRunner]")
        let start = Date()
        let r = ProcessRunner.run("/bin/sh", ["-c", "head -c 2000000 /dev/zero | tr '\\0' e >&2; head -c 2000000 /dev/zero | tr '\\0' o"])
        check(r.status == 0 && r.stderr.count == 2_000_000 && r.stdout.count == 2_000_000 && Date().timeIntervalSince(start) < 20,
              "2 MB on stderr and stdout doesn't deadlock")
    }

    // MARK: - Integration

    private static let fm = FileManager.default

    @discardableResult
    private static func sh(_ cmd: String, in dir: URL) -> Bool {
        let r = ProcessRunner.run("/bin/sh", ["-c", "cd '\(dir.path)' && \(cmd)"])
        if r.status != 0 { print("    (setup failed: \(cmd): \(r.stderr.prefix(200)))") }
        return r.status == 0
    }

    private static func files(in dir: URL) -> [String] {
        let dir = dir.resolvingSymlinksInPath()   // /var → /private/var
        guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        let base = dir.path + "/"
        return e.compactMap { ($0 as? URL) }.filter {
            (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }.map { $0.resolvingSymlinksInPath().path.replacingOccurrences(of: base, with: "") }.sorted()
    }

    private static func integrationTests() {
        let root = fm.temporaryDirectory.appendingPathComponent("ae-selftest-\(UniqueName.randomCode())")
        let src = root.appendingPathComponent("src"), pg = root.appendingPathComponent("Playground")
        try? fm.createDirectory(at: src, withIntermediateDirectories: true)
        try? fm.createDirectory(at: pg, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let seven = ExternalArchiveTool.sevenZip?.path
        let zstd = ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd"].first(where: fm.isExecutableFile(atPath:))
        let lz4 = ["/opt/homebrew/bin/lz4", "/usr/local/bin/lz4"].first(where: fm.isExecutableFile(atPath:))

        // Sample content.
        sh("mkdir -p c/photos c/code && echo hello > c/hello.txt && printf 'JPEGDATA' > c/photos/a.jpg "
           + "&& printf 'JPEG2' > c/photos/B.JPG && echo 'x' > c/code/main.swift && echo '{}' > c/code/package.json", in: src)
        let c = src.appendingPathComponent("c")

        func item(_ name: String) -> ArchiveItem {
            let u = src.appendingPathComponent(name)
            let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return ArchiveItem(url: u, kind: ArchiveKind.kind(forFileName: name) ?? .zip,
                               size: Int64(v?.fileSize ?? 0), modified: v?.contentModificationDate ?? Date())
        }
        func extractor(_ o: Extractor.Options = .init(mediaFilesOnly: false, skipAlreadyExtracted: false),
                       index: ExtractionIndex? = nil, registry: ProcessRegistry = ProcessRegistry()) -> Extractor {
            Extractor(playground: pg, options: o, registry: registry, index: index)
        }
        func run(_ x: Extractor, _ it: ArchiveItem) -> (URL?, Error?) {
            do { return (try x.extract(it, progress: { _ in }), nil) } catch { return (nil, error) }
        }
        func expectFiles(_ name: String, _ it: ArchiveItem, _ expected: [String], _ x: Extractor? = nil) {
            let (dest, err) = run(x ?? extractor(), it)
            guard let dest else { check(false, name, err?.localizedDescription ?? "no destination"); return }
            let got = files(in: dest).filter { $0 != ManifestWriter.folderManifestName }
            check(expected.allSatisfy { e in got.contains { $0.hasSuffix(e) } }, name, got.joined(separator: ", "))
        }

        print("\n[Extraction]")
        sh("cd c && zip -qr ../plain.zip .", in: src)
        let plain = item("plain.zip")
        let (pd, _) = run(extractor(), plain)
        check(pd != nil && fm.fileExists(atPath: pd!.appendingPathComponent("hello.txt").path), "zip")
        check(pd.map { fm.fileExists(atPath: $0.appendingPathComponent(".ninaivu.json").path) } ?? false, ".ninaivu.json written")
        check(pd.map { $0.lastPathComponent.hasPrefix("plain_") } ?? false, "name_code folder")

        sh("cd c && zip -qr -P secret ../enc.zip .", in: src)
        var o = Extractor.Options(mediaFilesOnly: false, skipAlreadyExtracted: false)
        o.passwordCandidates = ["wrong", "secret"]
        expectFiles("encrypted zip (ZipCrypto) with saved passwords", item("enc.zip"), ["hello.txt"], extractor(o))
        let (_, noPw) = run(extractor(), item("enc.zip"))
        check({ if case Extractor.ExtractError.passwordRequired? = noPw as? Extractor.ExtractError { return true }; return false }(),
              "encrypted zip without password asks for one", noPw?.localizedDescription ?? "succeeded?!")

        sh("tar -czf tgz.tar.gz -C c .", in: src)
        expectFiles("tar.gz", item("tgz.tar.gz"), ["hello.txt", "photos/a.jpg"])
        sh("printf 'just one file' > note.txt && gzip -k note.txt && /usr/bin/compression_tool -encode -a lzma -i note.txt -o note.txt.xz", in: src)
        expectFiles("single .gz", item("note.txt.gz"), ["note.txt"])
        expectFiles("single .xz (compression_tool)", item("note.txt.xz"), ["note.txt"])

        if let seven {
            sh("'\(seven)' a -bso0 -tzip -mem=AES256 -psecret aes.zip ./c/* >/dev/null", in: src)
            var oa = Extractor.Options(mediaFilesOnly: false, skipAlreadyExtracted: false); oa.password = "secret"
            expectFiles("AES zip falls back past unzip", item("aes.zip"), ["hello.txt"], extractor(oa))
            sh("'\(seven)' a -bso0 s.7z ./c/* >/dev/null", in: src)
            expectFiles("7z", item("s.7z"), ["hello.txt"])
            sh("'\(seven)' a -bso0 -mhe=on -ptopsecret e.7z ./c/* >/dev/null", in: src)
            var oe = Extractor.Options(mediaFilesOnly: false, skipAlreadyExtracted: false); oe.passwordCandidates = ["topsecret"]
            expectFiles("encrypted 7z (header encryption) via 7zz", item("e.7z"), ["hello.txt"], extractor(oe))
            sh("mkdir split7 && head -c 300000 /dev/urandom > c/rand.bin && '\(seven)' a -bso0 -v100k split7/big.7z ./c/* >/dev/null", in: src)
        } else { skipped.append("7z / AES zip / split 7z (no 7zz)") }

        sh("mkdir splitzip && cd splitzip && head -c 300000 /dev/urandom > r.bin && zip -q -s 100k sz.zip r.bin && rm r.bin", in: src)
        if let zstd {
            sh("'\(zstd)' -q note.txt -o note.txt.zst && tar -cf t.tar -C c . && '\(zstd)' -q t.tar -o tz.tar.zst", in: src)
            if seven != nil {
                expectFiles("single .zst (7zz)", item("note.txt.zst"), ["note.txt"])
                expectFiles("tar.zst (7zz + tar)", item("tz.tar.zst"), ["hello.txt", "photos/a.jpg"])
            }
        } else { skipped.append(".zst samples (no zstd to create them)") }
        if let lz4 {
            sh("'\(lz4)' -q note.txt note.txt.lz4 && '\(lz4)' -q -l note.txt legacy.txt.lz4 && tar -cf t2.tar -C c . "
               + "&& '\(lz4)' -q t2.tar tl.tar.lz4 && head -c 3000000 /dev/urandom | base64 > big.txt && '\(lz4)' -q big.txt big.txt.lz4", in: src)
            expectFiles("single .lz4 (built-in decoder)", item("note.txt.lz4"), ["note.txt"])
            expectFiles("legacy-format .lz4", item("legacy.txt.lz4"), ["legacy.txt"])
            expectFiles("tar.lz4 (built-in decoder + tar)", item("tl.tar.lz4"), ["hello.txt"])
            let (bd, be) = run(extractor(), item("big.txt.lz4"))
            let same = bd.map { fm.contentsEqual(atPath: $0.appendingPathComponent("big.txt").path,
                                                 andPath: src.appendingPathComponent("big.txt").path) } ?? false
            check(same, "4 MB .lz4 decodes byte-identical", be?.localizedDescription ?? "")
        } else { skipped.append(".lz4 samples (no lz4 to create them)") }

        // Nested: outer.zip contains inner.zip (+ a photo).
        sh("mkdir nest && cd c && zip -qr ../nest/inner.zip photos && cd ../nest && printf J > top.jpg && zip -q ../outer.zip inner.zip top.jpg", in: src)
        var on = Extractor.Options(mediaFilesOnly: false, skipAlreadyExtracted: false); on.extractNested = true
        let (nd, ne) = run(extractor(on), item("outer.zip"))
        let nf = nd.map(files(in:)) ?? []
        check(nf.contains { $0.hasPrefix("inner_") && $0.hasSuffix("photos/a.jpg") } && !nf.contains("inner.zip"),
              "nested zip extracted into inner_code, inner archive removed", ne?.localizedDescription ?? nf.joined(separator: ", "))

        // Media-only.
        sh("cd c/code && zip -q ../../code.zip *", in: src)
        let om = Extractor.Options(mediaFilesOnly: true, skipAlreadyExtracted: false)
        let before = (try? fm.contentsOfDirectory(atPath: pg.path).count) ?? 0
        let (_, me) = run(extractor(om), item("code.zip"))
        let after = (try? fm.contentsOfDirectory(atPath: pg.path).count) ?? 0
        check({ if case Extractor.ExtractError.noMedia? = me as? Extractor.ExtractError { return true }; return false }() && before == after,
              "code-only zip in media-only mode → No media, folder removed", me?.localizedDescription ?? "succeeded")
        let (md, _) = run(extractor(om), plain)
        let mf = (md.map(files(in:)) ?? []).filter { $0 != ManifestWriter.folderManifestName }
        check(mf.sorted() == ["photos/B.JPG", "photos/a.jpg"], "zip with jpgs keeps only media", mf.joined(separator: ", "))
        let (td, tde) = run(extractor(om), item("tgz.tar.gz")); if let tde { print("    error:", tde.localizedDescription) }
        let tf = (td.map(files(in:)) ?? []).filter { $0 != ManifestWriter.folderManifestName }
        check(tf.map { $0.replacingOccurrences(of: "./", with: "") }.sorted() == ["photos/B.JPG", "photos/a.jpg"],
              "tar.gz media-only via --include patterns", tf.joined(separator: ", "))

        // Already-extracted index.
        let index = ExtractionIndex(playground: pg)
        let oi = Extractor.Options(mediaFilesOnly: false, skipAlreadyExtracted: true)
        let (first, _) = run(extractor(oi, index: index), item("tgz.tar.gz"))
        let (_, again) = run(extractor(oi, index: ExtractionIndex(playground: pg)), item("tgz.tar.gz"))
        check(first != nil && { if case Extractor.ExtractError.alreadyExtracted? = again as? Extractor.ExtractError { return true }; return false }(),
              "second extraction skipped as already extracted (index reloaded from disk)")
        check(fm.fileExists(atPath: pg.appendingPathComponent(ExtractionIndex.fileName).path), "index file written")

        // Missing Playground is reported, never created.
        let gone = root.appendingPathComponent("Unplugged")
        let (_, ge) = run(Extractor(playground: gone, options: .init()), plain)
        check(ge != nil && !fm.fileExists(atPath: gone.path), "missing Playground fails and is not created")
        check(PlaygroundStore.problem(with: gone) != nil && PlaygroundStore.problem(with: pg) == nil, "Playground health check")

        // Cancel kills the running tool and removes the half-written folder.
        sh("head -c 1500000000 /dev/zero | gzip -1 > huge.bin.gz", in: src)
        let reg = ProcessRegistry()
        let countBefore = (try? fm.contentsOfDirectory(atPath: pg.path).count) ?? 0
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { reg.cancelAll() }
        let t0 = Date()
        let (_, ce) = run(extractor(registry: reg), item("huge.bin.gz"))
        let countAfter = (try? fm.contentsOfDirectory(atPath: pg.path).count) ?? 0
        check({ if case Extractor.ExtractError.cancelled? = ce as? Extractor.ExtractError { return true }; return false }()
              && countAfter == countBefore && Date().timeIntervalSince(t0) < 5,
              "cancel stops the tool and leaves no folder", "\(ce?.localizedDescription ?? "finished") \(countBefore)→\(countAfter)")

        // Scanner: hidden folders, junk folders, .a, multi-part grouping.
        print("\n[Scanner + multi-part extraction]")
        sh("mkdir -p .hidden .git && cp plain.zip .hidden/h.zip && cp plain.zip .git/g.zip && printf '!<arch>\\n' > libx.a", in: src)
        let sem = DispatchSemaphore(value: 0)
        var found: [ArchiveItem] = []
        Task.detached {
            found = await ArchiveScanner().scan(root: src, sniffSignatures: true) { _ in }.found
            sem.signal()
        }
        sem.wait()
        let names = Set(found.map(\.name))
        check(names.contains("h.zip"), "hidden folder scanned")
        check(!names.contains("g.zip"), ".git skipped")
        check(!names.contains("libx.a"), ".a not listed")
        check(names.contains("sz.zip") && !names.contains("sz.z01"), "split zip shown as one row")
        if let sz = found.first(where: { $0.name == "sz.zip" }) {
            check(sz.parts.count == 3, "split zip has 3 parts", "\(sz.parts.count)")
            expectFiles("split zip extracted from first part", sz, ["r.bin"])
        }
        if seven != nil {
            check(names.contains("big.7z.001") && !names.contains("big.7z.002"), "split 7z shown as one row")
            if let s7 = found.first(where: { $0.name == "big.7z.001" }) {
                check(s7.size > 300_000, "split 7z size is the total", "\(s7.size)")
                expectFiles("split 7z extracted", s7, ["rand.bin"])
                check(MediaInspector.inspect(s7) != .unknown("Couldn't read contents"), "split 7z can be inspected via 7zz")
            }
        }
    }
}
