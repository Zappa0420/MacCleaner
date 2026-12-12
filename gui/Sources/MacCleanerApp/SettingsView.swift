import MacCleanerCore
import SwiftUI

/// スキャンの設定: 検出から外す場所と、Mac 特有のファイルを探す場所。
/// 状態はすべて model に置く（@State を使わない理由は ContentView のコメントを参照）。
struct SettingsView: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("スキャンの設定").font(.title2)

            section(
                title: "Mac 特有のファイルを探す場所",
                note: "指定したフォルダやディスクから、.DS_Store と ._ で始まるファイルを探します。"
                    + "Windows などと共有するディスクの掃除に使えます。指定がなければ探しません。",
                paths: model.options.macTargets,
                empty: "指定なし（探しません）",
                add: { model.addMacTargets() },
                remove: { path in model.options.macTargets.removeAll { $0 == path } }
            )

            section(
                title: "除外する場所",
                note: "指定したフォルダやディスクと、その中にあるものは、どの種類でも一覧に出しません。",
                paths: model.options.excludes,
                empty: "指定なし",
                add: { model.addExcludes() },
                remove: { path in model.options.excludes.removeAll { $0 == path } }
            )

            HStack {
                Text("設定は次のスキャンから使われます。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("閉じる") { model.showingSettings = false }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560)
    }

    private func section(title: String, note: String, paths: [String], empty: String,
                         add: @escaping () -> Void, remove: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Button("追加…", action: add)
            }
            Text(note)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            List {
                if paths.isEmpty {
                    Text(empty).foregroundStyle(.secondary)
                }
                ForEach(paths, id: \.self) { path in
                    HStack {
                        Image(systemName: "folder")
                        Text(ScanOptions.display(path))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(path)
                        Spacer()
                        Button { remove(path) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .help("一覧から外す")
                            .accessibilityLabel("\(ScanOptions.display(path)) を一覧から外す")
                    }
                }
            }
            .frame(height: 110)
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }
}
