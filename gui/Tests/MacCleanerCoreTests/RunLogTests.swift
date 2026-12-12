import XCTest

@testable import MacCleanerCore

final class RunLogTests: XCTestCase {
    private let t = #""time": "2026-12-12T12:40:21+0900""#

    private func line(_ event: String, _ fields: String = "") -> String {
        fields.isEmpty ? #"{\#(t), "event": "\#(event)"}"# : #"{\#(t), "event": "\#(event)", \#(fields)}"#
    }

    private func found(_ path: String) -> String {
        line("found", #""category": "caches", "path": "\#(path)", "size": 10, "mtime": 0, "reason": "r", "risk": "safe", "risk_note": null"#)
    }

    // MARK: - parse

    func testScanOnlyLog() {
        let detail = RunLogDetail.parse(lines: [
            line("scan", #""categories": ["logs", "caches"], "count": 2, "total_size": 30"#),
            found("/a"), found("/b"),
        ])
        XCTAssertEqual(detail.scan, .init(categories: ["logs", "caches"], count: 2, totalSize: 30))
        XCTAssertEqual(detail.foundCount, 2)
        XCTAssertTrue(detail.removed.isEmpty)
        XCTAssertNil(detail.done)
        XCTAssertEqual(detail.kindLabel, "スキャン")
    }

    func testTrashLog() {
        let detail = RunLogDetail.parse(lines: [
            line("scan", #""categories": ["logs"], "count": 3, "total_size": 30"#),
            line("skipped", #""message": "選ばれていない", "path": "/c""#),
            line("skipped", #""message": "パスのない理由""#),
            line("error", #""path": "/b", "message": "権限がありません""#),
            line("trashed", #""method": "finder", "category": "logs", "path": "/a", "size": 10, "mtime": 0, "reason": "r", "risk": "safe", "risk_note": null"#),
            line("done", #""moved": 1, "failed": 2, "size": 10, "permanent": false"#),
        ])
        XCTAssertEqual(detail.removed, [.init(path: "/a", size: 10, permanent: false)])
        XCTAssertEqual(detail.errors, [.init(path: "/b", message: "権限がありません")])
        XCTAssertEqual(detail.skipped, [.init(path: "/c", message: "選ばれていない"),
                                        .init(path: nil, message: "パスのない理由")])
        XCTAssertEqual(detail.done, .init(moved: 1, failed: 2, size: 10, permanent: false))
        XCTAssertEqual(detail.kindLabel, "ゴミ箱へ移動")
    }

    func testDeleteLog() {
        let detail = RunLogDetail.parse(lines: [
            line("deleted", #""method": "unlink", "path": "/a", "size": 5"#),
            line("done", #""moved": 1, "failed": 0, "size": 5, "permanent": true"#),
        ])
        XCTAssertEqual(detail.removed, [.init(path: "/a", size: 5, permanent: true)])
        XCTAssertEqual(detail.kindLabel, "今すぐ消去")
    }

    func testCancelledLog() {
        let detail = RunLogDetail.parse(lines: [
            line("scan", #""categories": [], "count": 0, "total_size": 0"#),
            line("cancelled"),
        ])
        XCTAssertTrue(detail.cancelled)
        XCTAssertEqual(detail.kindLabel, "中止")
    }

    func testUnreadable() {
        let detail = RunLogDetail.parse(lines: [
            line("unreadable", #""path": "/x", "message": "Operation not permitted""#),
            line("unreadable_more", #""count": 4"#),
        ])
        XCTAssertEqual(detail.unreadable, [.init(path: "/x", message: "Operation not permitted")])
        XCTAssertEqual(detail.unreadableMore, 4)
        XCTAssertEqual(detail.unreadableTotal, 5)
    }

    func testBrokenAndUnknownLinesAreIgnored() {
        let detail = RunLogDetail.parse(lines: [
            "", "これは JSON ではない", #"{"time": "x"}"#, #"[1, 2]"#, #"{"event": 3}"#,
            line("future_event", #""path": "/z""#),
            #"{"time": "x", "event": "found", "path": "/trunc"#,  // 書き込み途中で切れた行
            found("/ok"),
            line("done", #""moved": "壊れた値""#),
        ])
        XCTAssertEqual(detail.foundCount, 1)
        XCTAssertNil(detail.scan)
        // 値の型が違っても落ちずに 0 として読む
        XCTAssertEqual(detail.done, .init(moved: 0, failed: 0, size: 0, permanent: false))
    }

    func testListsAreCappedButCounted() {
        let limit = RunLogDetail.listLimit
        let lines = (0..<(limit + 5)).map { line("error", #""path": "/p\#($0)", "message": "m""#) }
            + (0..<(limit + 2)).map { line("trashed", #""path": "/t\#($0)", "size": 1"#) }
        let detail = RunLogDetail.parse(lines: lines)
        XCTAssertEqual(detail.errors.count, limit)
        XCTAssertEqual(detail.errorsTotal, limit + 5)
        XCTAssertEqual(detail.errors.last?.path, "/p\(limit - 1)")
        XCTAssertEqual(detail.removed.count, limit)
        XCTAssertEqual(detail.removedTotal, limit + 2)
    }

    func testEmptyLogIsUnknown() {
        XCTAssertEqual(RunLogDetail.parse(lines: [String]()).kindLabel, "不明")
    }

    // MARK: - 画面に出す節と行

    /// 実機で崩れたログ（消去・対象外・読めなかった場所の 3 節）。各節の行が自分の内容を持ち、
    /// 行の id が節をまたいで重複しないこと
    func testSectionsRowsAreCorrectAndIdsUnique() {
        let detail = RunLogDetail.parse(lines: [
            line("unreadable", #""path": "/d/logdemo/locked", "message": "アクセスが許可されていません""#),
            line("scan", #""categories": ["macfiles"], "count": 1, "total_size": 0"#),
            line("skipped", #""path": "/d/logdemo/nope/.DS_Store", "message": "現在は削除対象として検出されないため、処理しませんでした""#),
            line("deleted", #""method": "unlink", "path": "/d/logdemo/a/.DS_Store", "size": 0"#),
            line("done", #""moved": 1, "failed": 1, "size": 0, "permanent": true"#),
        ])
        let sections = detail.sections
        XCTAssertEqual(sections.map(\.title), ["消去した項目", "対象外にした項目", "読めなかった場所"])
        XCTAssertEqual(sections.map(\.total), [1, 1, 1])
        XCTAssertEqual(sections[0].rows, [.init(id: "removed-0", path: "/d/logdemo/a/.DS_Store", message: nil, size: 0)])
        XCTAssertEqual(sections[1].rows, [.init(id: "skipped-0", path: "/d/logdemo/nope/.DS_Store",
                                                message: "現在は削除対象として検出されないため、処理しませんでした", size: nil)])
        XCTAssertEqual(sections[2].rows, [.init(id: "unreadable-0", path: "/d/logdemo/locked",
                                                message: "アクセスが許可されていません", size: nil)])
        let ids = sections.flatMap { $0.rows.map(\.id) }
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertEqual(Set(sections.map(\.id)).count, sections.count)
    }

    /// 同じパスが複数の節や同じ節に重複して現れても、id は一意で行はそれぞれ残る
    func testSectionsDuplicatePathsKeepUniqueIds() {
        let detail = RunLogDetail.parse(lines: [
            line("error", #""path": "/same", "message": "e1""#),
            line("error", #""path": "/same", "message": "e2""#),
            line("skipped", #""path": "/same", "message": "s""#),
            line("skipped", #""message": "パスのない理由""#),
            line("trashed", #""path": "/same", "size": 3"#),
        ])
        let sections = detail.sections
        XCTAssertEqual(sections.map(\.kind), [.removed, .errors, .skipped])
        XCTAssertEqual(sections[0].title, "ゴミ箱へ移動した項目")
        XCTAssertEqual(sections[1].rows.map(\.message), ["e1", "e2"])
        XCTAssertEqual(sections[2].rows.map(\.path), ["/same", nil])
        let ids = sections.flatMap { $0.rows.map(\.id) }
        XCTAssertEqual(ids.count, 5)
        XCTAssertEqual(Set(ids).count, ids.count)
    }

    func testSectionsHiddenCountAndEmpty() {
        XCTAssertEqual(RunLogDetail.parse(lines: [String]()).sections, [])
        let limit = RunLogDetail.listLimit
        let detail = RunLogDetail.parse(lines:
            (0..<(limit + 3)).map { line("skipped", #""path": "/p\#($0)", "message": "m""#) }
            + [line("unreadable_more", #""count": 2"#)])
        XCTAssertEqual(detail.sections.map(\.kind), [.skipped, .unreadable])
        XCTAssertEqual(detail.sections[0].rows.count, limit)
        XCTAssertEqual(detail.sections[0].hiddenCount, 3)
        XCTAssertEqual(detail.sections[0].countOnlyCount, 0)
        XCTAssertEqual(detail.sections[0].total, limit + 3)
        // 件数だけ記録された読めなかった場所も節として示す（ファイルにも場所は無いので hidden ではない）
        XCTAssertEqual(detail.sections[1].rows, [])
        XCTAssertEqual(detail.sections[1].hiddenCount, 0)
        XCTAssertEqual(detail.sections[1].countOnlyCount, 2)
        XCTAssertEqual(detail.sections[1].total, 2)
    }

    /// 読めなかった場所の行と unreadable_more が両方あると、行は画面に出し、
    /// unreadable_more の分は「件数だけ」として hidden と分ける
    func testSectionsUnreadableLinesAndCountOnly() {
        let detail = RunLogDetail.parse(lines:
            (0..<3).map { line("unreadable", #""path": "/u\#($0)", "message": "m""#) }
            + [line("unreadable_more", #""count": 5"#)])
        let sections = detail.sections
        XCTAssertEqual(sections.map(\.kind), [.unreadable])
        XCTAssertEqual(sections[0].rows.count, 3)
        XCTAssertEqual(sections[0].hiddenCount, 0)
        XCTAssertEqual(sections[0].countOnlyCount, 5)
        XCTAssertEqual(sections[0].total, 8)
    }

    /// unreadable_more だけのとき、節は行を持たず件数だけの分だけを示す
    func testSectionsUnreadableCountOnlyWithoutLines() {
        let sections = RunLogDetail.parse(lines: [line("unreadable_more", #""count": 7"#)]).sections
        XCTAssertEqual(sections.map(\.kind), [.unreadable])
        XCTAssertEqual(sections[0].rows, [])
        XCTAssertEqual(sections[0].hiddenCount, 0)
        XCTAssertEqual(sections[0].countOnlyCount, 7)
        XCTAssertEqual(sections[0].total, 7)
    }

    // MARK: - ファイルを行ごとに読む

    func testFileLinesSplitsAcrossChunks() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("runlog-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("一行目\r\n\n二行目は少し長い\n最後".utf8).write(to: url)
        // 小さな単位で読み、行や文字が単位の境目をまたいでも正しく区切れることを確かめる
        XCTAssertEqual(Array(FileLines(url: url, chunkSize: 3)), ["一行目", "", "二行目は少し長い", "最後"])
        XCTAssertEqual(Array(FileLines(url: url)), ["一行目", "", "二行目は少し長い", "最後"])
    }

    func testFileLinesOfMissingFileIsEmpty() {
        XCTAssertEqual(Array(FileLines(url: URL(fileURLWithPath: "/nonexistent/x.jsonl"))), [])
    }

    // MARK: - 一覧

    func testDecodeList() throws {
        let json = #"""
        {"dir": "/Users/me/Library/Logs/MacCleaner",
         "files": [{"name": "20261212_133535_clean_1.jsonl", "path": "/L/20261212_133535_clean_1.jsonl",
                    "command": "clean", "time": "2026-12-12T13:35:35", "size": 1234},
                   {"name": "20261212_090000_scan_2.jsonl", "path": "/L/20261212_090000_scan_2.jsonl",
                    "command": "scan", "time": "2026-12-12T09:00:00", "size": 99}]}
        """#
        let list = try JSONDecoder().decode(RunLogList.self, from: Data(json.utf8))
        XCTAssertEqual(list.dir, "/Users/me/Library/Logs/MacCleaner")
        XCTAssertEqual(list.files.map(\.id), ["/L/20261212_133535_clean_1.jsonl", "/L/20261212_090000_scan_2.jsonl"])
        XCTAssertEqual(list.files.map(\.label), ["削除", "スキャン"])
        XCTAssertEqual(list.files[0].size, 1234)
    }

    func testDisplayTime() {
        XCTAssertEqual(RunLogFile.displayTime("2026-12-12T13:35:35"), "2026/12/12 13:35")
        XCTAssertEqual(RunLogFile.displayTime("2026-01-02T03:04:05"), "2026/01/02 03:04")
        XCTAssertEqual(RunLogFile.displayTime("不明"), "不明")
    }

    // MARK: - 読めなかった場所の知らせ

    private let home = "/Users/me"
    // 期待値は定数を参照せず文面そのものを書く（文面の変更をテストで検知するため）
    private let footer = "macOS の許可がない場所は読めません。外付けディスクなどは、システム設定の「プライバシーとセキュリティ」>"
        + "「ファイルとフォルダ」で MacCleaner に許可してから、もう一度スキャンしてください。"
        + "~/Library/Cookies のように macOS が保護している場所は、「フルディスクアクセス」を許可しない限り読めません"
        + "（許可しなくても、ほかの場所のスキャンには影響しません）。"

    // MARK: - 読めなかった場所を alert で知らせるか

    private func unreadable(_ paths: String...) -> [Unreadable] {
        paths.map { Unreadable(path: $0, message: "Operation not permitted") }
    }

    func testNeedsAlertWhenTargetItselfIsUnreadable() {
        XCTAssertTrue(UnreadableReport.needsAlert(unreadable("/Volumes/USB"), targets: ["/Volumes/USB"]))
    }

    func testNeedsAlertWhenUnderTarget() {
        XCTAssertTrue(UnreadableReport.needsAlert(unreadable("/Users/me/Library/Cookies", "/Volumes/USB/a/b"),
                                                  targets: ["/Volumes/USB"]))
    }

    func testNoAlertForUnrelatedProtectedFolder() {
        // ~/Library/Cookies 相当（探す場所の外）しか無ければ alert は出さない
        XCTAssertFalse(UnreadableReport.needsAlert(unreadable("/Users/me/Library/Cookies"),
                                                   targets: ["/Volumes/USB", "/Users/me/Desktop"]))
    }

    func testNoAlertForPrefixOnlyMatch() {
        // /Volumes/USB は /Volumes/USB2 の中身に一致しない
        XCTAssertFalse(UnreadableReport.needsAlert(unreadable("/Volumes/USB2", "/Volumes/USB2/x"),
                                                   targets: ["/Volumes/USB"]))
    }

    func testNoAlertWithoutTargets() {
        XCTAssertFalse(UnreadableReport.needsAlert(unreadable("/Volumes/USB/x"), targets: []))
        XCTAssertFalse(UnreadableReport.needsAlert(unreadable("/Volumes/USB/x"), targets: [""]))
        XCTAssertFalse(UnreadableReport.needsAlert([], targets: ["/Volumes/USB"]))
    }

    func testNeedsAlertWithTrailingSlashTarget() {
        XCTAssertTrue(UnreadableReport.needsAlert(unreadable("/Volumes/USB"), targets: ["/Volumes/USB/"]))
        XCTAssertTrue(UnreadableReport.needsAlert(unreadable("/Volumes/USB/x"), targets: ["/Volumes/USB/"]))
        XCTAssertFalse(UnreadableReport.needsAlert(unreadable("/Volumes/USB2/x"), targets: ["/Volumes/USB/"]))
    }

    func testNeedsAlertWhenCountedInTargetsBeyondRetainedList() {
        // CLI は一覧を最大 200 件しか返さない。探す場所の失敗が 201 件目以降にしか無くても、
        // CLI が数えた件数が 1 以上なら alert を出す
        XCTAssertTrue(UnreadableReport.needsAlert(unreadable("/Users/me/Library/Cookies"),
                                                  targets: ["/Volumes/USB"], countedInTargets: 1))
    }

    func testNoAlertWhenCountedInTargetsIsZero() {
        // 全件を数えているのは CLI だけなので、一覧に該当があっても CLI の数（0）を優先する
        XCTAssertFalse(UnreadableReport.needsAlert(unreadable("/Volumes/USB/x"),
                                                   targets: ["/Volumes/USB"], countedInTargets: 0))
    }

    func testCountedInTargetsNilFallsBackToRetainedList() {
        // 古い CLI（unreadable_in_targets を返さない）では、今までどおり一覧と targets で判定する
        XCTAssertTrue(UnreadableReport.needsAlert(unreadable("/Volumes/USB/x"),
                                                  targets: ["/Volumes/USB"], countedInTargets: nil))
        XCTAssertFalse(UnreadableReport.needsAlert(unreadable("/Users/me/Library/Cookies"),
                                                   targets: ["/Volumes/USB"], countedInTargets: nil))
    }

    func testUnreadableMessageNoneIsNil() {
        XCTAssertNil(UnreadableReport.message([], total: 0, home: home))
    }

    func testUnreadableMessageUpToTen() {
        let items = [Unreadable(path: "/Users/me/Library/Mail", message: "Operation not permitted"),
                     Unreadable(path: "/Volumes/NAS/x", message: "Permission denied")]
        XCTAssertEqual(UnreadableReport.message(items, total: 2, home: home),
                       "次の場所は読めなかったため、探していません:\n"
                       + "~/Library/Mail（Operation not permitted）\n"
                       + "/Volumes/NAS/x（Permission denied）\n\n" + footer)
    }

    func testUnreadableMessageMoreThanTen() {
        // CLI が返したのは 12 件、総数は 15 件。先頭 10 件を並べ、残りは件数で示す
        let items = (1...12).map { Unreadable(path: "/p\($0)", message: "m") }
        let message = UnreadableReport.message(items, total: 15, home: home) ?? ""
        let lines = message.components(separatedBy: "\n")
        XCTAssertEqual(lines[1], "/p1（m）")
        XCTAssertEqual(lines[10], "/p10（m）")
        XCTAssertEqual(lines[11], "ほか 5 件")
        XCTAssertFalse(message.contains("/p11"))
        XCTAssertTrue(message.hasSuffix("\n\n" + footer))
    }
}
