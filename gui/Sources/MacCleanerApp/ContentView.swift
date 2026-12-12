import AppKit
import MacCleanerCore
import SwiftUI

private func formatSize(_ size: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
}

struct ContentView: View {
    @StateObject private var model = Model()
    // 確認ダイアログの表示状態は model に置く。@State は使わない:
    // 新しい SDK では @State がマクロで、その展開に必要なプラグインが Xcode にしか入っておらず、
    // Command Line Tools だけの Mac ではビルドできないため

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
                Button { model.openSettings() } label: {
                    Label(model.scanned ? "再スキャン…" : "スキャン…",
                          systemImage: model.scanned ? "arrow.clockwise" : "play.fill")
                }
                .labelStyle(.titleAndIcon)
                .disabled(model.busy != nil)
                .help("スキャンする場所を選んで始めます")
            }
            ToolbarItem {
                Button { model.openLogs() } label: {
                    Label("動作ログ", systemImage: "list.bullet.rectangle")
                }
                .labelStyle(.titleAndIcon)
                .help("これまでのスキャンと削除の記録を確認します")
            }
        }
        .sheet(isPresented: $model.showingSettings) { SettingsView(model: model) }
        .sheet(isPresented: $model.showingLogs) { LogView(model: model) }
        .overlay {
            if let busy = model.busy {
                ProgressView(busy)
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .confirmationDialog(
            "チェックした \(model.checked.count) 件（\(formatSize(model.checkedSize))）をゴミ箱へ移動しますか？",
            isPresented: $model.confirmingTrash
        ) {
            // 元に戻せる操作なので通常のボタンにし、元に戻せない「消去する」（赤）と見分けられるようにする
            Button("ゴミ箱へ移動") { model.removeChecked(permanent: false) }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text((model.checkedRiskyCount > 0
                  ? "「問題なし」以外の項目が \(model.checkedRiskyCount) 件含まれています。\n完全には削除しません。ゴミ箱から元に戻せます。"
                  : "完全には削除しません。ゴミ箱から元に戻せます。")
                 + offDiskWarning(trash: true))
        }
        // 消去は元に戻せないので、移動とは別の確認にして、その旨をはっきり示す
        .alert(
            "チェックした \(model.checked.count) 件（\(formatSize(model.checkedSize))）を今すぐ消去しますか？",
            isPresented: $model.confirmingDelete
        ) {
            Button("消去する", role: .destructive) { model.removeChecked(permanent: true) }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text((model.checkedRiskyCount > 0
                  ? "ゴミ箱には入らず、元に戻せません。\n「問題なし」以外の項目が \(model.checkedRiskyCount) 件含まれています。"
                  : "ゴミ箱には入らず、元に戻せません。")
                 + offDiskWarning(trash: false))
        }
        .alert("MacCleaner", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button("OK") { model.alert = nil }
        } message: {
            Text(model.alert ?? "")
        }
        .task { await runLaunchHook() }
    }

    /// 起動直後の処理。
    /// 起動直後は自動でスキャンしない（利用者が設定を確かめてから始められるように）。
    /// 自己診断（MACCLEANER_SELFTEST）と画面確認（MACCLEANER_SHOW）のときだけ、操作なしで動く
    private func runLaunchHook() async {
        let env = ProcessInfo.processInfo.environment
        if env["MACCLEANER_SELFTEST"]?.isEmpty == false {
            model.scan()
            return
        }
        // 画面確認用（画面写真を撮るため、操作なしで特定の画面を出す）。
        // 環境変数 MACCLEANER_SHOW を付けたときだけ働き、通常の起動では何もしない。
        // confirm 系は確認の画面を出すだけで、ボタンは押さないので何も削除されない
        switch env["MACCLEANER_SHOW"] {
        case "settings":
            model.openSettings()
        case "results":
            model.scan()
        case "logs":
            model.openLogs()
        case "confirm", "confirm-delete":
            model.scan()
            // スキャン（別の Task で進む）が終わるまで待つ。キャンセルされたら何もしない
            guard await waitWhileBusy() else { return }
            // 選択が空なら確認の画面は出さない（撮影と終了は下で続ける）
            if !model.checked.isEmpty {
                if env["MACCLEANER_SHOW"] == "confirm" {
                    model.confirmingTrash = true
                } else {
                    model.confirmingDelete = true
                }
            }
        default:
            return
        }
        // 画面確認用の撮影（MACCLEANER_SHOT=<出力先の接頭辞>）。通常の起動では働かない。
        // 外から screencapture で撮るには画面収録の許可が要るため、アプリ自身が自分のウィンドウを描いて保存する
        guard let prefix = env["MACCLEANER_SHOT"], !prefix.isEmpty else { return }
        // スキャンとログの読み込みの終了を待ち、さらにシートや確認の画面の表示アニメーションが済むまで待つ
        // キャンセルされたら（ビューが閉じられた等）撮影も終了もしない
        guard await waitWhileBusy() else { return }
        do {
            try await Task.sleep(nanoseconds: 2_000_000_000)
        } catch {
            return
        }
        // シートや確認の画面が開いていると NSApp.terminate では終了しないため、直ちにプロセスを終える。
        // 1 枚も保存できなかったときは、呼び出し元が気づけるよう失敗の終了コードにする
        do {
            _ = try Snapshot.saveAllWindows(prefix: prefix)
            exit(0)
        } catch {
            let message = "画面の保存に失敗しました: \(prefix): \(error.localizedDescription)\n"
            FileHandle.standardError.write(Data(message.utf8))
            exit(1)
        }
    }

    /// スキャンと動作ログの読み込みが終わるまで待つ。途中でキャンセルされたら false を返す
    private func waitWhileBusy() async -> Bool {
        while model.busy != nil || model.logLoading {
            if Task.isCancelled { return false }
            // キャンセル時は Task.sleep が投げるので、握りつぶさず待機をやめる
            do {
                try await Task.sleep(nanoseconds: 100_000_000)
            } catch {
                return false
            }
        }
        return !Task.isCancelled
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
        OutlineTable(model: model)
            .overlay {
                if model.busy == nil && !model.scanned {
                    startPrompt
                } else if model.busy == nil && model.nodes.isEmpty {
                    Text("不要ファイルは見つかりませんでした").foregroundStyle(.secondary)
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                // 両方の帯が必要なときは縦に並べる
                VStack(spacing: 0) {
                    if model.optionsChangedSinceScan {
                        HStack {
                            Image(systemName: "info.circle")
                            Text("スキャンする場所や除外の設定を変更しました。再スキャンすると一覧に反映されます。")
                            Spacer()
                            // 選択画面を通す（外付け・ネットワークの注意を見てから始められるように）
                            Button("再スキャン…") { model.openSettings() }.disabled(model.busy != nil)
                        }
                        .font(.callout)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.bar)
                    }
                    if model.unreadableCount > 0 {
                        HStack {
                            Image(systemName: "exclamationmark.triangle")
                            Text("読めなかった場所が \(model.unreadableCount) 件あります。そこにある項目は一覧に出ていません。")
                            Spacer()
                            Button("詳細…") { model.showUnreadableDetails() }
                                .accessibilityLabel("読めなかった場所の詳細を表示")
                        }
                        .font(.callout)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.bar)
                    }
                }
            }
    }

    /// チェックした項目に外付け・ネットワークのディスクのものがあるときの、確認に添える注意
    private func offDiskWarning(trash: Bool) -> String {
        let count = model.checkedOffDiskCount
        guard count > 0 else { return "" }
        var text = "\n\n外付け・ネットワークのディスクにある項目が \(count) 件含まれています。"
        text += "共有しているディスクでは、ほかの人や機器にも影響します。"
        if trash {
            text += "ネットワークのディスクにはゴミ箱がないことがあり、その場合は移動できません。"
        }
        return text
    }

    /// まだスキャンしていないときの案内
    private var startPrompt: some View {
        VStack(spacing: 12) {
            Image(systemName: "sparkle.magnifyingglass")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("スキャンはまだ実行していません")
                .font(.title3)
            Text("スキャンでは何も削除しません。見つかった項目を一覧で確かめてから、削除するものを選べます。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button("スキャンする場所を選ぶ…") { model.openSettings() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
        .padding(24)
    }

    private func color(for risk: Risk) -> Color {
        switch risk {
        case .safe: return .green
        case .unknown: return .yellow
        case .caution: return .red
        }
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
            Button("今すぐ消去…", role: .destructive) { model.confirmingDelete = true }
                .disabled(model.checked.isEmpty || model.busy != nil)
                .help("ゴミ箱へ移さず、完全に消去します（元に戻せません）")
            Button("ゴミ箱へ移動…") { model.confirmingTrash = true }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(model.checked.isEmpty || model.busy != nil)
                .buttonStyle(.borderedProminent)
        }
        .padding(10)
    }
}
