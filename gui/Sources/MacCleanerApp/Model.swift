import AppKit
import Foundation
import MacCleanerCore

extension Row {
    /// 種類の名前など表示用の値は読み込み時に求めておく（並べ替えに使うため）。
    init(_ item: Backend.ScanItem) {
        let url = URL(fileURLWithPath: item.path)
        let values = try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey])
        self.init(
            id: item.path,
            category: item.category,
            kind: values?.localizedTypeDescription ?? "不明",
            date: Date(timeIntervalSince1970: item.mtime),
            size: item.size,
            reason: item.reason,
            risk: Risk(code: item.risk),
            riskNote: item.riskNote ?? ""
        )
    }
}

struct Category: Identifiable, Hashable {
    let id: String
    let label: String
    let symbol: String

    static let all = Category(id: "", label: "すべて", symbol: "tray.full")
    static let list: [Category] = [
        Category(id: "logs", label: "ログファイル", symbol: "doc.text"),
        Category(id: "temp", label: "一時ファイル", symbol: "clock.arrow.circlepath"),
        Category(id: "caches", label: "キャッシュ", symbol: "internaldrive"),
        Category(id: "orphans", label: "参照されない設定", symbol: "gearshape"),
        Category(id: "launchagents", label: "機能しない自動起動", symbol: "bolt.slash"),
        Category(id: "leftovers", label: "アプリの残りデータ", symbol: "shippingbox"),
    ]
}

/// 一覧のまとめ方
enum Grouping: String, CaseIterable, Identifiable {
    case owner = "アプリ・機能別"
    case folder = "フォルダ別"

    var id: String { rawValue }
}

/// 手がかり（バンドル ID やフォルダ名）から、インストール済みのアプリを探す。
/// 見つからなければ手がかりをそのまま名前にする。
private func resolveOwner(_ key: String) -> Owner.Resolved {
    func resolved(_ url: URL) -> Owner.Resolved {
        Owner.Resolved(name: FileManager.default.displayName(atPath: url.path), appPath: url.path)
    }
    for candidate in Owner.bundleIDCandidates(key) {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: candidate) {
            return resolved(url)
        }
    }
    // フォルダ名がアプリ名そのもの（例: ログは「Google Chrome」、キャッシュは「com.google.Chrome」）
    // の場合も同じアプリにまとめる。名前がちょうど一致する .app があるときだけ採用する
    if !key.contains("/") {
        for directory in ["/Applications", NSHomeDirectory() + "/Applications"] {
            let url = URL(fileURLWithPath: directory).appendingPathComponent(key + ".app")
            if FileManager.default.fileExists(atPath: url.path) { return resolved(url) }
        }
    }
    return Owner.Resolved(name: key, appPath: nil)
}

@MainActor
final class Model: ObservableObject {
    /// 最上位のフォルダを最初から開いておく上限。これより多いと一覧が項目で埋まるため閉じておく
    private static let autoExpandLimit = 200

    @Published private(set) var rows: [Row] = []
    /// 絞り込みと並べ替えを反映した、フォルダ階層の一覧
    @Published private(set) var nodes: [Node] = []
    @Published var checked: Set<String> = []
    /// 利用者が開いた行の識別子。検索中はこれに関係なくすべて開いて表示する
    @Published private var expanded: Set<String> = []
    @Published var grouping: Grouping = .owner {
        didSet {
            refresh()
            resetExpansion()
        }
    }
    @Published var category: String = Category.all.id { didSet { refresh() } }
    @Published var search: String = "" { didSet { refresh() } }
    @Published var sortOrder: [KeyPathComparator<Node>] = [KeyPathComparator(\Node.size, order: .reverse)] {
        didSet { refresh() }
    }
    @Published private(set) var busy: String?  // 進行中の作業の説明。nil なら待機中
    @Published var alert: String?

    private var nodeIndex: [String: Node] = [:]

    func stats(_ categoryID: String) -> (count: Int, size: Int) {
        let group = categoryID.isEmpty ? rows : rows.filter { $0.category == categoryID }
        return (group.count, group.reduce(0) { $0 + $1.size })
    }

    /// チェックした項目のうち、「問題なし」以外の件数（確認ダイアログで知らせる）
    var checkedRiskyCount: Int {
        rows.reduce(0) { checked.contains($1.id) && $1.risk != .safe ? $0 + 1 : $0 }
    }

    var checkedSize: Int {
        rows.reduce(0) { checked.contains($1.id) ? $0 + $1.size : $0 }
    }

    /// 表示中（絞り込み後）の検出項目のパス
    var visibleLeafIDs: [String] { nodes.flatMap(\.leafIDs) }

    /// 絞り込みと並べ替えを反映する。件数が多いので描画のたびではなく、条件が変わったときだけ行う。
    private func refresh() {
        var result = category.isEmpty ? rows : rows.filter { $0.category == category }
        if !search.isEmpty {
            result = result.filter { $0.id.localizedCaseInsensitiveContains(search) }
        }
        let built: [Node]
        switch grouping {
        case .owner: built = Owner.build(result, resolve: resolveOwner)
        case .folder: built = Tree.build(result)
        }
        nodes = Tree.sorted(built, using: sortOrder)
        nodeIndex = Tree.index(nodes)
    }

    /// 開閉の初期状態。アプリ別は全体を見渡せるよう閉じておき、フォルダ別は最上位だけ開く。
    private func resetExpansion() {
        switch grouping {
        case .owner:
            expanded = []
        case .folder:
            expanded = Set(nodes.filter { ($0.children?.count ?? 0) <= Self.autoExpandLimit }.map(\.id))
        }
    }

    /// 検索中は、一致した項目が閉じた階層に隠れないよう、すべての階層を開いて見せる。
    /// 開閉の記録（expanded）は変えないので、検索をやめると元の状態に戻る。
    func isExpanded(_ id: String) -> Bool {
        !search.isEmpty || expanded.contains(id)
    }

    func setExpanded(_ id: String, _ open: Bool) {
        guard search.isEmpty else { return }  // 検索中の開閉は記録しない
        if open { expanded.insert(id) } else { expanded.remove(id) }
    }

    /// 行の識別子から、実在するパスを求める（グループの行は除く）。
    func paths(of nodeIDs: Set<String>) -> [String] {
        nodeIDs.compactMap { nodeIndex[$0]?.path }.filter { !$0.isEmpty }
    }

    func state(_ node: Node) -> CheckState {
        Tree.checkState(node, checked: checked)
    }

    /// 行のチェックを切り替える。フォルダは、すべて選択済みなら解除、それ以外は配下すべてを選択する。
    func toggle(_ node: Node) {
        setChecked(node.leafIDs, state(node) != .all)
    }

    func setChecked(_ ids: some Sequence<String>, _ on: Bool) {
        if on { checked.formUnion(ids) } else { checked.subtract(ids) }
    }

    /// 行（フォルダを含む）のパスから、配下の検出項目のパスを求める。
    func leafIDs(under nodeIDs: Set<String>) -> [String] {
        nodeIDs.flatMap { nodeIndex[$0]?.leafIDs ?? [] }
    }

    func scan() {
        guard busy == nil else { return }
        busy = "スキャン中…"
        Task {
            do {
                let loaded = try await Task.detached(priority: .userInitiated) {
                    try Backend.scan().map { Row($0) }
                }.value
                rows = loaded
                // 初期状態でチェックを付けるのは「問題なし」の項目だけ
                checked = Set(loaded.filter { $0.risk == .safe }.map(\.id))
                refresh()
                if expanded.isEmpty { resetExpansion() }
            } catch {
                alert = error.localizedDescription
            }
            busy = nil
        }
    }

    func moveCheckedToTrash() {
        guard busy == nil, !checked.isEmpty else { return }
        let paths = Array(checked)
        busy = "ゴミ箱へ移動中…"
        Task {
            var message: String
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try Backend.clean(paths: paths)
                }.value
                let size = ByteCountFormatter.string(fromByteCount: Int64(result.size), countStyle: .file)
                message = "\(result.moved) 件（\(size)）をゴミ箱へ移動しました。"
                if result.failed > 0 {
                    message += "\n\(result.failed) 件は移動できませんでした。"
                    if let first = result.errors.first { message += "\n例: \(first.message)" }
                }
                if let log = result.log { message += "\n\n実行ログ: \(log)" }
            } catch {
                message = error.localizedDescription
            }
            busy = nil
            alert = message
            scan()  // 移動後の状態を表示し直す
        }
    }
}
