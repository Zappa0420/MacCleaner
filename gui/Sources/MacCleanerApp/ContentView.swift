import AppKit
import MacCleanerCore
import SwiftUI

private func formatSize(_ size: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
}

struct ContentView: View {
    @StateObject private var model = Model()
    @State private var highlighted: Set<String> = []  // 行の選択（チェックとは別）
    @State private var confirming = false

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            VStack(spacing: 0) {
                table
                Divider()
                footer
            }
        }
        .searchable(text: $model.search, prompt: "名前・場所で絞り込み")
        .toolbar {
            ToolbarItem {
                Picker("まとめ方", selection: $model.grouping) {
                    ForEach(Grouping.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .help("一覧のまとめ方を切り替えます")
            }
            ToolbarItem {
                Button { model.scan() } label: { Label("再スキャン", systemImage: "arrow.clockwise") }
                    .disabled(model.busy != nil)
            }
        }
        .overlay {
            if let busy = model.busy {
                ProgressView(busy)
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .confirmationDialog(
            "チェックした \(model.checked.count) 件（\(formatSize(model.checkedSize))）をゴミ箱へ移動しますか？",
            isPresented: $confirming
        ) {
            Button("ゴミ箱へ移動", role: .destructive) { model.moveCheckedToTrash() }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text(model.checkedRiskyCount > 0
                 ? "「問題なし」以外の項目が \(model.checkedRiskyCount) 件含まれています。\n完全には削除しません。ゴミ箱から元に戻せます。"
                 : "完全には削除しません。ゴミ箱から元に戻せます。")
        }
        .alert("MacCleaner", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button("OK") { model.alert = nil }
        } message: {
            Text(model.alert ?? "")
        }
        .task { model.scan() }
    }

    private var sidebar: some View {
        List(selection: Binding(get: { Optional(model.category) }, set: { model.category = $0 ?? "" })) {
            ForEach([Category.all] + Category.list) { category in
                let stats = model.stats(category.id)
                HStack {
                    Label(category.label, systemImage: category.symbol)
                    Spacer()
                    VStack(alignment: .trailing) {
                        Text("\(stats.count) 件")
                        Text(formatSize(stats.size)).foregroundStyle(.secondary)
                    }
                    .font(.caption)
                    .monospacedDigit()
                }
                .tag(category.id)
            }
        }
        .navigationSplitViewColumnWidth(min: 200, ideal: 230)
    }

    private var table: some View {
        Table(of: Node.self, selection: $highlighted, sortOrder: $model.sortOrder) {
            TableColumn("名前", value: \.name) { node in
                HStack(spacing: 6) {
                    CheckBox(state: model.state(node)) { model.toggle(node) }
                    icon(for: node)
                        .resizable()
                        .frame(width: 18, height: 18)
                    Text(node.name).lineLimit(1).truncationMode(.middle)
                        .fontWeight(node.isFolder ? .medium : .regular)
                }
                .help(node.isGroup ? node.name : node.id)
            }
            .width(min: 260, ideal: 420)
            TableColumn("種類", value: \.kind) { node in
                Text(node.kind).foregroundStyle(.secondary)
            }
            .width(min: 80, ideal: 120)
            TableColumn("更新日", value: \.date) { node in
                Text(node.date.formatted(date: .numeric, time: .shortened)).monospacedDigit()
            }
            .width(min: 110, ideal: 130)
            TableColumn("サイズ", value: \.size) { node in
                Text(formatSize(node.size))
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 70, ideal: 80)
            // フォルダやグループの行には、配下で最も注意が必要な区分を表示する
            TableColumn("削除の影響", value: \.risk) { node in
                HStack(spacing: 5) {
                    Circle().fill(color(for: node.risk)).frame(width: 9, height: 9)
                    Text(node.risk.label)
                }
                .help(node.row?.riskNote ?? "配下の項目のうち、最も注意が必要な区分です")
            }
            .width(min: 110, ideal: 130)
            // フォルダの行では配下の件数、項目の行では検出理由を表示する
            TableColumn("件数 / 理由", value: \.reason) { node in
                Text(node.reason).lineLimit(1).foregroundStyle(.secondary)
            }
            .width(min: 100, ideal: 170)
        } rows: {
            ForEach(model.nodes) { node in
                NodeRows(node: node, expanded: $model.expanded)
            }
        }
        .contextMenu(forSelectionType: String.self) { ids in
            // フォルダの行を選んだ場合は、配下の検出項目すべてが対象になる
            Button("チェックを付ける") { model.setChecked(model.leafIDs(under: ids), true) }
            Button("チェックを外す") { model.setChecked(model.leafIDs(under: ids), false) }
            Divider()
            // アプリ・機能のグループ行はパスではないので除く
            let paths = ids.filter { $0.hasPrefix("/") }
            Button("Finder で表示") {
                NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(fileURLWithPath: $0) })
            }
            .disabled(paths.isEmpty)
        }
        .overlay {
            if model.busy == nil && model.nodes.isEmpty {
                Text("不要ファイルは見つかりませんでした").foregroundStyle(.secondary)
            }
        }
    }

    private func color(for risk: Risk) -> Color {
        switch risk {
        case .safe: return .green
        case .unknown: return .yellow
        case .caution: return .red
        }
    }

    /// 行のアイコン。グループ行はアプリのアイコン（アプリが分からなければ汎用の印）を使う。
    private func icon(for node: Node) -> Image {
        if let app = node.groupIcon {
            return app.isEmpty
                ? Image(systemName: "square.stack.3d.up")
                : Image(nsImage: NSWorkspace.shared.icon(forFile: app))
        }
        return Image(nsImage: NSWorkspace.shared.icon(forFile: node.id))
    }

    private var footer: some View {
        HStack {
            // 表示中（絞り込み後）の行だけをまとめて切り替える
            Button("すべてチェック") { model.setChecked(model.visibleLeafIDs, true) }
            Button("すべて外す") { model.setChecked(model.visibleLeafIDs, false) }
            // 色の凡例
            ForEach(Risk.allCases, id: \.self) { risk in
                HStack(spacing: 4) {
                    Circle().fill(color(for: risk)).frame(width: 9, height: 9)
                    Text(risk.label).font(.caption).foregroundStyle(.secondary)
                }
                .padding(.leading, 8)
            }
            Spacer()
            Text("チェック: \(model.checked.count) 件 / \(formatSize(model.checkedSize))")
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Button("ゴミ箱へ移動…") { confirming = true }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(model.checked.isEmpty || model.busy != nil)
                .buttonStyle(.borderedProminent)
        }
        .padding(10)
    }
}

/// フォルダ階層の行。フォルダは開閉でき、配下の行を再帰的に並べる。
private struct NodeRows: TableRowContent {
    let node: Node
    @Binding var expanded: Set<String>

    @TableRowBuilder<Node>
    var tableRowBody: some TableRowContent<Node> {
        // 行の組み立てでは if/else で型の違う行を返せないため、
        // 「項目なら 1 件・フォルダなら 0 件」の ForEach を 2 つ並べて出し分ける
        ForEach(node.children == nil ? [node] : []) { leaf in
            TableRow(leaf)
        }
        ForEach(node.children == nil ? [] : [node]) { folder in
            DisclosureTableRow(folder, isExpanded: Binding(
                get: { expanded.contains(folder.id) },
                set: { if $0 { expanded.insert(folder.id) } else { expanded.remove(folder.id) } }
            )) {
                ForEach(folder.children ?? []) { child in
                    NodeRows(node: child, expanded: $expanded)
                }
            }
        }
    }
}

/// 「すべて・一部・なし」の 3 状態を表示できるチェックボックス。
private struct CheckBox: View {
    let state: CheckState
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .foregroundStyle(state == .none ? Color.secondary : Color.accentColor)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var symbol: String {
        switch state {
        case .none: return "square"
        case .mixed: return "minus.square.fill"
        case .all: return "checkmark.square.fill"
        }
    }

    private var label: String {
        switch state {
        case .none: return "チェックなし"
        case .mixed: return "一部をチェック"
        case .all: return "チェック済み"
        }
    }
}
