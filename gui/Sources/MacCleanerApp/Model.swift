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
        Category(id: "macfiles", label: "Mac 特有のファイル", symbol: "laptopcomputer"),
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
            return resolved(url.resolvingSymlinksInPath())
        }
    }
    // フォルダ名がアプリ名そのもの（例: ログは「Google Chrome」、キャッシュは「com.google.Chrome」）
    // の場合も同じアプリにまとめる。その名前の .app が 1 つに決まるときだけ採用する。
    // パスは実体に直し、バンドル ID から解決した場合と同じ識別子になるようにする
    if let path = Owner.appPath(named: key, roots: ["/Applications", NSHomeDirectory() + "/Applications"]) {
        return resolved(URL(fileURLWithPath: path))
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
    /// 一覧の内容（nodes と開閉の初期状態）が変わるたびに増える番号。表はこれを見て作り直す
    @Published private(set) var version = 0
    /// 利用者が開いた行の識別子。検索中はこれに関係なくすべて開いて表示する。
    /// 表が開閉のたびに書き換えるので、画面の再描画を起こさないよう @Published にしない
    private var expanded: Set<String> = []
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
    /// 確認ダイアログ（ゴミ箱へ移動／今すぐ消去）を表示中か
    @Published var confirmingTrash = false
    @Published var confirmingDelete = false
    /// 一度でもスキャンを実行したか。起動直後は自動でスキャンせず、利用者の操作を待つ
    @Published private(set) var scanned = false
    /// 設定画面（除外する場所、Mac 特有のファイルを探す場所）を表示中か
    @Published var showingSettings = false
    /// 利用者が指定したスキャンの条件。変えるたびに保存し、次のスキャンから使う
    @Published var options = Model.loadOptions() {
        didSet {
            guard options != oldValue else { return }
            let defaults = UserDefaults.standard
            defaults.set(options.excludes, forKey: Self.excludesKey)
            defaults.set(options.macTargets, forKey: Self.macTargetsKey)
            defaults.set(options.disabledTargets.sorted(), forKey: Self.disabledTargetsKey)
            defaults.set(options.disabledCategories.sorted(), forKey: Self.disabledCategoriesKey)
        }
    }
    /// 今つながっているディスクのうち、探す場所にまだ登録していないもの（選択画面で候補として見せる）
    @Published private(set) var otherVolumes: [String] = []
    /// 場所ごとのディスクの種類（選択画面を開いたときと、スキャンのたびに調べ直す）
    @Published private(set) var volumeKinds: [String: VolumeKind] = [:]
    /// 直前のスキャンで使った条件。設定を変えた後、再スキャンが必要かどうかの表示に使う
    @Published private(set) var scannedOptions: ScanOptions?
    /// 直前のスキャンで読めなかった場所（CLI が返した先頭の一部）と、その総数
    @Published private(set) var unreadable: [Unreadable] = []
    @Published private(set) var unreadableTotal = 0

    /// 動作ログの画面を表示中か
    @Published var showingLogs = false
    /// 動作ログの一覧（新しい順）と保存先のフォルダ
    @Published private(set) var logFiles: [RunLogFile] = []
    @Published private(set) var logDir: String?
    /// 選んでいるログのパス
    @Published var selectedLog: String?
    /// 選んでいるログの要約。読み込み中や未選択なら nil
    @Published private(set) var logDetail: RunLogDetail?
    /// 一覧か、ログ 1 本を読み込み中か
    @Published private(set) var logLoading = false
    /// ログ 1 本の読み込み。別のログが選ばれたら取り消す
    private var logTask: Task<Void, Never>?

    private static let excludesKey = "excludes"
    private static let macTargetsKey = "macTargets"
    private static let disabledTargetsKey = "disabledTargets"
    private static let disabledCategoriesKey = "disabledCategories"

    private static func loadOptions() -> ScanOptions {
        let defaults = UserDefaults.standard
        return ScanOptions(excludes: defaults.stringArray(forKey: excludesKey) ?? [],
                           macTargets: defaults.stringArray(forKey: macTargetsKey) ?? [],
                           disabledTargets: Set(defaults.stringArray(forKey: disabledTargetsKey) ?? []),
                           disabledCategories: Set(defaults.stringArray(forKey: disabledCategoriesKey) ?? []))
    }

    /// path があるディスクの種類（内蔵・外付け・ネットワーク）を調べる。
    private static func volumeKind(of path: String) -> VolumeKind {
        let values = try? URL(fileURLWithPath: path)
            .resourceValues(forKeys: [.volumeIsLocalKey, .volumeIsInternalKey])
        return VolumeKind.classify(isLocal: values?.volumeIsLocal, isInternal: values?.volumeIsInternal)
    }

    func kind(of path: String) -> VolumeKind { volumeKinds[path] ?? .builtIn }

    /// つながっているディスクと、登録した場所のディスクの種類を調べ直す。
    func refreshVolumes() {
        let mounted = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil,
                                                             options: [.skipHiddenVolumes]) ?? [])
            .map(\.path)
            .filter { $0 != "/" && !$0.hasPrefix("/System/") }
        otherVolumes = mounted.filter { !options.macTargets.contains($0) }.sorted()
        var kinds: [String: VolumeKind] = [:]
        for path in options.macTargets + otherVolumes where Self.isFolder(path) {
            kinds[path] = Self.volumeKind(of: path)
        }
        volumeKinds = kinds
    }

    /// 今回探す場所のうち、外付けかネットワークのディスクにあるもの
    var warnedTargets: [String] {
        options.enabledTargets.filter { kind(of: $0).needsWarning }
    }

    /// チェックした項目のうち、外付けかネットワークのディスクにある件数（確認ダイアログで知らせる）
    var checkedOffDiskCount: Int {
        // 種類は、一覧を作ったスキャンのときに調べたものを使う（その後に場所の登録を外していても、
        // 表示中の一覧に合わせる）。分からない場所は、注意を出す側として扱う
        ScanOptions.count(checked, under: usedOptions.enabledTargets.filter {
            (usedKinds[$0] ?? .external).needsWarning
        })
    }

    /// 場所を今回のスキャンに含めるかどうかを切り替える。候補のディスクは、含めるときに登録する
    func setTarget(_ path: String, enabled: Bool) {
        if enabled {
            options.macTargets = ScanOptions.adding([path], to: options.macTargets)
            options.disabledTargets.remove(path)
        } else {
            options.disabledTargets.insert(path)
        }
        refreshVolumes()
    }

    func removeTarget(_ path: String) {
        options.macTargets.removeAll { $0 == path }
        options.disabledTargets.remove(path)
        refreshVolumes()
    }

    func setCategory(_ id: String, enabled: Bool) {
        if enabled { options.disabledCategories.remove(id) } else { options.disabledCategories.insert(id) }
    }

    /// 選択画面を開く
    func openSettings() {
        refreshVolumes()
        showingSettings = true
    }

    /// 選択画面の「スキャン開始」
    func startScanFromSettings() {
        showingSettings = false
        scan()
    }

    /// 設定を変えたのに、まだスキャンし直していないか
    var optionsChangedSinceScan: Bool {
        if let scannedOptions { return scannedOptions != options }
        return false
    }

    /// フォルダやディスクを選ぶ画面を出し、選ばれた場所を返す。
    func chooseFolders(message: String) -> [String] {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.showsHiddenFiles = true
        panel.message = message
        panel.prompt = "追加"
        return panel.runModal() == .OK ? panel.urls.map(\.path) : []
    }

    func addExcludes() {
        options.excludes = ScanOptions.adding(
            chooseFolders(message: "検出から外すフォルダやディスクを選んでください"), to: options.excludes)
    }

    func addMacTargets() {
        let chosen = chooseFolders(message: "Mac 特有のファイルを探すフォルダやディスクを選んでください")
        options.macTargets = ScanOptions.adding(chosen, to: options.macTargets)
        // 選び直した場所は、今回のスキャンに含める
        options.disabledTargets.subtract(options.macTargets.filter { path in
            chosen.contains { ($0 as NSString).standardizingPath == path }
        })
        refreshVolumes()
    }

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
        version += 1
    }

    /// 開閉の初期状態。アプリ別は全体を見渡せるよう閉じておき、フォルダ別は最上位だけ開く。
    private func resetExpansion() {
        defer { version += 1 }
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

    var isSearching: Bool { !search.isEmpty }

    func setExpanded(_ id: String, _ open: Bool) {
        guard search.isEmpty else { return }  // 検索中の開閉は記録しない
        if open { expanded.insert(id) } else { expanded.remove(id) }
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

    private static func isFolder(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// 表示中の一覧を作ったときに CLI へ渡した条件
    private var usedOptions = ScanOptions()
    /// 表示中の一覧を作ったスキャンで探した場所の、ディスクの種類
    private var usedKinds: [String: VolumeKind] = [:]

    /// スキャンする。selection を渡すと、今の選択ではなくその条件で行う
    /// （削除後の自動の再スキャンで、表示中の一覧と同じ場所だけを探すため）。
    func scan(selection: ScanOptions? = nil) {
        guard busy == nil else { return }
        // 自動の再スキャンかどうか。利用者が始めたスキャンとは記録と知らせ方を変える
        let isAutoRescan = selection != nil
        let requested = selection ?? options
        guard requested.hasAnythingToScan else {
            alert = "スキャンする場所が選ばれていません。"
            return
        }
        refreshVolumes()
        busy = "スキャン中…"
        // 取り外したディスクなど、今は見つからない場所は渡さない（CLI はエラーにするため）。
        // 設定には残し、つなぎ直せばまた使えるようにする
        let (used, missing) = requested.droppingMissingTargets(exists: Self.isFolder)
        let kinds = Dictionary(uniqueKeysWithValues: used.enabledTargets.map { ($0, Self.volumeKind(of: $0)) })
        Task {
            do {
                let (loaded, report) = try await Task.detached(priority: .userInitiated) {
                    let report = try Backend.scan(options: used)
                    return (report.items.map { Row($0) }, report)
                }.value
                scanned = true
                // scannedOptions は利用者が選んだ内容と比べて「設定を変更しました」の帯を出すのに使う。
                // 自動の再スキャンで書き換えると、選んだ内容との差が生じて帯が誤って出るため、
                // 利用者が始めたスキャンのときだけ更新する
                if !isAutoRescan { scannedOptions = requested }
                usedOptions = used
                usedKinds = kinds
                // 自動の再スキャンでは知らせない。削除結果の alert を上書きしてしまううえ、
                // 見つからない場所は削除結果のメッセージで既に知らせている
                unreadable = report.unreadable
                unreadableTotal = report.unreadableTotal
                if !isAutoRescan {
                    // 見つからない場所と読めなかった場所は、両方あれば 1 つの alert に空行で区切って出す
                    // （alert は同時に 1 つしか出せないため）
                    var notices: [String] = []
                    if !missing.isEmpty {
                        notices.append("次の場所が見つからないため、Mac 特有のファイルは探しませんでした:\n"
                            + missing.map { ScanOptions.display($0) }.joined(separator: "\n"))
                    }
                    // 読めなかった場所は、利用者が指定した探す場所（またはその配下）が含まれるときだけ
                    // alert に出す。macOS が保護しているフォルダ（~/Library/Cookies など）だけなら
                    // 毎回同じ警告になるため、一覧の上の帯（「詳細…」付き）だけで知らせる。
                    // 一覧は CLI の上限件数までしか無いので、CLI が全件から数えた件数があればそれを優先する
                    if UnreadableReport.needsAlert(report.unreadable, targets: used.enabledTargets,
                                                   countedInTargets: report.unreadableInTargets),
                       let message = unreadableMessage {
                        notices.append(message)
                    }
                    if !notices.isEmpty { alert = notices.joined(separator: "\n\n") }
                }
                rows = loaded
                // 初期状態でチェックを付けるのは「問題なし」の項目だけ
                checked = Set(loaded.filter { $0.risk == .safe }.map(\.id))
                refresh()
                if expanded.isEmpty { resetExpansion() }
            } catch {
                if isAutoRescan {
                    // 削除後の自動の再スキャンでは、直前の削除結果の alert を上書きせず末尾に足す。
                    // 何を削除できたかは、一覧の更新に失敗しても利用者に伝える必要があるため
                    alert = (alert.map { $0 + "\n\n" } ?? "") + "一覧を更新できませんでした: " + error.localizedDescription
                } else {
                    alert = error.localizedDescription
                }
            }
            busy = nil
        }
    }

    /// チェックした項目をゴミ箱へ移す。permanent が true なら、ゴミ箱へ移さず完全に消去する。
    func removeChecked(permanent: Bool) {
        guard busy == nil, !checked.isEmpty else { return }
        let paths = Array(checked)
        // 一覧を作ったときと同じ条件で処理する（設定を後から変えていても、表示中の一覧に合わせる）
        // スキャンの後で取り外されたディスクは、ここでも除く。その場所の項目は CLI の再スキャンで
        // 検出されず「処理できなかった」として報告され、ほかの場所の項目は処理される
        let (used, missing) = usedOptions.droppingMissingTargets(exists: Self.isFolder)
        busy = permanent ? "消去中…" : "ゴミ箱へ移動中…"
        Task {
            var message: String
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try Backend.clean(paths: paths, permanent: permanent, options: used)
                }.value
                let size = ByteCountFormatter.string(fromByteCount: Int64(result.size), countStyle: .file)
                message = permanent
                    ? "\(result.moved) 件（\(size)）を消去しました。"
                    : "\(result.moved) 件（\(size)）をゴミ箱へ移動しました。"
                if result.failed > 0 {
                    message += "\n\(result.failed) 件は処理できませんでした。"
                    if let first = result.errors.first { message += "\n例: \(first.message)" }
                }
                if !missing.isEmpty {
                    message += "\n次の場所が見つからないため、そこにある項目は処理していません:\n"
                        + missing.map { ScanOptions.display($0) }.joined(separator: "\n")
                }
                if let count = result.unreadableTotal, count > 0 {
                    message += "\n読めなかった場所が \(count) 件ありました。動作ログで確認できます。"
                }
                if let log = result.log { message += "\n\n実行ログ: \(log)" }
            } catch {
                message = error.localizedDescription
            }
            busy = nil
            alert = message
            // 移動後の状態を表示し直す。表示中の一覧を作ったときに実際に探した条件で行う
            // （その後に選択を変えたりディスクをつなぎ直したりしていても、一覧に無かった場所を
            // 勝手に探さない）。今は見つからない場所は scan の中で除く
            scan(selection: usedOptions)
        }
    }

    // MARK: - 読めなかった場所

    /// 読めなかった場所の総数（帯の表示に使う）
    var unreadableCount: Int { max(unreadableTotal, unreadable.count) }

    /// 読めなかった場所の知らせ。なければ nil
    var unreadableMessage: String? {
        UnreadableReport.message(unreadable, total: unreadableTotal)
    }

    /// 帯の「詳細…」。スキャン直後と同じ知らせをもう一度出す
    func showUnreadableDetails() {
        if let message = unreadableMessage { alert = message }
    }

    // MARK: - 動作ログ

    /// 動作ログの一覧を読み、画面を開いて先頭を選ぶ
    func openLogs() {
        // 撮影用の待機がこの値を見るので、読み込みを始める前に立てておく
        logLoading = true
        Task {
            do {
                let list = try await Task.detached(priority: .userInitiated) { try Backend.logs() }.value
                logFiles = list.files
                logDir = list.dir
                logDetail = nil
                selectedLog = nil
                showingLogs = true
                if let first = list.files.first {
                    selectLog(first.path)  // logLoading は読み終えたときに下ろす
                } else {
                    logLoading = false
                }
            } catch {
                logLoading = false
                alert = "動作ログの一覧を読み込めませんでした: " + error.localizedDescription
            }
        }
    }

    /// ログを選び、その内容を読み込んで要約する。一覧に載っているパスだけを読む
    /// （画面の外から渡された任意のパスを読まないため）。
    func selectLog(_ path: String?) {
        logTask?.cancel()
        guard let path, let file = logFiles.first(where: { $0.path == path }) else {
            logTask = nil
            selectedLog = nil
            logDetail = nil
            logLoading = false
            return
        }
        selectedLog = file.path
        logDetail = nil
        logLoading = true
        let url = URL(fileURLWithPath: file.path)
        logTask = Task {
            // 数 MB・1 万行を超えるログもあるので、読み込みと解析はメインスレッドの外で行う
            let detail = await Task.detached(priority: .userInitiated) {
                RunLogDetail.parse(lines: FileLines(url: url))
            }.value
            // 読み込み中に別のログが選ばれていたら、古い結果で上書きしない
            guard !Task.isCancelled, selectedLog == file.path else { return }
            logDetail = detail
            logLoading = false
        }
    }

    /// 選んでいるログを Finder で表示する。選んでいなければ保存先のフォルダを開く
    func revealLog() {
        if let selectedLog {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: selectedLog)])
        } else if let logDir, !logDir.isEmpty {
            NSWorkspace.shared.open(URL(fileURLWithPath: logDir, isDirectory: true))
        }
    }
}
