import AppKit
import MacCleanerCore
import SwiftUI

/// 階層つきの一覧。AppKit の NSOutlineView を使う。
///
/// SwiftUI の Table（DisclosureTableRow）は、開いた行の子をすべて一度に処理するため、
/// 子が 1 万件を超える行を開くとアプリが応答しなくなる。NSOutlineView は開いた行と
/// 画面に見えている行だけを作るので、件数が多くても固まらない。
struct OutlineTable: NSViewRepresentable {
    @ObservedObject var model: Model

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> NSScrollView {
        let outline = NSOutlineView()
        outline.usesAlternatingRowBackgroundColors = true
        outline.allowsMultipleSelection = true
        outline.allowsColumnReordering = false
        outline.rowHeight = 22
        outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle

        for spec in Column.allCases {
            let column = NSTableColumn(identifier: spec.identifier)
            column.title = spec.title
            column.width = spec.width
            column.minWidth = spec.minWidth
            column.sortDescriptorPrototype = NSSortDescriptor(key: spec.rawValue, ascending: spec != .size)
            outline.addTableColumn(column)
        }
        outline.outlineTableColumn = outline.tableColumns.first
        // 並べ替えの印を初期状態（サイズの大きい順）に合わせる。
        // dataSource を付ける前に設定し、変更の通知が飛ばないようにする
        outline.sortDescriptors = [NSSortDescriptor(key: Column.size.rawValue, ascending: false)]

        let coordinator = context.coordinator
        outline.dataSource = coordinator
        outline.delegate = coordinator
        outline.menu = coordinator.makeMenu()
        coordinator.outline = outline

        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.sync()
    }

    /// 列の定義。rawValue は並べ替えのキーにも使う。
    enum Column: String, CaseIterable {
        case name, kind, date, size, risk, reason

        var identifier: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier(rawValue) }

        var title: String {
            switch self {
            case .name: return "名前"
            case .kind: return "種類"
            case .date: return "更新日"
            case .size: return "サイズ"
            case .risk: return "削除の影響"
            case .reason: return "件数 / 理由"
            }
        }

        var width: CGFloat {
            switch self {
            case .name: return 420
            case .kind: return 120
            case .date: return 130
            case .size: return 80
            case .risk: return 130
            case .reason: return 170
            }
        }

        var minWidth: CGFloat { self == .name ? 220 : 70 }

        func comparator(ascending: Bool) -> KeyPathComparator<Node> {
            let order: SortOrder = ascending ? .forward : .reverse
            switch self {
            case .name: return KeyPathComparator(\Node.name, order: order)
            case .kind: return KeyPathComparator(\Node.kind, order: order)
            case .date: return KeyPathComparator(\Node.date, order: order)
            case .size: return KeyPathComparator(\Node.size, order: order)
            case .risk: return KeyPathComparator(\Node.risk, order: order)
            case .reason: return KeyPathComparator(\Node.reason, order: order)
            }
        }
    }

    /// NSOutlineView に渡す行。NSOutlineView は行を参照（同一性）で扱うためクラスにする。
    /// 子は開かれたときに初めて作る。
    final class Item: NSObject {
        let node: Node
        private(set) lazy var children: [Item] = (node.children ?? []).map(Item.init)

        init(_ node: Node) { self.node = node }
    }

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuItemValidation {
        private let model: Model
        weak var outline: NSOutlineView?
        private var roots: [Item] = []
        private var shownVersion = -1
        /// 開閉の状態を復元している間は、開閉の通知を利用者の操作として記録しない
        private var restoringExpansion = false
        private let icons = NSCache<NSString, NSImage>()
        private let dateFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.dateStyle = .short
            formatter.timeStyle = .short
            return formatter
        }()

        init(model: Model) { self.model = model }

        /// Model の状態を表に反映する。一覧の内容が変わったときだけ作り直し、
        /// それ以外（チェックの変更など）は見えている行のチェックだけを更新する。
        func sync() {
            guard let outline else { return }
            if shownVersion != model.version {
                shownVersion = model.version
                roots = model.nodes.map(Item.init)
                outline.reloadData()
                restoreExpansion()
                runSelfTestIfRequested()
            } else {
                refreshVisibleChecks()
            }
        }

        private func restoreExpansion() {
            guard let outline else { return }
            restoringExpansion = true
            defer { restoringExpansion = false }
            if model.isSearching {
                // 検索中は、一致した項目が閉じた階層に隠れないようすべて開く
                outline.expandItem(nil, expandChildren: true)
                return
            }
            func expand(_ items: [Item]) {
                for item in items where item.node.children != nil && model.isExpanded(item.node.id) {
                    outline.expandItem(item)
                    expand(item.children)
                }
            }
            expand(roots)
        }

        private func refreshVisibleChecks() {
            guard let outline else { return }
            let rows = outline.rows(in: outline.visibleRect)
            guard rows.length > 0 else { return }
            for row in rows.location..<(rows.location + rows.length) {
                guard let item = outline.item(atRow: row) as? Item,
                      let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? NameCell
                else { continue }
                cell.setCheck(model.state(item.node))
            }
        }

        // MARK: - 自己診断

        private var selfTestDone = false

        /// 環境変数 MACCLEANER_SELFTEST に出力先のファイルを指定して起動すると、最初の一覧が出た時点で
        /// すべての階層を開き、チェックを切り替え、かかった時間を書き出して終了する。
        /// 件数が多いときに表が固まらないことを、画面の操作なしで確かめるためのもの。
        private func runSelfTestIfRequested() {
            guard !selfTestDone, !roots.isEmpty, let outline,
                  let output = ProcessInfo.processInfo.environment["MACCLEANER_SELFTEST"], !output.isEmpty
            else { return }
            selfTestDone = true
            // 表の作り直しが終わってから実行する
            DispatchQueue.main.async { [self] in
                let start = Date()
                restoringExpansion = true
                outline.expandItem(nil, expandChildren: true)
                restoringExpansion = false
                outline.layoutSubtreeIfNeeded()
                let expanded = Date().timeIntervalSince(start)
                let rows = outline.numberOfRows
                let largest = roots.map { $0.node.count }.max() ?? 0

                let toggleStart = Date()
                if let first = roots.first { model.toggle(first.node) }
                refreshVisibleChecks()
                let toggled = Date().timeIntervalSince(toggleStart)

                let report = String(format: "rows=%d largest_group=%d expand_seconds=%.3f toggle_seconds=%.3f\n",
                                    rows, largest, expanded, toggled)
                try? report.write(toFile: output, atomically: true, encoding: .utf8)
                NSApp.terminate(nil)
            }
        }

        // MARK: - データ

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            (item as? Item)?.children.count ?? roots.count
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            (item as? Item)?.children[index] ?? roots[index]
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            (item as? Item)?.node.children != nil
        }

        func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard let descriptor = outlineView.sortDescriptors.first,
                  let key = descriptor.key, let column = Column(rawValue: key)
            else { return }
            model.sortOrder = [column.comparator(ascending: descriptor.ascending)]
        }

        // MARK: - 開閉

        func outlineViewItemDidExpand(_ notification: Notification) {
            record(notification, open: true)
        }

        func outlineViewItemDidCollapse(_ notification: Notification) {
            record(notification, open: false)
        }

        private func record(_ notification: Notification, open: Bool) {
            guard !restoringExpansion, let item = notification.userInfo?["NSObject"] as? Item else { return }
            model.setExpanded(item.node.id, open)
        }

        // MARK: - 表示

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let item = item as? Item, let tableColumn,
                  let column = Column(rawValue: tableColumn.identifier.rawValue)
            else { return nil }
            let node = item.node

            if column == .name {
                let cell = outlineView.makeView(withIdentifier: column.identifier, owner: nil) as? NameCell
                    ?? NameCell(identifier: column.identifier)
                cell.configure(
                    title: node.name,
                    icon: icon(for: node),
                    bold: node.isFolder,
                    toolTip: node.isGroup ? node.name : node.path,
                    check: model.state(node)
                ) { [weak self] in self?.model.toggle(node) }
                return cell
            }

            let cell = outlineView.makeView(withIdentifier: column.identifier, owner: nil) as? TextCell
                ?? TextCell(identifier: column.identifier)
            switch column {
            case .kind:
                cell.set(node.kind, color: .secondaryLabelColor)
            case .date:
                cell.set(dateFormatter.string(from: node.date))
            case .size:
                cell.set(ByteCountFormatter.string(fromByteCount: Int64(node.size), countStyle: .file),
                         alignment: .right)
            case .risk:
                cell.setRisk(node.risk,
                             toolTip: node.row?.riskNote ?? "配下の項目のうち、最も注意が必要な区分です")
            case .reason:
                cell.set(node.reason, color: .secondaryLabelColor)
            case .name:
                break
            }
            return cell
        }

        /// 行のアイコン。グループ行はアプリのアイコン（アプリが分からなければ汎用の印）を使う。
        private func icon(for node: Node) -> NSImage? {
            let path: String
            if let app = node.groupIcon {
                if app.isEmpty {
                    return NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: nil)
                }
                path = app
            } else {
                path = node.path
            }
            if let cached = icons.object(forKey: path as NSString) { return cached }
            let image = NSWorkspace.shared.icon(forFile: path)
            icons.setObject(image, forKey: path as NSString)
            return image
        }

        // MARK: - 右クリックのメニュー

        func makeMenu() -> NSMenu {
            let menu = NSMenu()
            for (title, action) in [
                ("チェックを付ける", #selector(checkTargets)),
                ("チェックを外す", #selector(uncheckTargets)),
            ] {
                let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
                item.target = self
                menu.addItem(item)
            }
            menu.addItem(.separator())
            let reveal = NSMenuItem(title: "Finder で表示", action: #selector(revealTargets), keyEquivalent: "")
            reveal.target = self
            menu.addItem(reveal)
            return menu
        }

        /// メニューの対象。右クリックした行が選択に含まれていれば選択全体、そうでなければその行だけ。
        private func targets() -> [Node] {
            guard let outline else { return [] }
            var rows = outline.selectedRowIndexes
            let clicked = outline.clickedRow
            if clicked >= 0, !rows.contains(clicked) { rows = IndexSet(integer: clicked) }
            return rows.compactMap { (outline.item(atRow: $0) as? Item)?.node }
        }

        /// メニュー項目を使えるかどうか。対象の行がなければすべて無効にし、
        /// 「Finder で表示」はパスを持つ行（グループ以外）があるときだけ有効にする。
        func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
            let nodes = targets()
            if menuItem.action == #selector(revealTargets) {
                return nodes.contains { !$0.path.isEmpty }
            }
            return !nodes.isEmpty
        }

        @objc private func checkTargets() {
            // フォルダの行を選んだ場合は、配下の検出項目すべてが対象になる
            model.setChecked(targets().flatMap(\.leafIDs), true)
        }

        @objc private func uncheckTargets() {
            model.setChecked(targets().flatMap(\.leafIDs), false)
        }

        @objc private func revealTargets() {
            // アプリ・機能のグループ行にはパスがないので除く
            let urls = targets().map(\.path).filter { !$0.isEmpty }.map { URL(fileURLWithPath: $0) }
            if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
        }
    }
}

/// 名前の列: チェックボックス・アイコン・名前。
private final class NameCell: NSTableCellView {
    private let check = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var onToggle: (() -> Void)?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        check.allowsMixedState = true  // フォルダの「一部だけ選択」を表示する
        check.target = self
        check.action = #selector(toggled)
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for view in [check, icon, label] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            check.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            check.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.leadingAnchor.constraint(equalTo: check.trailingAnchor, constant: 4),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 5),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使いません") }

    func configure(title: String, icon image: NSImage?, bold: Bool, toolTip: String, check state: CheckState,
                   onToggle: @escaping () -> Void) {
        label.stringValue = title
        label.font = bold ? .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
                          : .systemFont(ofSize: NSFont.systemFontSize)
        icon.image = image
        self.toolTip = toolTip
        self.onToggle = onToggle
        // チェックボックスには見える題名がないので、読み上げ用に対象の名前を付ける。
        // 状態（オン・オフ・一部）はボタンの値として読み上げられる
        check.setAccessibilityLabel("\(title) を削除の対象にする")
        setCheck(state)
    }

    func setCheck(_ state: CheckState) {
        switch state {
        case .none: check.state = .off
        case .mixed: check.state = .mixed
        case .all: check.state = .on
        }
    }

    @objc private func toggled() {
        // ボタン自身が切り替えた見た目は使わず、Model の結果で表示し直す（sync から setCheck が呼ばれる）
        onToggle?()
    }
}

/// 文字だけの列。
private final class TextCell: NSTableCellView {
    private let label = NSTextField(labelWithString: "")

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使いません") }

    func set(_ text: String, color: NSColor = .labelColor, alignment: NSTextAlignment = .left) {
        label.attributedStringValue = NSAttributedString(string: text)
        label.stringValue = text
        label.textColor = color
        label.alignment = alignment
        label.font = alignment == .right
            ? .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            : .systemFont(ofSize: NSFont.systemFontSize)
        toolTip = nil
    }

    /// 色付きの丸と区分の名前を表示する。
    func setRisk(_ risk: Risk, toolTip: String) {
        let color: NSColor
        switch risk {
        case .safe: color = .systemGreen
        case .unknown: color = .systemYellow
        case .caution: color = .systemRed
        }
        let text = NSMutableAttributedString(
            string: "● ", attributes: [.foregroundColor: color, .font: NSFont.systemFont(ofSize: 10)])
        text.append(NSAttributedString(
            string: risk.label,
            attributes: [.foregroundColor: NSColor.labelColor, .font: NSFont.systemFont(ofSize: NSFont.systemFontSize)]))
        label.alignment = .left
        label.attributedStringValue = text
        self.toolTip = toolTip
    }
}
