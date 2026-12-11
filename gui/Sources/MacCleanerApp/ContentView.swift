import AppKit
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
            Text("完全には削除しません。ゴミ箱から元に戻せます。")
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
        Table(model.visible, selection: $highlighted, sortOrder: $model.sortOrder) {
            TableColumn("") { row in
                Toggle("", isOn: Binding(
                    get: { model.checked.contains(row.id) },
                    set: { model.setChecked([row.id], $0) }
                ))
                .labelsHidden()
            }
            .width(22)
            TableColumn("名前", value: \.name) { row in
                HStack(spacing: 6) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: row.id))
                        .resizable()
                        .frame(width: 18, height: 18)
                    Text(row.name).lineLimit(1).truncationMode(.middle)
                }
                .help(row.id)
            }
            .width(min: 180, ideal: 280)
            TableColumn("種類", value: \.kind) { row in
                Text(row.kind).foregroundStyle(.secondary)
            }
            .width(min: 80, ideal: 120)
            TableColumn("更新日", value: \.date) { row in
                Text(row.date.formatted(date: .numeric, time: .shortened)).monospacedDigit()
            }
            .width(min: 110, ideal: 130)
            TableColumn("サイズ", value: \.size) { row in
                Text(formatSize(row.size))
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 70, ideal: 80)
            TableColumn("場所", value: \.folder) { row in
                Text(row.folder).lineLimit(1).truncationMode(.head).foregroundStyle(.secondary)
                    .help(row.folder)
            }
            .width(min: 120, ideal: 240)
            TableColumn("理由", value: \.reason) { row in
                Text(row.reason).lineLimit(1).foregroundStyle(.secondary)
            }
            .width(min: 100, ideal: 150)
        }
        .contextMenu(forSelectionType: String.self) { ids in
            Button("チェックを付ける") { model.setChecked(ids, true) }
            Button("チェックを外す") { model.setChecked(ids, false) }
            Divider()
            Button("Finder で表示") {
                NSWorkspace.shared.activateFileViewerSelecting(ids.map { URL(fileURLWithPath: $0) })
            }
        }
        .overlay {
            if model.busy == nil && model.visible.isEmpty {
                Text("不要ファイルは見つかりませんでした").foregroundStyle(.secondary)
            }
        }
    }

    private var footer: some View {
        HStack {
            // 表示中（絞り込み後）の行だけをまとめて切り替える
            Button("すべてチェック") { model.setChecked(model.visible.map(\.id), true) }
            Button("すべて外す") { model.setChecked(model.visible.map(\.id), false) }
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
