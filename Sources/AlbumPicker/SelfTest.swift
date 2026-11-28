import AppKit
import Foundation

/// `AlbumPicker --selftest <photos folder> <scratch folder>`: exercises the real pipeline on real files
/// without a window. Writes sample decodes to the scratch folder so they can be looked at.
enum SelfTest {
    static func ms(_ t: CFAbsoluteTime) -> String { String(format: "%.0f ms", (CFAbsoluteTimeGetCurrent() - t) * 1000) }

    static func run() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--selftest"), i + 2 < args.count else {
            print("usage: --selftest <photos folder> <scratch folder>"); return
        }
        setvbuf(stdout, nil, _IOLBF, 0)   // line-buffered, so output survives a failure
        let root = URL(fileURLWithPath: args[i + 1])
        let out = URL(fileURLWithPath: args[i + 2])
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        var failures = 0
        func check(_ ok: Bool, _ what: String) { print(ok ? "  ok   \(what)" : "  FAIL \(what)"); if !ok { failures += 1 } }

        var t = CFAbsoluteTimeGetCurrent()
        let photos = Scanner.scan(root: root)
        print("scan: \(photos.count) photos in \(ms(t))")
        let pairs = photos.filter { $0.jpg != nil && $0.raw != nil }.count
        let rawOnly = photos.filter { $0.jpg == nil }.count
        print("  RAW+JPG pairs \(pairs), JPG only \(photos.count - pairs - rawOnly), RAW only \(rawOnly)")
        for s in [Source.traditional, .candid, .other] {
            let g = Dictionary(grouping: photos.filter { $0.source == s }, by: \.group).mapValues(\.count)
            if !g.isEmpty { print("  \(s.title): \(g.sorted { $0.key < $1.key }.map { "\($0.key.isEmpty ? "-" : $0.key)=\($0.value)" }.joined(separator: " "))") }
        }
        check(Set(photos.map(\.id)).count == photos.count, "photo ids unique")
        check(Set(photos.map { $0.name.lowercased() }).count == photos.count, "file names unique across folders (export folders cannot collide)")

        t = CFAbsoluteTimeGetCurrent()
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: photos.count) { k in
            let m = Scanner.readMeta(photos[k].displayURL)
            lock.lock(); photos[k].meta = m; lock.unlock()
        }
        print("metadata (cold, all photos): \(ms(t))")
        check(photos.allSatisfy { $0.meta != nil }, "every photo has metadata")
        let noDate = photos.filter { $0.meta?.date == nil }
        check(noDate.isEmpty, "every photo has a capture time (\(noDate.count) missing)")
        let portrait = photos.filter { ($0.meta?.height ?? 0) > ($0.meta?.width ?? 0) }
        print("  portrait photos: \(portrait.count)")
        let cams = Dictionary(grouping: photos, by: { $0.meta?.camera ?? "?" }).mapValues(\.count)
        print("  cameras: \(cams.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: ", "))")
        for (cam, list) in Dictionary(grouping: photos, by: { $0.meta?.camera ?? "?" }) {
            let d = list.compactMap { $0.meta?.date }.sorted()
            if let a = d.first, let b = d.last {
                print("    \(cam): \(Scanner.displayDate.string(from: a)) → \(Scanner.displayDate.string(from: b))")
            }
        }

        // Decode timings on samples: landscape + portrait, traditional JPG + candid pair.
        var samples: [Photo] = []
        if let a = photos.first(where: { $0.source == .traditional && ($0.meta?.width ?? 0) > ($0.meta?.height ?? 0) }) { samples.append(a) }
        if let a = photos.first(where: { $0.source == .traditional && ($0.meta?.height ?? 0) > ($0.meta?.width ?? 0) }) { samples.append(a) }
        if let a = photos.first(where: { $0.hasRaw && ($0.meta?.width ?? 0) > ($0.meta?.height ?? 0) }) { samples.append(a) }
        if let a = photos.first(where: { $0.hasRaw && ($0.meta?.height ?? 0) > ($0.meta?.width ?? 0) }) { samples.append(a) }
        for p in samples {
            print("sample \(p.name) (\(p.label), \(p.meta!.width)×\(p.meta!.height))")
            t = CFAbsoluteTimeGetCurrent()
            let th = Decode.image(p.displayURL, maxPixel: ImagePipeline.thumbPixels)
            print("  thumbnail \(th.map { "\($0.width)×\($0.height)" } ?? "nil") \(ms(t))")
            t = CFAbsoluteTimeGetCurrent()
            let pv = Decode.image(p.displayURL, maxPixel: 3456)
            print("  screen preview \(pv.map { "\($0.width)×\($0.height)" } ?? "nil") \(ms(t))")
            if let pv { Decode.writeJPEG(pv, to: out.appendingPathComponent("\(p.name)-jpg.jpg"), quality: 0.8) }
            t = CFAbsoluteTimeGetCurrent()
            let longest = max(p.meta!.width, p.meta!.height)
            let full = Decode.image(p.displayURL, maxPixel: longest)
            print("  full resolution \(full.map { "\($0.width)×\($0.height)" } ?? "nil") \(ms(t))")
            check(full.map { max($0.width, $0.height) == longest } ?? false, "full decode is true full size")
            check(pv.map { ($0.height > $0.width) == (p.meta!.height > p.meta!.width) } ?? false, "preview orientation matches metadata")
            if let r = p.raw {
                t = CFAbsoluteTimeGetCurrent()
                let rp = Decode.raw(r, maxPixel: 3456)
                print("  RAW screen render \(rp.map { "\($0.width)×\($0.height)" } ?? "nil") \(ms(t))")
                check(rp != nil, "RAW decodes")
                check(rp.map { ($0.height > $0.width) == (p.meta!.height > p.meta!.width) } ?? false, "RAW orientation matches JPG")
                if let rp { Decode.writeJPEG(rp, to: out.appendingPathComponent("\(p.name)-raw.jpg"), quality: 0.8) }
                t = CFAbsoluteTimeGetCurrent()
                let rf = Decode.raw(r, maxPixel: 0)
                print("  RAW full render \(rf.map { "\($0.width)×\($0.height)" } ?? "nil") \(ms(t))")
            }
        }

        // Thumbnail throughput on 120 photos, parallel like the app.
        let batch = Array(photos.shuffled().prefix(120))
        t = CFAbsoluteTimeGetCurrent()
        DispatchQueue.concurrentPerform(iterations: batch.count) { k in _ = Decode.image(batch[k].displayURL, maxPixel: ImagePipeline.thumbPixels) }
        let per = (CFAbsoluteTimeGetCurrent() - t) / Double(batch.count)
        print(String(format: "thumbnails: %.1f ms each in parallel → all %d in ~%.0f s (first launch only, cached after)", per * 1000, photos.count, per * Double(photos.count)))

        // Importer: names with/without underscore/extension, bare numbers, junk.
        let a = photos[0], b = photos[photos.count / 2], c = photos[photos.count - 1]
        let digits = String(b.name.reversed().prefix { $0.isNumber }.reversed())
        let list = "Photo,Album\n\(a.name).JPG,x\n\(b.name.trimmingCharacters(in: CharacterSet(charactersIn: "_")))\n\(c.name.lowercased())\nNOPE9999\n"
        let lf = out.appendingPathComponent("import-test.csv")
        try? list.write(to: lf, atomically: true, encoding: .utf8)
        let rep = Importer.read(lf, photos: photos)
        check(Set(rep.matched.map(\.id)) == Set([a.id, b.id, c.id]), "import matches names in any spelling (\(rep.matched.count) of 3)")
        check(rep.unmatched == ["NOPE9999"], "import reports unknown names only (\(rep.unmatched))")
        let numberOnly = out.appendingPathComponent("import-numbers.txt")
        try? "\(digits)\n".write(to: numberOnly, atomically: true, encoding: .utf8)
        let rep2 = Importer.read(numberOnly, photos: photos)
        let sameNumber = photos.filter { $0.name.hasSuffix(digits) }.count
        check(sameNumber == 1 ? rep2.matched.first?.id == b.id : rep2.matched.isEmpty,
              "bare number \(digits) matches only when unambiguous (\(sameNumber) photos end with it)")

        // Export: 3 picks incl. a RAW pair, verified copies, lists, re-run skips identical, originals untouched.
        let model = AppModel()
        model.photos = photos
        // Any library works: fall back to the first photos when there is no traditional/RAW sample.
        let pickA = samples.first ?? photos[0]
        let pickB = samples.first(where: \.hasRaw) ?? photos.first(where: { $0.id != pickA.id && $0.hasRaw }) ?? photos[min(1, photos.count - 1)]
        model.change([pickA.id: Mark(flag: .pick, album: .family, stars: 3), pickB.id: Mark(flag: .pick, album: .couple, stars: 0)], undoable: true)
        check(model.stats.family == 1 && model.stats.couple == 1, "stats count picks by album")
        model.undo()
        check(model.stats.picked == 0, "undo restores")
        model.redo()
        check(model.stats.picked == 2, "redo re-applies")
        let originals = [pickA, pickB].flatMap(\.files)
        let before = originals.map { (try? Exporter.sha256(of: $0)).map { "\($0)" } ?? "" }
        let modsBefore = originals.map { (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? nil }
        let dest = out.appendingPathComponent("export-test", isDirectory: true)
        try? FileManager.default.removeItem(at: dest)
        check(Exporter.validate(root.appendingPathComponent("x"), root: root) != nil, "export refuses a folder inside the originals")
        let opts = ExportOptions(scope: .all, writeList: true, copyFiles: true, includeRAW: true, destination: dest)
        t = CFAbsoluteTimeGetCurrent()
        let r1 = Exporter().run(opts, plan: Exporter.plan(.all, model: model)) { _, _ in }
        print("export: \(r1.copied) files, \(ByteCountFormatter.string(fromByteCount: r1.bytes, countStyle: .file)) in \(ms(t)); errors \(r1.errors)")
        let expectFiles = [pickA, pickB].reduce(0) { $0 + $1.files.count }
        check(r1.errors.isEmpty && r1.copied == expectFiles, "export copied \(expectFiles) files with no errors")
        check(FileManager.default.fileExists(atPath: dest.appendingPathComponent("Family/\(pickA.displayURL.lastPathComponent)").path), "family pick in Family/")
        if let raw = pickB.raw { check(FileManager.default.fileExists(atPath: dest.appendingPathComponent("Couple/\(raw.lastPathComponent)").path), "couple RAW in Couple/") }
        let csv = (try? FileManager.default.contentsOfDirectory(atPath: dest.path))?.first { $0.hasSuffix(".csv") }
        check(csv != nil, "CSV list written (\(csv ?? "none"))")
        if let csv { print((try? String(contentsOf: dest.appendingPathComponent(csv), encoding: .utf8)) ?? "") }
        let r2 = Exporter().run(opts, plan: Exporter.plan(.all, model: model)) { _, _ in }
        check(r2.copied == 0 && r2.skippedIdentical == expectFiles, "re-running export skips identical files")
        let leftovers = (FileManager.default.enumerator(atPath: dest.path)?.allObjects as? [String] ?? []).filter { $0.hasSuffix(".partial") }
        check(leftovers.isEmpty, "no partial files left")
        let after = originals.map { (try? Exporter.sha256(of: $0)).map { "\($0)" } ?? "" }
        let modsAfter = originals.map { (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? nil }
        check(before == after && modsBefore == modsAfter, "originals byte-identical and timestamps unchanged")

        // Match: traditional ↔ candid by time. Generic checks; photo-specific expectations for a real
        // library live in an optional local file next to the photos' scratch folder (never committed):
        // <scratch>/selftest-expect.json  {"pairs": [["_TRAD", "_CANDID"]], "offsets": {"Camera": -370}}
        let mm = AppModel()
        mm.photos = photos
        mm.clockOffsets = [:]
        if let trad = photos.first(where: { $0.source == .traditional && !mm.matches(for: $0).isEmpty }) {
            let found = mm.matches(for: trad)
            check(found.allSatisfy { abs($0.delta) <= mm.matchWindow && $0.photo.source == .candid }, "matches are candid and inside the window")
            check(zip(found, found.dropFirst()).allSatisfy { $0.delta <= $1.delta }, "matches are in time order")
            if let cam = found.first?.photo.meta?.camera {
                mm.clockOffsets = [cam: 86400]
                check(!mm.matches(for: trad).contains { $0.photo.id == found.first!.photo.id }, "camera clock shift moves matches")
                mm.clockOffsets = [:]
            }
        }
        t = CFAbsoluteTimeGetCurrent()
        let detected = ClockDetect.offsets(photos)
        print("  detected clock offsets: \(detected.map { "\($0.key) \(Int($0.value))s" }.sorted()) in \(ms(t))")
        // Lining clocks up must not make near-simultaneous pairs rarer.
        func close(_ m: AppModel) -> Int {
            photos.filter { $0.source == .traditional }.filter { p in m.matches(for: p).contains { abs($0.delta) <= 10 } }.count
        }
        let pairsBefore = close(mm)
        mm.autoOffsets = detected
        let pairsAfter = close(mm)
        check(pairsAfter >= pairsBefore, "detected clocks give at least as many ≤10 s pairs (\(pairsBefore) → \(pairsAfter))")
        let expectURL = out.appendingPathComponent("selftest-expect.json")
        if let d = try? Data(contentsOf: expectURL), let e = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            for (cam, want) in (e["offsets"] as? [String: Double]) ?? [:] {
                check(abs((detected[cam] ?? 0) - want) <= 15, "\(cam) clock detected ≈ \(Int(want)) s (got \(Int(detected[cam] ?? 0)))")
            }
            for pair in (e["pairs"] as? [[String]]) ?? [] {
                guard pair.count == 2, let tp = photos.first(where: { $0.name == pair[0] }) else { check(false, "pair \(pair) present"); continue }
                let best = mm.matches(for: tp).min { abs($0.delta) < abs($1.delta) }
                check(best?.photo.name == pair[1], "closest match for \(pair[0]) is \(pair[1]) (got \(best?.photo.name ?? "none"))")
            }
        }
        var totalT = 0, withMatch = 0
        for p in photos where p.source == .traditional { totalT += 1; if !mm.matches(for: p).isEmpty { withMatch += 1 } }
        print("  traditional photos with a candid shot within ±2 min: \(withMatch) of \(totalT)")
        UserDefaults.standard.removeObject(forKey: "clockOffsets")

        // Multi-select: every action applies to all selected photos, one undo step each.
        let ms = AppModel()
        ms.photos = photos
        ms.refilter()
        ms.click(0, command: false, shift: false)
        ms.click(5, command: false, shift: true)
        check(ms.selection.count == 6, "⇧-click selects a range of 6 (\(ms.selection.count))")
        ms.toggleShoot()
        check(ms.stats.shoot == 6, "S tags all 6 selected (\(ms.stats.shoot))")
        ms.undo()
        check(ms.stats.shoot == 0, "one ⌘Z untags all 6")
        ms.setShoot(true)
        check(ms.stats.shoot == 6, "info-panel Couple shoot checkbox tags all 6 (\(ms.stats.shoot))")
        ms.setShoot(false)
        check(ms.stats.shoot == 0, "unticking it untags all 6")
        ms.setFlag(.pick, album: .family)
        check(ms.stats.family == 6, "Family button picks all 6 (\(ms.stats.family))")
        ms.setFlag(.pick, album: .family)
        check(ms.stats.family == 0, "pressing Family again clears all 6")
        ms.setFlag(.reject, album: .family)
        check(ms.stats.rejected == 6, "Reject button rejects all 6")
        ms.setFlag(.none, album: .family)
        check(ms.stats.rejected == 0, "Clear clears all 6")
        ms.setStarsAll(4)
        check(ms.keyTargets.allSatisfy { ms.mark($0).stars == 4 }, "star button rates all 6")
        ms.click(2, command: true, shift: false)
        check(ms.selection.count == 5, "⌘-click removes one from the selection (\(ms.selection.count))")
        check(ms.currentPhoto.map { ms.selection.contains($0.id) } == true, "after ⌘-click deselect, the cursor is on a selected photo")
        ms.extend(to: 8)
        check(ms.selection.count >= 7, "⇧-arrow style extend grows the selection (\(ms.selection.count))")
        ms.selectAll()
        check(ms.selection.count == ms.visible.count, "⌘A selects the whole view")
        ms.click(3, command: false, shift: false)
        check(ms.selection.isEmpty && ms.keyTargets.count == 1, "plain click goes back to one photo")

        print(failures == 0 ? "\nALL CHECKS PASSED" : "\n\(failures) CHECK(S) FAILED")
    }
}
