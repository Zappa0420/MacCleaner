import XCTest

@testable import MacCleanerCore

final class TreeTests: XCTestCase {
    private let home = "/Users/me"

    private func row(_ path: String, size: Int = 10, day: Double = 1) -> Row {
        Row(id: path, category: "logs", kind: "書類", date: Date(timeIntervalSince1970: day * 86400),
            size: size, reason: "古い")
    }

    func testEmpty() {
        XCTAssertTrue(Tree.build([], home: home).isEmpty)
    }

    func testGroupsByFolderAndAggregates() {
        let nodes = Tree.build([
            row("/Users/me/Library/Logs/AppA/a.log", size: 100, day: 3),
            row("/Users/me/Library/Logs/AppA/b.log", size: 50, day: 5),
            row("/Users/me/Library/Logs/top.log", size: 1, day: 1),
        ], home: home)

        XCTAssertEqual(nodes.map(\.name), ["~/Library/Logs"])
        let logs = nodes[0]
        XCTAssertTrue(logs.isFolder)
        XCTAssertEqual(logs.count, 3)
        XCTAssertEqual(logs.size, 151)
        XCTAssertEqual(logs.date, Date(timeIntervalSince1970: 5 * 86400))
        XCTAssertEqual(logs.children?.map(\.name), ["AppA", "top.log"])

        let appA = logs.children![0]
        XCTAssertEqual(appA.id, "/Users/me/Library/Logs/AppA")
        XCTAssertEqual(appA.children?.map(\.name), ["a.log", "b.log"])
        XCTAssertEqual(appA.count, 2)
        XCTAssertEqual(appA.size, 150)
        XCTAssertEqual(appA.reason, "2 件")
        XCTAssertFalse(logs.children![1].isFolder)
    }

    func testCompactsSingleFolderChains() {
        let nodes = Tree.build([
            row("/Users/me/Library/Logs/app/2026/12/01/x.log"),
            row("/Users/me/Library/Logs/app/2026/12/02/y.log"),
            row("/Users/me/Library/Logs/other.log"),
        ], home: home)
        let app = nodes[0].children![0]
        XCTAssertEqual(app.name, "app/2026/12")
        XCTAssertEqual(app.id, "/Users/me/Library/Logs/app/2026/12")
        XCTAssertEqual(app.children?.map(\.name), ["01", "02"])
        XCTAssertEqual(app.children?[0].children?.map(\.name), ["x.log"])
    }

    func testMultipleRootsAndDirectoryItems() {
        // 一時ディレクトリの項目はそれ自体がディレクトリでも 1 項目として扱う
        let nodes = Tree.build([
            row("/Users/me/Library/Caches/com.example.old"),
            row("/Users/me/Library/Caches/com.example.older"),
            row("/private/var/folders/ab/T/stale"),
            row("/private/var/folders/ab/T/stale2"),
        ], home: home)
        XCTAssertEqual(nodes.map(\.name), ["~/Library/Caches", "/private/var/folders/ab/T"])
        XCTAssertEqual(nodes[1].leafIDs, ["/private/var/folders/ab/T/stale", "/private/var/folders/ab/T/stale2"])
        XCTAssertNil(nodes[0].children?[0].children)
    }

    func testSingleItemKeepsParentFolder() {
        let nodes = Tree.build([row("/Users/me/Library/Preferences/com.gone.app.plist")], home: home)
        XCTAssertEqual(nodes.map(\.name), ["~/Library/Preferences"])
        XCTAssertEqual(nodes[0].children?.map(\.name), ["com.gone.app.plist"])
    }

    func testSortAppliesWithinEachLevel() {
        let nodes = Tree.build([
            row("/Users/me/Library/Logs/small/a.log", size: 1),
            row("/Users/me/Library/Logs/small/b.log", size: 5),
            row("/Users/me/Library/Logs/big/c.log", size: 100),
            row("/Users/me/Library/Logs/big/d.log", size: 900),
        ], home: home)
        let sorted = Tree.sorted(nodes, using: [KeyPathComparator(\Node.size, order: .reverse)])
        XCTAssertEqual(sorted[0].children?.map(\.name), ["big", "small"])
        XCTAssertEqual(sorted[0].children?[0].children?.map(\.name), ["d.log", "c.log"])
        XCTAssertEqual(sorted[0].children?[1].children?.map(\.name), ["b.log", "a.log"])
    }

    func testCheckStateAndIndex() {
        let nodes = Tree.build([
            row("/Users/me/Library/Logs/AppA/a.log"),
            row("/Users/me/Library/Logs/AppA/b.log"),
            row("/Users/me/Library/Logs/top.log"),
        ], home: home)
        let index = Tree.index(nodes)
        let appA = index["/Users/me/Library/Logs/AppA"]!
        XCTAssertEqual(appA.path, appA.id)  // フォルダ別表示では識別子はパスそのもの
        XCTAssertEqual(Tree.checkState(appA, checked: []), .none)
        XCTAssertEqual(Tree.checkState(appA, checked: ["/Users/me/Library/Logs/AppA/a.log"]), .mixed)
        XCTAssertEqual(Tree.checkState(appA, checked: Set(appA.leafIDs)), .all)
        // 親は、別の枝が未チェックなら「一部」になる
        XCTAssertEqual(Tree.checkState(nodes[0], checked: Set(appA.leafIDs)), .mixed)
        XCTAssertEqual(index.count, 5)
    }

    // MARK: - アプリ・機能別

    func testOwnerKey() {
        func key(_ path: String, _ category: String) -> String? {
            Owner.key(path: path, category: category, home: home)
        }
        XCTAssertEqual(key("/Users/me/Library/Logs/Unreal Engine/Launcher/a.log", "logs"), "Unreal Engine")
        XCTAssertNil(key("/Users/me/Library/Logs/top.log", "logs"))
        XCTAssertEqual(key("/Users/me/Library/Caches/com.example.app", "caches"), "com.example.app")
        XCTAssertEqual(key("/Users/me/Library/Preferences/com.gone.app.plist", "orphans"), "com.gone.app")
        XCTAssertEqual(key("/Users/me/Library/Saved Application State/com.gone.app.savedState", "orphans"),
                       "com.gone.app")
        XCTAssertNil(key("/private/var/folders/ab/T/stale", "temp"))
        // 追加カテゴリ
        XCTAssertEqual(key("/Users/me/Library/LaunchAgents/com.gone.agent.plist", "launchagents"),
                       "com.gone.agent")
        XCTAssertEqual(
            key("/Users/me/Library/Preferences/ByHost/com.gone.app.0A1B2C3D-1111-2222-3333-0123456789AB.plist",
                "orphans"), "com.gone.app")
        XCTAssertEqual(key("/Users/me/Library/Preferences/ByHost/com.gone.app.a1b2c3d4e5f6.plist", "orphans"),
                       "com.gone.app")
        // ByHost の外では、末尾が 16 進数に見えても名前の一部として残す
        XCTAssertEqual(key("/Users/me/Library/Preferences/com.gone.app.a1b2c3d4e5f6.plist", "orphans"),
                       "com.gone.app.a1b2c3d4e5f6")
        XCTAssertEqual(key("/Users/me/Library/Application Support/com.gone.app", "leftovers"), "com.gone.app")
        XCTAssertEqual(key("/Users/me/Library/Cookies/com.gone.app.binarycookies", "leftovers"), "com.gone.app")
    }

    func testBundleIDCandidates() {
        XCTAssertEqual(Owner.bundleIDCandidates("com.example.app.helper"),
                       ["com.example.app.helper", "com.example.app"])
        XCTAssertEqual(Owner.bundleIDCandidates("Unreal Engine"), [])
        XCTAssertEqual(Owner.bundleIDCandidates("com.example"), [])
    }

    func testBuildByOwnerMergesAcrossCategories() {
        func item(_ path: String, _ category: String, size: Int) -> Row {
            Row(id: path, category: category, kind: "書類", date: Date(timeIntervalSince1970: 0),
                size: size, reason: "古い")
        }
        let rows = [
            item("/Users/me/Library/Logs/com.example.app/a.log", "logs", size: 1),
            item("/Users/me/Library/Caches/com.example.app.helper", "caches", size: 10),
            item("/Users/me/Library/Logs/Tool/b.log", "logs", size: 100),
            item("/private/var/folders/ab/T/stale", "temp", size: 1000),
        ]
        // バンドル ID はアプリに解決でき、それ以外は名前のまま、という想定の解決関数
        let nodes = Owner.build(rows, home: home) { key in
            key.hasPrefix("com.example.app")
                ? Owner.Resolved(name: "Example", appPath: "/Applications/Example.app")
                : Owner.Resolved(name: key, appPath: nil)
        }
        XCTAssertEqual(nodes.map(\.name), ["Example", "Tool", Owner.unknown])
        XCTAssertTrue(nodes.allSatisfy(\.isGroup))
        XCTAssertEqual(nodes[0].id, "group:/Applications/Example.app")
        XCTAssertEqual(nodes[0].groupIcon, "/Applications/Example.app")
        XCTAssertEqual(nodes[0].count, 2)
        XCTAssertEqual(nodes[0].size, 11)
        // グループの下は、その項目がある場所ごとのフォルダ階層
        // （共通の親である ~/Library にまとまり、その下に各場所が並ぶ）
        XCTAssertEqual(nodes[0].children?.map(\.name), ["~/Library"])
        XCTAssertEqual(nodes[0].children?[0].children?.map(\.name), ["Logs/com.example.app", "Caches"])
        XCTAssertEqual(nodes[2].leafIDs, ["/private/var/folders/ab/T/stale"])
        // 同じフォルダ（~/Library）が複数のグループに現れても、行の識別子は重ならない
        let index = Tree.index(nodes)
        let allNodeCount = { () -> Int in
            func count(_ node: Node) -> Int { 1 + (node.children ?? []).reduce(0) { $0 + count($1) } }
            return nodes.reduce(0) { $0 + count($1) }
        }()
        XCTAssertEqual(index.count, allNodeCount)
        let exampleLibrary = nodes[0].children![0]
        let toolLibrary = nodes[1].children![0]
        XCTAssertNotEqual(exampleLibrary.id, toolLibrary.id)
        XCTAssertEqual(exampleLibrary.path, "/Users/me/Library")
        // グループ内のフォルダから引けるのは、そのグループの項目だけ
        XCTAssertEqual(index[exampleLibrary.id]?.leafIDs.sorted(), [
            "/Users/me/Library/Caches/com.example.app.helper",
            "/Users/me/Library/Logs/com.example.app/a.log",
        ])
        XCTAssertEqual(nodes[0].path, "")
        // 並べ替えてもグループの情報が残る
        let sorted = Tree.sorted(nodes, using: [KeyPathComparator(\Node.size, order: .reverse)])
        XCTAssertEqual(sorted.map(\.name), [Owner.unknown, "Tool", "Example"])
        XCTAssertEqual(sorted[2].groupIcon, "/Applications/Example.app")
    }

    // MARK: - 影響の区分

    func testRiskFromCode() {
        XCTAssertEqual(Risk(code: "safe"), .safe)
        XCTAssertEqual(Risk(code: "caution"), .caution)
        XCTAssertEqual(Risk(code: "unknown"), .unknown)
        XCTAssertEqual(Risk(code: nil), .unknown)
        XCTAssertEqual(Risk(code: "something-new"), .unknown)
    }

    func testFolderShowsWorstRiskOfChildren() {
        func item(_ path: String, _ risk: Risk) -> Row {
            Row(id: path, category: "logs", kind: "書類", date: Date(timeIntervalSince1970: 0),
                size: 1, reason: "古い", risk: risk)
        }
        let nodes = Tree.build([
            item("/Users/me/Library/Logs/A/safe.log", .safe),
            item("/Users/me/Library/Logs/A/also-safe.log", .safe),
            item("/Users/me/Library/Logs/B/safe.log", .safe),
            item("/Users/me/Library/Logs/B/unknown.log", .unknown),
            item("/Users/me/Library/Logs/C/x/caution.plist", .caution),
        ], home: home)
        let byName = Dictionary(uniqueKeysWithValues: nodes[0].children!.map { ($0.name, $0.risk) })
        XCTAssertEqual(byName, ["A": .safe, "B": .unknown, "C/x": .caution])
        XCTAssertEqual(nodes[0].risk, .caution)
        // 並べ替えでは注意が必要なものを先頭にできる
        let sorted = Tree.sorted(nodes, using: [KeyPathComparator(\Node.risk, order: .reverse)])
        XCTAssertEqual(sorted[0].children?.map(\.name), ["C/x", "B", "A"])
    }

    // MARK: - アプリ名からの解決

    func testAppPathNamedFindsUniqueAppIncludingSubfolders() throws {
        let fm = FileManager.default
        // 戻り値はリンクをたどった実体のパスなので、比較する側も実体にそろえる
        let base = fm.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("maccleaner-test-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: base) }
        let system = base.appendingPathComponent("Applications").path
        let user = base.appendingPathComponent("UserApplications").path
        for app in ["\(system)/Top.app", "\(system)/Utilities/Nested.app", "\(system)/Dup.app",
                    "\(user)/Dup.app", "\(system)/Wrapper.app/Contents/Inner.app"] {
            try fm.createDirectory(atPath: app, withIntermediateDirectories: true)
        }
        let roots = [system, user]
        XCTAssertEqual(Owner.appPath(named: "Top", roots: roots), "\(system)/Top.app")
        XCTAssertEqual(Owner.appPath(named: "Nested", roots: roots), "\(system)/Utilities/Nested.app")
        XCTAssertNil(Owner.appPath(named: "Dup", roots: roots))  // 同名が複数あると決められない
        XCTAssertNil(Owner.appPath(named: "Missing", roots: roots))
        XCTAssertNil(Owner.appPath(named: "Inner", roots: roots))  // アプリの中身は探さない
        XCTAssertNil(Owner.appPath(named: "a/b", roots: roots))
        XCTAssertNil(Owner.appPath(named: "", roots: roots))

        // 同じ実体を指すリンクは 1 つとして数え、実体のパスを返す
        try fm.createSymbolicLink(atPath: "\(user)/Top.app", withDestinationPath: "\(system)/Top.app")
        XCTAssertEqual(Owner.appPath(named: "Top", roots: roots), "\(system)/Top.app")
        XCTAssertEqual(Owner.appPath(named: "Top", roots: [user]), "\(system)/Top.app")
        // 別の実体を指すリンクが混ざると決められない
        try fm.createDirectory(atPath: "\(base.path)/Elsewhere/Nested.app", withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: "\(user)/Nested.app",
                                  withDestinationPath: "\(base.path)/Elsewhere/Nested.app")
        XCTAssertNil(Owner.appPath(named: "Nested", roots: roots))
    }
}
