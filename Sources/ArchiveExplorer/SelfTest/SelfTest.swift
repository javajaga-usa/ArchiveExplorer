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
        let rom = MultiPart.group([item("/d/game.zip", .zip), item("/d/game.z64", .zip)])
        check(rom.count == 1 && rom[0].name == "game.zip" && !rom[0].isMultiPart, "game.zip + game.z64 ROM not grouped",
              rom.map { "\($0.name):\($0.parts.count)" }.joined(separator: ","))
        let long = String(repeating: "é", count: 200)   // 400 bytes
        let fit = UniqueName.fitting(long, maxBytes: 249)
        check(fit.utf8.count <= 249 && !fit.isEmpty && long.hasPrefix(fit), "long names shortened to fit 255 bytes")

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

        reviewFixTests(src: src, c: c, pg: pg, item: item, extractor: extractor, run: run, expectFiles: expectFiles,
                       seven: seven, zstd: zstd)
    }

    // MARK: - Fixes from the 2026-12-23 review

    private static func reviewFixTests(src: URL, c: URL, pg: URL,
                                       item: (String) -> ArchiveItem,
                                       extractor: (Extractor.Options, ExtractionIndex?, ProcessRegistry) -> Extractor,
                                       run: (Extractor, ArchiveItem) -> (URL?, Error?),
                                       expectFiles: (String, ArchiveItem, [String], Extractor?) -> Void,
                                       seven: String?, zstd: String?) {
        print("\n[Review fixes 2026-12-23]")
        func isError(_ e: Error?, _ match: (Extractor.ExtractError) -> Bool) -> Bool {
            (e as? Extractor.ExtractError).map(match) ?? false
        }
        let plainOpts = Extractor.Options(mediaFilesOnly: false, skipAlreadyExtracted: false)
        let mediaOpts = Extractor.Options(mediaFilesOnly: true, skipAlreadyExtracted: false)

        // 1. Finder-hidden folders without a dot (like ~/Library) are skipped; dot-folders aren't.
        let scanRoot = src.appendingPathComponent("scanhidden")
        sh("mkdir -p scanhidden/SysHidden scanhidden/.mine scanhidden/deep/a/b/SysHidden2 "
           + "&& cp plain.zip scanhidden/SysHidden/s.zip && cp plain.zip scanhidden/.mine/m.zip "
           + "&& cp plain.zip scanhidden/deep/a/b/SysHidden2/s2.zip "
           + "&& chflags hidden scanhidden/SysHidden scanhidden/deep/a/b/SysHidden2", in: src)
        let names = Set(scan(scanRoot).map(\.name))
        check(!names.contains("s.zip") && !names.contains("s2.zip"), "Finder-hidden folders (like ~/Library) skipped",
              names.sorted().joined(separator: ","))
        check(names.contains("m.zip"), "dot-folders still scanned")

        // 3. .tar.zst full of photos counts as media.
        if let zstd, seven != nil {
            sh("tar -cf p.tar -C c photos && '\(zstd)' -q p.tar -o pz.tar.zst", in: src)
            let r = MediaInspector.inspect(item("pz.tar.zst"))
            check(r == .contains, ".tar.zst with photos is media", "\(r)")
        } else { skipped.append(".tar.zst media inspection (needs zstd + 7zz)") }

        // 4. Read-only folders inside an archive: media-only pruning still works.
        sh("mkdir -p rosrc/ro/sub && printf J > rosrc/ro/sub/pic.jpg && echo t > rosrc/ro/sub/notes.txt "
           + "&& chmod 555 rosrc/ro/sub rosrc/ro && cd rosrc && zip -qr ../ro.zip ro && cd .. && chmod -R u+w rosrc", in: src)
        let (rd, re) = run(extractor(mediaOpts, nil, ProcessRegistry()), item("ro.zip"))
        let rf = (rd.map(files(in:)) ?? []).filter { $0 != ManifestWriter.folderManifestName }
        check(rf == ["ro/sub/pic.jpg"], "media-only prunes inside read-only folders",
              re?.localizedDescription ?? rf.joined(separator: ", "))

        // 5. Nested + media-only: an inner archive that can't be opened is kept, not deleted.
        sh("mkdir -p nest2 && cd c && zip -qr -P innerpw ../nest2/locked.zip photos && cd ../nest2 "
           + "&& printf J > top.jpg && zip -q ../outer2.zip locked.zip top.jpg", in: src)
        var nm = mediaOpts; nm.extractNested = true
        do {
            let (dest, notes) = try extractor(nm, nil, ProcessRegistry()).extractReporting(item("outer2.zip"), progress: { _ in })
            let nf = files(in: dest)
            check(nf.contains("locked.zip") && nf.contains("top.jpg") && !notes.isEmpty,
                  "nested + media-only keeps the locked inner archive and says so", nf.joined(separator: ", "))
        } catch { check(false, "nested + media-only keeps the locked inner archive and says so", error.localizedDescription) }

        // 6. A damaged zip isn't reported as password protected. The cut lands inside
        // a deflated entry: cutting only the central directory (as plain.zip's tiny
        // stored files allow) isn't damage, since ditto and tar recover every file and exit 0.
        sh("mkdir -p damaged && seq 1 20000 > damaged/big.txt && cd damaged && zip -q ../whole.zip big.txt "
           + "&& cd .. && head -c 8000 whole.zip > broken.zip", in: src)
        let (_, be) = run(extractor(plainOpts, nil, ProcessRegistry()), item("broken.zip"))
        check(be != nil && !isError(be, { if case .passwordRequired = $0 { return true }; if case .wrongPassword = $0 { return true }; return false }),
              "damaged zip fails without asking for a password", be?.localizedDescription ?? "succeeded?!")

        // 7. Disk images: plain, encrypted without a password (fails fast, no dialog), encrypted with one.
        let dmgOK = sh("hdiutil create -quiet -srcfolder c/photos -format UDZO plain.dmg "
                       + "&& printf 'dmgpw' | hdiutil create -quiet -encryption AES-128 -stdinpass -srcfolder c/photos -format UDZO enc.dmg", in: src)
        if dmgOK {
            expectFiles("disk image", item("plain.dmg"), ["a.jpg"], nil)
            let t0 = Date()
            let (_, de) = run(extractor(plainOpts, nil, ProcessRegistry()), item("enc.dmg"))
            check(isError(de, { if case .passwordRequired = $0 { return true }; return false }) && Date().timeIntervalSince(t0) < 60,
                  "encrypted disk image without password asks for one (no dialog)", de?.localizedDescription ?? "succeeded?!")
            var dp = plainOpts; dp.passwordCandidates = ["nope", "dmgpw"]
            expectFiles("encrypted disk image with saved password", item("enc.dmg"), ["a.jpg"], extractor(dp, nil, ProcessRegistry()))
        } else { skipped.append("disk images (hdiutil create failed)") }

        // 8. Remembered "no media": the second media-only run skips the archive.
        sh("mkdir -p nomedia && echo x > nomedia/a.swift && echo y > nomedia/b.txt && zip -qr nomedia.zip nomedia", in: src)
        let idx = ExtractionIndex(playground: pg)
        let mi = Extractor.Options(mediaFilesOnly: true, skipAlreadyExtracted: true)
        let (_, n1) = run(extractor(mi, idx, ProcessRegistry()), item("nomedia.zip"))
        check(isError(n1, { if case .noMedia = $0 { return true }; return false }) && idx.isKnownNoMedia(item("nomedia.zip")),
              "no-media archive remembered in the index", n1?.localizedDescription ?? "succeeded?!")
        check(ExtractionIndex(playground: pg).destination(for: item("nomedia.zip")) == nil, "no-media entry isn't shown as already extracted")
    }

    private static func scan(_ root: URL) -> [ArchiveItem] {
        let sem = DispatchSemaphore(value: 0)
        var found: [ArchiveItem] = []
        Task.detached {
            found = await ArchiveScanner().scan(root: root, sniffSignatures: true) { _ in }.found
            sem.signal()
        }
        sem.wait()
        return found
    }
}
