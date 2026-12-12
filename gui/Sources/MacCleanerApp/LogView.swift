import MacCleanerCore
import SwiftUI

/// これまでのスキャンと削除の記録（動作ログ）を確認する画面。
/// 状態はすべて model に置く（@State を使わない理由は ContentView のコメントを参照）。
struct LogView: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack(spacing: 0) {
            if model.logFiles.isEmpty {
                emptyState
            } else {
                HStack(spacing: 0) {
                    fileList
                        .frame(width: 240)
                    Divider()
                    detailPane
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            Divider()
            footer
        }
        .frame(width: 820, height: 540)
    }

    // MARK: - 一覧

    private var fileList: some View {
        List(selection: Binding(get: { model.selectedLog }, set: { model.selectLog($0) })) {
            ForEach(model.logFiles) { file in
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.displayTime).monospacedDigit()
                    HStack {
                        Text(file.label)
                        Spacer()
                        Text(formatSize(file.size)).monospacedDigit()
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
                .help(file.name)
                .accessibilityElement(children: .combine)
                .tag(file.path)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "list.bullet.rectangle")
                .font(.system(size: 36))
                .foregroundStyle(.secondary)
            Text("動作ログはまだありません").font(.title3)
            Text("スキャンや削除を行うと、その記録がここに表示されます。")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 内容

    @ViewBuilder
    private var detailPane: some View {
        if let detail = model.logDetail {
            detailList(detail)
        } else if model.logLoading {
            ProgressView("読み込み中…")
        } else {
            Text("左の一覧から記録を選んでください").foregroundStyle(.secondary)
        }
    }

    /// 項目が多いログでも固まらないよう、List で行を必要な分だけ作る。
    /// 節と行の並び・行の id は RunLogDetail.sections が決める（id は List 全体で一意）。
    /// 以前は各節で 0 始まりの添字を id にしていたため、節が複数あると後ろの節の行が
    /// 先の節の行の内容で描かれていた
    private func detailList(_ detail: RunLogDetail) -> some View {
        List {
            Section { summary(detail) }

            ForEach(detail.sections) { section in
                Section {
                    ForEach(section.rows) { row in
                        rowView(row)
                    }
                    if section.hiddenCount > 0 {
                        Text("ほか \(section.hiddenCount) 件（全件はログのファイルにあります）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    // 件数だけ記録された分は、ログのファイルを見ても場所が分からない
                    if section.countOnlyCount > 0 {
                        Text("ほか \(section.countOnlyCount) 件は件数だけを記録しています（場所は記録されていません）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("\(section.title)（\(section.total) 件）")
                }
            }
        }
        // ログを切り替えたら List を作り直し、前のログの行を残さない
        .id(model.selectedLog ?? "")
    }

    private func rowView(_ row: RunLogSection.Row) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                if let path = row.path { pathText(path) }
                if let message = row.message {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .help(message)
                }
            }
            if let size = row.size {
                Spacer()
                Text(formatSize(size)).monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }

    private func summary(_ detail: RunLogDetail) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(detail.kindLabel).font(.title3)
            if let scan = detail.scan {
                let names = scan.categories.map { id in Category.list.first { $0.id == id }?.label ?? id }
                Text("スキャンした種類: " + (names.isEmpty ? "なし" : names.joined(separator: "、")))
                    .fixedSize(horizontal: false, vertical: true)
                Text("検出: \(scan.count) 件（\(formatSize(scan.totalSize))）")
            } else if detail.foundCount > 0 {
                Text("検出: \(detail.foundCount) 件")
            }
            if let done = detail.done {
                Text((done.permanent ? "消去: " : "ゴミ箱へ移動: ") + "\(done.moved) 件（\(formatSize(done.size))）")
                // done.failed は「対象外にした項目」と「処理できなかった項目」の両方を数える
                if done.failed > 0 { Text("処理しなかった・できなかった項目: \(done.failed) 件") }
            } else if detail.errorsTotal > 0 {
                Text("処理しなかった・できなかった項目: \(detail.errorsTotal) 件")
            }
            if detail.unreadableTotal > 0 {
                Text("読めなかった場所: \(detail.unreadableTotal) 件")
            }
        }
        .monospacedDigit()
        .padding(.vertical, 4)
    }

    private func pathText(_ path: String) -> some View {
        Text(ScanOptions.display(path))
            .lineLimit(1)
            .truncationMode(.middle)
            .help(path)
    }

    // MARK: - 下部

    private var footer: some View {
        HStack {
            if let dir = model.logDir {
                Text("保存先: " + ScanOptions.display(dir))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(dir)
            }
            Spacer()
            Button("Finder で表示") { model.revealLog() }
                .disabled(model.selectedLog == nil && (model.logDir ?? "").isEmpty)
                .help(model.selectedLog == nil ? "保存先のフォルダを開きます" : "選んだ記録のファイルを Finder で表示します")
                .accessibilityLabel(model.selectedLog == nil ? "保存先のフォルダを Finder で開く" : "選んだ記録のファイルを Finder で表示")
            Button("閉じる") { model.showingLogs = false }
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("動作ログを閉じる")
        }
        .padding(12)
    }
}

private func formatSize(_ size: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
}
