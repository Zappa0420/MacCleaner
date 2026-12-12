import MacCleanerCore
import SwiftUI

/// スキャンを始める前に、どこをスキャンするかを選ぶ画面。除外する場所もここで指定する。
/// 状態はすべて model に置く（@State を使わない理由は ContentView のコメントを参照）。
struct SettingsView: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("スキャンする場所").font(.title2)

            localSection
            macFilesSection
            excludeSection

            HStack {
                if !model.options.hasAnythingToScan {
                    Label("スキャンする場所が選ばれていません", systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("キャンセル") { model.showingSettings = false }
                    .keyboardShortcut(.cancelAction)
                Button("スキャン開始") { model.startScanFromSettings() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.options.hasAnythingToScan)
            }
        }
        .padding(20)
        .frame(width: 600)
    }

    // MARK: - この Mac

    private var localSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("この Mac").font(.headline)
            Text("ホームのライブラリ（~/Library）と一時フォルダから探します。")
                .font(.callout)
                .foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading),
                                GridItem(.flexible(), alignment: .leading)], spacing: 4) {
                ForEach(Category.list.filter { ScanOptions.localCategories.contains($0.id) }) { category in
                    Toggle(category.label, isOn: Binding(
                        get: { !model.options.disabledCategories.contains(category.id) },
                        set: { model.setCategory(category.id, enabled: $0) }))
                }
            }
        }
    }

    // MARK: - Mac 特有のファイル

    private var macFilesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Mac 特有のファイルを探す場所").font(.headline)
                Spacer()
                Button("フォルダを追加…") { model.addMacTargets() }
            }
            Text("チェックした場所から、.DS_Store と ._ で始まるファイルを探します（ほかの種類は探しません）。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            List {
                if model.options.macTargets.isEmpty && model.otherVolumes.isEmpty {
                    Text("場所がありません。「フォルダを追加…」で指定できます。").foregroundStyle(.secondary)
                }
                ForEach(model.options.macTargets, id: \.self) { path in
                    placeRow(path, isOn: !model.options.disabledTargets.contains(path), registered: true)
                }
                // つながっているディスクは、登録していなくても候補として見せる
                ForEach(model.otherVolumes, id: \.self) { path in
                    placeRow(path, isOn: false, registered: false)
                }
            }
            .frame(height: 150)
            .clipShape(RoundedRectangle(cornerRadius: 6))

            if !model.warnedTargets.isEmpty {
                // 外付け・ネットワークのディスクを選んだときは、始める前に注意を促す
                Label {
                    Text("外付け・ネットワークのディスクが選ばれています。共有しているディスクでは、削除がほかの人や機器にも影響します。"
                         + "ネットワークのディスクにはゴミ箱がないことがあり、削除すると元に戻せません。スキャンに時間がかかることもあります。"
                         + "初めて探すときは、macOS がアクセスの許可を確認することがあり、答えるまでスキャンは進みません。")
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                }
                .font(.callout)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    private func placeRow(_ path: String, isOn: Bool, registered: Bool) -> some View {
        let kind = model.kind(of: path)
        return HStack {
            Toggle(isOn: Binding(get: { isOn }, set: { model.setTarget(path, enabled: $0) })) {
                HStack(spacing: 6) {
                    Image(systemName: kind == .network ? "network" : (kind == .external ? "externaldrive" : "folder"))
                    Text(ScanOptions.display(path))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(path)
                }
            }
            if kind.needsWarning {
                Text(kind.label)
                    .font(.caption)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Color.yellow.opacity(0.25), in: Capsule())
            }
            Spacer()
            if registered {
                Button { model.removeTarget(path) } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .help("一覧から外す")
                    .accessibilityLabel("\(ScanOptions.display(path)) を一覧から外す")
            }
        }
    }

    // MARK: - 除外

    private var excludeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("除外する場所").font(.headline)
                Spacer()
                Button("追加…") { model.addExcludes() }
            }
            Text("指定したフォルダやディスクと、その中にあるものは、上で選んだ場所の中でも一覧に出しません。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            List {
                if model.options.excludes.isEmpty {
                    Text("指定なし").foregroundStyle(.secondary)
                }
                ForEach(model.options.excludes, id: \.self) { path in
                    HStack {
                        Image(systemName: "nosign")
                        Text(ScanOptions.display(path))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(path)
                        Spacer()
                        Button { model.options.excludes.removeAll { $0 == path } } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("一覧から外す")
                        .accessibilityLabel("\(ScanOptions.display(path)) を除外から外す")
                    }
                }
            }
            .frame(height: 90)
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }
}
