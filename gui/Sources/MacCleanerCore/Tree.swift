import Foundation

/// 削除したときの影響の区分。値が大きいほど注意が必要で、フォルダは配下の最大値を表示する。
public enum Risk: Int, Comparable, CaseIterable, Sendable {
    case safe = 0  // 消しても問題ない
    case unknown = 1  // 判断できない
    case caution = 2  // 悪影響が想定される

    /// 検出本体（Python）が返す文字列から作る。知らない値は「判断できない」にする。
    public init(code: String?) {
        switch code {
        case "safe": self = .safe
        case "caution": self = .caution
        default: self = .unknown
        }
    }

    public var label: String {
        switch self {
        case .safe: return "問題なし"
        case .unknown: return "判断できない"
        case .caution: return "悪影響の可能性"
        }
    }

    public static func < (lhs: Risk, rhs: Risk) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// 検出された 1 項目（ファイル、またはキャッシュなどのディレクトリ 1 つ）。
public struct Row: Identifiable, Sendable {
    public let id: String  // 絶対パス
    public let category: String
    public let name: String
    public let kind: String
    public let date: Date
    public let size: Int
    public let reason: String
    public let risk: Risk
    public let riskNote: String  // その区分にした理由

    public init(id: String, category: String, kind: String, date: Date, size: Int, reason: String,
                risk: Risk = .unknown, riskNote: String = "") {
        self.risk = risk
        self.riskNote = riskNote
        self.id = id
        self.category = category
        self.name = (id as NSString).lastPathComponent
        self.kind = kind
        self.date = date
        self.size = size
        self.reason = reason
    }
}

/// 一覧の 1 行。フォルダ（row が nil）か、検出項目（row あり）のどちらか。
public struct Node: Identifiable, Sendable {
    /// 一覧の中で一意な識別子。アプリ別表示では同じフォルダが複数のグループに現れるため、
    /// グループの識別子を前に付ける（パスそのものは path を使う）
    public let id: String
    public let path: String  // 絶対パス。グループの行では空文字
    public let name: String
    public let row: Row?
    public let children: [Node]?  // 検出項目では nil
    public let count: Int  // 配下の検出項目の数（項目自身は 1）
    public let size: Int  // 配下の合計サイズ
    public let date: Date  // 配下で最も新しい更新日
    public let leafIDs: [String]  // 配下の検出項目のパス
    public let risk: Risk  // 配下で最も注意が必要な区分
    /// アプリ別表示のグループ行でだけ設定する。アイコンに使うアプリのパス（なければ空文字）
    public var groupIcon: String? = nil

    /// アプリ・機能でまとめたグループの行か（id はパスではない）
    public var isGroup: Bool { groupIcon != nil }

    public var isFolder: Bool { row == nil }
    public var kind: String { row?.kind ?? (isGroup ? "アプリ・機能" : "フォルダ") }
    public var reason: String { row?.reason ?? "\(count) 件" }
}

public enum CheckState: Equatable, Sendable {
    case none, mixed, all
}

public enum Tree {
    /// パスの階層をそのまま持つ作業用の木。
    private final class Trie {
        let path: String
        var row: Row?
        var children: [Trie] = []
        var index: [String: Trie] = [:]

        init(path: String) { self.path = path }

        func child(_ component: String) -> Trie {
            if let found = index[component] { return found }
            let made = Trie(path: (path as NSString).appendingPathComponent(component))
            index[component] = made
            children.append(made)
            return made
        }
    }

    /// 検出項目をフォルダの階層にまとめる。
    ///
    /// 子が「フォルダ 1 つだけ」の中間フォルダは下の階層とつなげて 1 行にする
    /// （例: `com.example/2026/12`）。最上位には検出場所ごとのフォルダが並び、
    /// 名前はホームを `~` に置き換えたパスになる。
    /// idPrefix は行の識別子の前に付ける文字列（アプリ別表示でグループごとに変える）。
    public static func build(_ rows: [Row], home: String = NSHomeDirectory(),
                             idPrefix: String = "") -> [Node] {
        let root = Trie(path: "/")
        for row in rows {
            var node = root
            // 先頭の "/" を除いた各要素をたどる
            for component in (row.id as NSString).pathComponents.dropFirst() {
                node = node.child(component)
            }
            node.row = row
        }
        guard !root.children.isEmpty else { return [] }

        let top = compact(root)
        // 検出場所が 1 か所ならそのフォルダを、複数ならそれぞれを最上位に並べる
        let tops = (top.row == nil && top.path == "/") ? top.children.map(compact) : [top]
        return tops.map { make($0, name: abbreviate($0.path, home: home), idPrefix: idPrefix) }
    }

    /// 子がフォルダ 1 つだけの間、下の階層へ進む。
    private static func compact(_ trie: Trie) -> Trie {
        var current = trie
        while current.row == nil, current.children.count == 1, current.children[0].row == nil {
            current = current.children[0]
        }
        return current
    }

    private static func make(_ trie: Trie, name: String, idPrefix: String) -> Node {
        if let row = trie.row {
            return Node(id: idPrefix + trie.path, path: trie.path, name: name, row: row, children: nil,
                        count: 1, size: row.size, date: row.date, leafIDs: [row.id],
                        risk: row.risk)
        }
        let children = trie.children.map { child -> Node in
            let target = compact(child)
            // つなげた階層は、親から見た相対パスを名前にする
            return make(target, name: relative(target.path, to: trie.path), idPrefix: idPrefix)
        }
        return Node(
            id: idPrefix + trie.path, path: trie.path, name: name, row: nil, children: children,
            count: children.reduce(0) { $0 + $1.count },
            size: children.reduce(0) { $0 + $1.size },
            date: children.map(\.date).max() ?? .distantPast,
            leafIDs: children.flatMap(\.leafIDs),
            risk: children.map(\.risk).max() ?? .unknown
        )
    }

    private static func relative(_ path: String, to parent: String) -> String {
        let prefix = parent.hasSuffix("/") ? parent : parent + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
    }

    private static func abbreviate(_ path: String, home: String) -> String {
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    /// 各階層の中で並べ替える（フォルダと項目は同じ基準で混ぜて並べる）。
    public static func sorted(_ nodes: [Node], using comparators: [KeyPathComparator<Node>]) -> [Node] {
        nodes.sorted(using: comparators).map { node in
            guard let children = node.children else { return node }
            return Node(id: node.id, path: node.path, name: node.name, row: node.row,
                        children: sorted(children, using: comparators),
                        count: node.count, size: node.size, date: node.date, leafIDs: node.leafIDs,
                        risk: node.risk, groupIcon: node.groupIcon)
        }
    }

    /// フォルダも含め、識別子から行を引けるようにする。
    public static func index(_ nodes: [Node]) -> [String: Node] {
        var result: [String: Node] = [:]
        func visit(_ node: Node) {
            result[node.id] = node
            node.children?.forEach(visit)
        }
        nodes.forEach(visit)
        return result
    }

    /// 行のチェック状態。フォルダは配下の項目から決まる。
    public static func checkState(_ node: Node, checked: Set<String>) -> CheckState {
        let hit = node.leafIDs.reduce(0) { checked.contains($1) ? $0 + 1 : $0 }
        if hit == 0 { return .none }
        return hit == node.leafIDs.count ? .all : .mixed
    }
}

/// 検出項目を、所有しているアプリ・機能でまとめる。
public enum Owner {
    /// 所有者を特定できない項目をまとめるグループの名前
    public static let unknown = "分類なし"

    /// 所有者の表示名と、分かる場合はアプリのパス。
    public struct Resolved: Sendable {
        public let name: String
        public let appPath: String?

        public init(name: String, appPath: String?) {
            self.name = name
            self.appPath = appPath
        }
    }

    /// パスから所有者の手がかり（バンドル ID やフォルダ名）を取り出す。分からなければ nil。
    ///
    /// - ログ・キャッシュ: `~/Library/Logs` / `~/Library/Caches` 直下のフォルダ名
    /// - 設定: ファイル名から `.plist` / `.savedState` を除いたバンドル ID
    ///   （`ByHost` の設定は、末尾に付く Mac の識別子も除く）
    /// - 自動起動の設定: ファイル名から `.plist` を除いた名前
    /// - 残りデータ: `Application Support` などの直下の名前
    /// - 一時ファイルと、上記フォルダ直下に置かれたファイルは手がかりがないため nil
    public static func key(path: String, category: String, home: String = NSHomeDirectory()) -> String? {
        func firstComponent(under base: String) -> String? {
            let prefix = home + "/Library/" + base + "/"
            guard path.hasPrefix(prefix) else { return nil }
            let parts = path.dropFirst(prefix.count).split(separator: "/")
            return parts.first.map(String.init)
        }
        switch category {
        case "logs":
            // Logs 直下のファイルは所有者が分からない（parts が 1 つだけ）
            let prefix = home + "/Library/Logs/"
            guard path.hasPrefix(prefix), path.dropFirst(prefix.count).contains("/") else { return nil }
            return firstComponent(under: "Logs")
        case "caches":
            return firstComponent(under: "Caches")
        case "orphans", "launchagents":
            let name = (path as NSString).lastPathComponent
            for suffix in [".plist", ".savedState"] where name.hasSuffix(suffix) {
                let stem = String(name.dropLast(suffix.count))
                let inByHost = ((path as NSString).deletingLastPathComponent as NSString)
                    .lastPathComponent == "ByHost"
                return inByHost ? droppingHostSuffix(stem) : stem
            }
            return nil
        case "leftovers":
            let name = (path as NSString).lastPathComponent
            let suffix = ".binarycookies"
            return name.hasSuffix(suffix) ? String(name.dropLast(suffix.count)) : name
        case "macfiles":
            // .DS_Store は Finder が作るので Finder にまとめる。それ以外（._ で始まるファイル）は種類の名前でまとめる
            return (path as NSString).lastPathComponent == ".DS_Store"
                ? "com.apple.finder" : "付加情報の控え（._ ファイル）"
        default:
            return nil
        }
    }

    /// `com.example.app.<Mac の識別子>` から識別子（UUID か 12 桁の 16 進数）を除く。
    static func droppingHostSuffix(_ stem: String) -> String {
        guard let dot = stem.lastIndex(of: ".") else { return stem }
        let tail = stem[stem.index(after: dot)...]
        let hex = tail.allSatisfy { $0.isHexDigit || $0 == "-" }
        let isUUID = tail.count == 36 && tail.filter({ $0 == "-" }).count == 4
        let isHostID = tail.count == 12 && !tail.contains("-")
        return hex && (isUUID || isHostID) ? String(stem[..<dot]) : stem
    }

    /// フォルダ名がアプリ名そのものの場合に、その名前の `.app` を探す。
    ///
    /// roots の直下と、その 1 つ下のフォルダ（`/Applications/Utilities` など）を調べ、
    /// ちょうど 1 つだけ見つかったときにそのパス（リンクをたどった実体）を返す。見つからない場合と、
    /// 同名のアプリが複数あって決められない場合は nil（別アプリの項目を混ぜないため）。
    /// 同じ実体を指すリンクは 1 つとして数える。
    public static func appPath(named name: String, roots: [String]) -> String? {
        guard !name.isEmpty, !name.contains("/") else { return nil }
        let fm = FileManager.default
        var found: Set<String> = []
        for root in roots {
            var directories = [root]
            for entry in (try? fm.contentsOfDirectory(atPath: root)) ?? [] where !entry.hasSuffix(".app") {
                var isDirectory: ObjCBool = false
                let path = (root as NSString).appendingPathComponent(entry)
                if fm.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
                    directories.append(path)
                }
            }
            for directory in directories {
                let app = (directory as NSString).appendingPathComponent(name + ".app")
                if fm.fileExists(atPath: app) {
                    found.insert(URL(fileURLWithPath: app).resolvingSymlinksInPath().path)
                }
            }
        }
        return found.count == 1 ? found.first : nil
    }

    /// バンドル ID らしい手がかりから、アプリを探すときに試す候補を長い順に返す。
    /// 例: `com.example.app.helper` → [`com.example.app.helper`, `com.example.app`]
    /// （ヘルパーや拡張を本体のアプリにまとめるため。2 要素以下はベンダー名なので試さない）
    public static func bundleIDCandidates(_ key: String) -> [String] {
        var parts = key.split(separator: ".").map(String.init)
        guard parts.count >= 3, !key.contains(" ") else { return [] }
        var result: [String] = []
        while parts.count >= 3 {
            result.append(parts.joined(separator: "."))
            parts.removeLast()
        }
        return result
    }

    /// 所有者ごとのグループを最上位に置き、その下にフォルダ階層を並べる。
    /// resolve は手がかり（key の戻り値）を表示名とアプリのパスに変える。
    public static func build(_ rows: [Row], home: String = NSHomeDirectory(),
                             resolve: (String) -> Resolved) -> [Node] {
        var order: [String] = []  // グループの識別子（アプリのパス、なければ表示名）を出現順に
        var groups: [String: (resolved: Resolved, rows: [Row])] = [:]
        var cache: [String: Resolved] = [:]
        for row in rows {
            let resolved: Resolved
            if let key = key(path: row.id, category: row.category, home: home) {
                if let hit = cache[key] {
                    resolved = hit
                } else {
                    resolved = resolve(key)
                    cache[key] = resolved
                }
            } else {
                resolved = Resolved(name: unknown, appPath: nil)
            }
            let identifier = resolved.appPath ?? resolved.name
            if groups[identifier] == nil {
                order.append(identifier)
                groups[identifier] = (resolved, [])
            }
            groups[identifier]!.rows.append(row)
        }
        return order.map { identifier in
            let group = groups[identifier]!
            let groupID = "group:" + identifier
            // 配下の行の識別子にグループを含め、別のグループの同じフォルダと区別する
            let children = Tree.build(group.rows, home: home, idPrefix: groupID + "|")
            return Node(
                id: groupID, path: "", name: group.resolved.name, row: nil, children: children,
                count: children.reduce(0) { $0 + $1.count },
                size: children.reduce(0) { $0 + $1.size },
                date: children.map(\.date).max() ?? .distantPast,
                leafIDs: children.flatMap(\.leafIDs),
                risk: children.map(\.risk).max() ?? .unknown,
                groupIcon: group.resolved.appPath ?? ""
            )
        }
    }
}
