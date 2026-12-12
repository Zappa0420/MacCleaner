import Foundation

// MARK: - 読めなかった場所

/// スキャンで読めなかった場所（権限がないフォルダなど）。CLI の `unreadable` の要素。
public struct Unreadable: Decodable, Equatable, Sendable {
    public let path: String
    public let message: String

    public init(path: String, message: String) {
        self.path = path
        self.message = message
    }
}

/// 読めなかった場所を利用者に知らせる文面
public enum UnreadableReport {
    /// alert に並べる件数の上限（多すぎると alert が画面に収まらないため）
    public static let shownLimit = 10

    /// 読めなかった場所の知らせ。1 件もなければ nil。
    /// total は CLI が数えた総数（items は先頭の一部だけのことがある）。
    public static func message(_ items: [Unreadable], total: Int, home: String = NSHomeDirectory()) -> String? {
        let count = max(total, items.count)
        guard count > 0 else { return nil }
        var lines = ["次の場所は読めなかったため、探していません:"]
        let shown = items.prefix(shownLimit)
        lines += shown.map { "\(ScanOptions.display($0.path, home: home))（\($0.message)）" }
        if count > shown.count { lines.append("ほか \(count - shown.count) 件") }
        lines.append("")
        lines.append(footer)
        return lines.joined(separator: "\n")
    }

    /// 文面の最後に付ける案内
    public static let footer = "macOS の許可がない場所は読めません。外付けディスクなどは、システム設定の"
        + "「プライバシーとセキュリティ」>「ファイルとフォルダ」で MacCleaner に許可してから、もう一度スキャンしてください。"
        + "~/Library/Cookies のように macOS が保護している場所は、「フルディスクアクセス」を許可しない限り読めません"
        + "（許可しなくても、ほかの場所のスキャンには影響しません）。"

    /// 読めなかった場所を alert で知らせるべきか。
    /// 利用者が指定した「Mac 特有のファイルを探す場所」（targets）そのもの、またはその配下が
    /// 読めなかったときだけ true。ホームのライブラリ内の保護フォルダ（~/Library/Cookies など）は
    /// 毎回読めないため、それだけなら alert を出さず一覧上の帯だけで知らせる。
    ///
    /// - Parameter countedInTargets: CLI が数えた「探す場所そのもの・配下で読めなかった件数」
    ///   （`unreadable_in_targets`）。CLI は一覧（`unreadable`）を上限件数までしか返さないため、
    ///   全件を数えているのは CLI だけ。nil でなければこの件数だけで判定し、一覧は見ない。
    ///   nil（古い CLI）のときは、保持している一覧と targets から判定する。
    public static func needsAlert(_ unreadable: [Unreadable], targets: [String],
                                  countedInTargets: Int? = nil) -> Bool {
        if let countedInTargets { return countedInTargets > 0 }
        // target 末尾の "/" を取り除いて比べる（"/" だけの target は全体を指すので "" になり、
        // 下の prefix "/" で全パスに一致する）。空文字の target は無視する
        let normalized = targets.compactMap { target -> String? in
            guard !target.isEmpty else { return nil }
            var trimmed = Substring(target)
            while trimmed.hasSuffix("/") { trimmed = trimmed.dropLast() }
            return String(trimmed)
        }
        return unreadable.contains { item in
            // "/Volumes/USB" が "/Volumes/USB2/..." に一致しないよう、そのものか "target/" で始まるかで判定する
            normalized.contains { item.path == $0 || item.path.hasPrefix($0 + "/") }
        }
    }
}

// MARK: - 動作ログの一覧

/// 動作ログ 1 本（`logs --json` の files の要素）
public struct RunLogFile: Decodable, Identifiable, Equatable, Sendable {
    public let name: String
    public let path: String
    public let command: String
    public let time: String
    public let size: Int

    public var id: String { path }

    public init(name: String, path: String, command: String, time: String, size: Int) {
        self.name = name
        self.path = path
        self.command = command
        self.time = time
        self.size = size
    }

    /// 実行の種類の表示名
    public var label: String {
        switch command {
        case "scan": return "スキャン"
        case "clean": return "削除"
        default: return command
        }
    }

    /// 日時の表示（例: 2026/12/12 13:35）。読めない形ならそのまま返す
    public var displayTime: String { Self.displayTime(time) }

    /// "2026-12-12T13:35:35" を "2026/12/12 13:35" にする。
    /// CLI はタイムゾーンを付けない現地時刻で返すので、変換せず書き方だけを変える
    /// （どちらも同じ固定のタイムゾーンで扱い、夏時間などでずれないようにする）
    public static func displayTime(_ time: String) -> String {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(identifier: "UTC")
        parser.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        guard let date = parser.date(from: time) else { return time }
        let output = DateFormatter()
        output.locale = Locale(identifier: "en_US_POSIX")
        output.timeZone = parser.timeZone
        output.dateFormat = "yyyy/MM/dd HH:mm"
        return output.string(from: date)
    }
}

/// `logs --json` の出力
public struct RunLogList: Decodable, Equatable, Sendable {
    public let dir: String
    public let files: [RunLogFile]

    public init(dir: String, files: [RunLogFile]) {
        self.dir = dir
        self.files = files
    }
}

// MARK: - ログ 1 本の要約

/// 動作ログ（JSON Lines）1 本の要約。画面に出すものだけを持つ。
public struct RunLogDetail: Equatable, Sendable {
    /// 各リストに保持する件数の上限。数万件のログでも画面とメモリが重くならないようにする。
    /// 総数は別に数え、超えた分は「ほか N 件」と示す
    public static let listLimit = 1000

    public struct ScanSummary: Equatable, Sendable {
        public var categories: [String]
        public var count: Int
        public var totalSize: Int
    }

    public struct Removed: Equatable, Sendable {
        public var path: String
        public var size: Int
        /// 消去したか（false ならゴミ箱へ移動）
        public var permanent: Bool
    }

    /// パスと理由。対象外にした項目はパスがないことがある
    public struct Entry: Equatable, Sendable {
        public var path: String?
        public var message: String
    }

    public struct Done: Equatable, Sendable {
        public var moved: Int
        public var failed: Int
        public var size: Int
        public var permanent: Bool
    }

    public var scan: ScanSummary?
    /// 検出した項目の数（found の行数。中身は保持しない）
    public var foundCount = 0
    public var removed: [Removed] = []
    public var removedTotal = 0
    public var errors: [Entry] = []
    public var errorsTotal = 0
    public var skipped: [Entry] = []
    public var skippedTotal = 0
    public var unreadable: [Entry] = []
    /// unreadable の行数
    public var unreadableLines = 0
    /// CLI が行に書かず件数だけを記録した、読めなかった場所の数（unreadable_more）
    public var unreadableMore = 0
    public var done: Done?
    public var cancelled = false

    public init() {}

    /// 読めなかった場所の総数
    public var unreadableTotal: Int { unreadableLines + unreadableMore }

    /// 実行の種類
    public var kindLabel: String {
        if let done { return done.permanent ? "今すぐ消去" : "ゴミ箱へ移動" }
        if cancelled { return "中止" }
        if scan != nil { return "スキャン" }
        return "不明"
    }

    /// 行の並びを読んで要約する。JSON として読めない行、event のない行、知らないイベントは無視する
    /// （書き込み途中で終わったログや、新しい版の CLI が足したイベントがあっても読めるように）。
    public static func parse(lines: some Sequence<String>) -> RunLogDetail {
        var detail = RunLogDetail()
        for line in lines {
            guard !line.isEmpty,
                  let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)),
                  let record = object as? [String: Any],
                  let event = record["event"] as? String
            else { continue }
            detail.apply(event: event, record)
        }
        return detail
    }

    private mutating func apply(event: String, _ record: [String: Any]) {
        func int(_ key: String) -> Int {
            (record[key] as? NSNumber)?.intValue ?? 0
        }
        func string(_ key: String) -> String? { record[key] as? String }
        func entry() -> Entry { Entry(path: string("path"), message: string("message") ?? "") }
        /// 上限までだけ足す（総数は呼び出し側で数える）
        func append<T>(_ value: T, to list: inout [T]) {
            if list.count < Self.listLimit { list.append(value) }
        }

        switch event {
        case "scan":
            scan = ScanSummary(categories: record["categories"] as? [String] ?? [],
                               count: int("count"), totalSize: int("total_size"))
        case "found":
            foundCount += 1
        case "trashed", "deleted":
            removedTotal += 1
            append(Removed(path: string("path") ?? "", size: int("size"), permanent: event == "deleted"),
                   to: &removed)
        case "error":
            errorsTotal += 1
            append(entry(), to: &errors)
        case "skipped":
            skippedTotal += 1
            append(entry(), to: &skipped)
        case "unreadable":
            unreadableLines += 1
            append(entry(), to: &unreadable)
        case "unreadable_more":
            unreadableMore += int("count")
        case "done":
            done = Done(moved: int("moved"), failed: int("failed"), size: int("size"),
                        permanent: (record["permanent"] as? Bool) ?? false)
        case "cancelled":
            cancelled = true
        default:
            break
        }
    }
}

// MARK: - 画面に出す節と行

/// 動作ログの詳細画面の 1 節（消去した項目・対象外にした項目など）。
/// 画面はこれを描くだけにして、並びと行の識別子をここで決める。
public struct RunLogSection: Equatable, Sendable, Identifiable {
    public enum Kind: String, Sendable {
        case removed, errors, skipped, unreadable
    }

    /// 節の 1 行。id は List 全体で一意（節の種類 + 節内の添字）。
    /// 添字だけを id にすると、複数の節で同じ id が並び、SwiftUI が後ろの節の行を
    /// 先の節の行の内容で描いてしまう。パスも同じパスが重複しうるので id に使わない
    public struct Row: Equatable, Sendable, Identifiable {
        public var id: String
        /// パス（無いことがある）
        public var path: String?
        /// 理由のメッセージ（空なら nil）
        public var message: String?
        /// 大きさ（消去・移動した項目だけ）
        public var size: Int?
    }

    public var kind: Kind
    public var title: String
    /// その節の総数（上限を超えて保持しなかった分と、件数だけ記録された分を含む）
    public var total: Int
    public var rows: [Row]
    /// 件数だけが記録され、場所はログのファイルにも無い分（unreadable_more 由来。
    /// 読めなかった場所の節だけで 0 以外になる）
    public var countOnlyCount: Int = 0

    public var id: String { kind.rawValue }
    /// ログのファイルには記録されているが、表示上限を超えて画面では省いた分。
    /// 総数から、表示した行と件数だけの分を除いた残り
    public var hiddenCount: Int { max(0, total - rows.count - countOnlyCount) }
}

extension RunLogDetail {
    /// 詳細画面に並べる節。項目のない節は含めない
    public var sections: [RunLogSection] {
        var result: [RunLogSection] = []
        if !removed.isEmpty || removedTotal > 0 {
            // 1 回の実行は消去かゴミ箱への移動のどちらか。done が無いときは項目から判断する
            let permanent = done?.permanent ?? removed.first?.permanent ?? false
            let rows = removed.enumerated().map { index, item in
                RunLogSection.Row(id: "removed-\(index)", path: item.path, message: nil, size: item.size)
            }
            result.append(.init(kind: .removed, title: permanent ? "消去した項目" : "ゴミ箱へ移動した項目",
                                total: max(removedTotal, removed.count), rows: rows))
        }
        // lineTotal: ログのファイルに行として記録された数。countOnly: 件数だけ記録された数
        func entries(_ kind: RunLogSection.Kind, _ title: String, _ list: [Entry],
                     _ lineTotal: Int, countOnly: Int = 0) {
            guard !list.isEmpty || lineTotal > 0 || countOnly > 0 else { return }
            let rows = list.enumerated().map { index, entry in
                RunLogSection.Row(id: "\(kind.rawValue)-\(index)", path: entry.path,
                                  message: entry.message.isEmpty ? nil : entry.message, size: nil)
            }
            result.append(.init(kind: kind, title: title, total: max(lineTotal, list.count) + countOnly,
                                rows: rows, countOnlyCount: countOnly))
        }
        entries(.errors, "処理できなかった項目", errors, errorsTotal)
        entries(.skipped, "対象外にした項目", skipped, skippedTotal)
        // unreadable_more の分は場所がログのファイルにも無いので、hidden と分けて数える
        entries(.unreadable, "読めなかった場所", unreadable, unreadableLines, countOnly: unreadableMore)
        return result
    }
}

// MARK: - ファイルを行ごとに読む

/// ファイルを少しずつ読み、1 行ずつ返す。数 MB のログを丸ごと文字列にせずに済むようにする。
/// 改行（LF）で区切り、行末の CR は除く。読めなくなった時点で終わる。
public struct FileLines: Sequence {
    public let url: URL
    public let chunkSize: Int

    public init(url: URL, chunkSize: Int = 64 * 1024) {
        self.url = url
        self.chunkSize = chunkSize
    }

    public func makeIterator() -> Iterator {
        Iterator(handle: try? FileHandle(forReadingFrom: url), chunkSize: chunkSize)
    }

    public final class Iterator: IteratorProtocol {
        private let handle: FileHandle?
        private let chunkSize: Int
        private var buffer = [UInt8]()
        /// buffer のうち、まだ返していない部分の先頭。行を返すたびに buffer を詰め直すと
        /// 1 行ごとに残り全体を複写して遅くなるため、読み足すときにまとめて捨てる
        private var start = 0
        private var finished = false

        init(handle: FileHandle?, chunkSize: Int) {
            self.handle = handle
            self.chunkSize = Swift.max(1, chunkSize)
            finished = handle == nil
        }

        deinit { try? handle?.close() }

        public func next() -> String? {
            while true {
                // UTF-8 では改行のバイト（0x0A）が文字の途中に現れないので、バイト単位で区切ってよい
                if let newline = buffer[start...].firstIndex(of: 0x0A) {
                    let line = buffer[start..<newline]
                    start = newline + 1
                    return Self.decode(line)
                }
                if finished {
                    guard start < buffer.count else { return nil }
                    // 最後の行（末尾に改行がない）
                    let line = buffer[start...]
                    start = buffer.count
                    return Self.decode(line)
                }
                let chunk = (try? handle?.read(upToCount: chunkSize)) ?? nil
                if let chunk, !chunk.isEmpty {
                    buffer.removeFirst(start)
                    start = 0
                    buffer.append(contentsOf: chunk)
                } else {
                    finished = true
                    try? handle?.close()
                }
            }
        }

        private static func decode(_ bytes: ArraySlice<UInt8>) -> String {
            var text = String(decoding: bytes, as: UTF8.self)
            if text.hasSuffix("\r") { text.removeLast() }
            return text
        }
    }
}
