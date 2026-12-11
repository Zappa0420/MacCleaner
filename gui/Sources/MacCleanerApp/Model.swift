import AppKit
import Foundation

/// 一覧の 1 行。種類の名前など表示用の値は読み込み時に求めておく（並べ替えに使うため）。
struct Row: Identifiable {
    let id: String  // 絶対パス
    let category: String
    let url: URL
    let name: String
    let folder: String
    let kind: String
    let date: Date
    let size: Int
    let reason: String

    init(_ item: Backend.ScanItem) {
        id = item.path
        category = item.category
        url = URL(fileURLWithPath: item.path)
        name = url.lastPathComponent
        folder = (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
        let values = try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey])
        kind = values?.localizedTypeDescription ?? "不明"
        date = Date(timeIntervalSince1970: item.mtime)
        size = item.size
        reason = item.reason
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
    ]
    /// 設定ファイルは誤って消したときの影響が大きいので、初期状態ではチェックを付けない
    static let uncheckedByDefault: Set<String> = ["orphans"]
}

@MainActor
final class Model: ObservableObject {
    @Published private(set) var rows: [Row] = []
    @Published private(set) var visible: [Row] = []
    @Published var checked: Set<String> = []
    @Published var category: String = Category.all.id { didSet { refresh() } }
    @Published var search: String = "" { didSet { refresh() } }
    @Published var sortOrder: [KeyPathComparator<Row>] = [KeyPathComparator(\Row.size, order: .reverse)] {
        didSet { refresh() }
    }
    @Published private(set) var busy: String?  // 進行中の作業の説明。nil なら待機中
    @Published var alert: String?

    func stats(_ categoryID: String) -> (count: Int, size: Int) {
        let group = categoryID.isEmpty ? rows : rows.filter { $0.category == categoryID }
        return (group.count, group.reduce(0) { $0 + $1.size })
    }

    var checkedSize: Int {
        rows.reduce(0) { checked.contains($1.id) ? $0 + $1.size : $0 }
    }

    /// 絞り込みと並べ替えを反映する。件数が多いので描画のたびではなく、条件が変わったときだけ行う。
    private func refresh() {
        var result = category.isEmpty ? rows : rows.filter { $0.category == category }
        if !search.isEmpty {
            result = result.filter { $0.id.localizedCaseInsensitiveContains(search) }
        }
        visible = result.sorted(using: sortOrder)
    }

    func setChecked(_ ids: some Sequence<String>, _ on: Bool) {
        if on { checked.formUnion(ids) } else { checked.subtract(ids) }
    }

    func scan() {
        guard busy == nil else { return }
        busy = "スキャン中…"
        Task {
            do {
                let loaded = try await Task.detached(priority: .userInitiated) {
                    try Backend.scan().map(Row.init)
                }.value
                rows = loaded
                checked = Set(loaded.filter { !Category.uncheckedByDefault.contains($0.category) }.map(\.id))
                refresh()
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
