import Foundation
import MacCleanerCore

/// 検出と削除の本体である Python CLI（maccleaner）を呼び出す。
/// 検出条件と安全検査を 1 か所にまとめるため、GUI 側では判定を行わない。
struct Backend {
    struct ScanItem: Decodable {
        let category: String
        let path: String
        let size: Int
        let mtime: Double
        let reason: String
        let risk: String?
        let riskNote: String?

        enum CodingKeys: String, CodingKey {
            case category, path, size, mtime, reason, risk
            case riskNote = "risk_note"
        }
    }

    struct CleanError: Decodable {
        let path: String
        let message: String
    }

    struct CleanResult: Decodable {
        let moved: Int
        let failed: Int
        let size: Int
        let errors: [CleanError]
        let log: String?
        /// 再スキャンで読めなかった場所。古い CLI は返さないので省略可能
        let unreadable: [Unreadable]?
        let unreadableTotal: Int?
        /// 読めなかった場所のうち探す場所そのもの・配下の件数（上限を超えた分も含む）。古い CLI は返さない
        let unreadableInTargets: Int?

        enum CodingKeys: String, CodingKey {
            case moved, failed, size, errors, log, unreadable
            case unreadableTotal = "unreadable_total"
            case unreadableInTargets = "unreadable_in_targets"
        }
    }

    /// `scan --json --report` の結果
    struct ScanReport: Decodable {
        let items: [ScanItem]
        /// 読めなかった場所（CLI が先頭の一部だけを返すことがある）
        let unreadable: [Unreadable]
        /// 読めなかった場所の総数
        let unreadableTotal: Int
        /// 読めなかった場所のうち、利用者が指定した探す場所そのもの・配下の件数。
        /// CLI が上限を超えた分も含めて数えたもの。古い CLI は返さないので nil
        let unreadableInTargets: Int?
        let log: String?

        enum CodingKeys: String, CodingKey {
            case items, unreadable, log
            case unreadableTotal = "unreadable_total"
            case unreadableInTargets = "unreadable_in_targets"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            items = try container.decode([ScanItem].self, forKey: .items)
            unreadable = try container.decodeIfPresent([Unreadable].self, forKey: .unreadable) ?? []
            unreadableTotal = try container.decodeIfPresent(Int.self, forKey: .unreadableTotal) ?? unreadable.count
            unreadableInTargets = try container.decodeIfPresent(Int.self, forKey: .unreadableInTargets)
            log = try container.decodeIfPresent(String.self, forKey: .log)
        }
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// python3 を探す。Finder から起動したアプリは PATH が最小限なので、候補を順に確かめる。
    private static func pythonPath() -> String? {
        let candidates = ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// maccleaner パッケージを含むディレクトリ。
    /// 優先順: 環境変数 → アプリ内の Resources/python → 実行ファイルから上へたどった開発用の場所。
    private static func packageDirectory() -> String? {
        let fm = FileManager.default
        func hasPackage(_ dir: URL) -> Bool {
            fm.fileExists(atPath: dir.appendingPathComponent("maccleaner/__init__.py").path)
        }
        if let env = ProcessInfo.processInfo.environment["MACCLEANER_BACKEND_DIR"],
           hasPackage(URL(fileURLWithPath: env)) {
            return env
        }
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("python"), hasPackage(bundled) {
            return bundled.path
        }
        var dir = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        for _ in 0..<8 {
            dir.deleteLastPathComponent()
            if hasPackage(dir) { return dir.path }
        }
        return nil
    }

    /// CLI を実行して標準出力を返す。終了コードは呼び出し側で解釈する。
    private static func run(_ arguments: [String], input: Data? = nil) throws -> (status: Int32, output: Data, error: String) {
        guard let python = pythonPath() else {
            throw Failure(message: "python3 が見つかりません。Xcode のコマンドラインツールか Homebrew の Python を入れてください。")
        }
        guard let package = packageDirectory() else {
            throw Failure(message: "maccleaner 本体が見つかりません。")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: python)
        // -B: アプリ内に __pycache__ を作らない
        process.arguments = ["-B", "-m", "maccleaner"] + arguments
        var env = ProcessInfo.processInfo.environment
        env["PYTHONPATH"] = package
        env["PYTHONIOENCODING"] = "utf-8"
        process.environment = env

        let stdout = Pipe(), stderr = Pipe(), stdin = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = stdin

        // 標準エラーを別スレッドで読み続け、出力が多いときにパイプが詰まって止まるのを防ぐ
        var errorData = Data()
        let errorQueue = DispatchQueue(label: "maccleaner.stderr")
        let errorDone = DispatchSemaphore(value: 0)
        try process.run()
        errorQueue.async {
            errorData = stderr.fileHandleForReading.readDataToEndOfFile()
            errorDone.signal()
        }
        if let input { stdin.fileHandleForWriting.write(input) }
        try? stdin.fileHandleForWriting.close()
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        errorDone.wait()
        return (process.terminationStatus, output, String(decoding: errorData, as: UTF8.self))
    }

    private static func describe(_ error: String, status: Int32) -> String {
        let trimmed = error.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "maccleaner が異常終了しました（終了コード \(status)）" : trimmed
    }

    /// --report を付け、検出した項目に加えて読めなかった場所と実行ログの場所を受け取る
    static func scan(options: ScanOptions) throws -> ScanReport {
        let result = try run(["scan", "--json", "--report"] + options.arguments)
        guard result.status == 0 else { throw Failure(message: describe(result.error, status: result.status)) }
        return try JSONDecoder().decode(ScanReport.self, from: result.output)
    }

    /// 動作ログの一覧（新しい順）と保存先のフォルダ
    static func logs() throws -> RunLogList {
        let result = try run(["logs", "--json"])
        guard result.status == 0 else { throw Failure(message: describe(result.error, status: result.status)) }
        return try JSONDecoder().decode(RunLogList.self, from: result.output)
    }

    /// 選んだパスだけをゴミ箱へ移す。permanent が true なら、ゴミ箱へ移さず完全に消去する。
    /// どちらの場合も CLI 側で再スキャンし、検出されたものだけが対象になる。
    /// options はスキャンのときと同じものを渡す（再スキャンで同じ項目が検出されるように）。
    static func clean(paths: [String], permanent: Bool, options: ScanOptions) throws -> CleanResult {
        let input = try JSONEncoder().encode(paths)
        var arguments = ["clean", "--yes", "--select-stdin", "--json"] + options.arguments
        if permanent { arguments.append("--permanent") }
        let result = try run(arguments, input: input)
        // 一部失敗は終了コード 1 で JSON が返る。JSON が読めないときだけ異常として扱う
        guard let decoded = try? JSONDecoder().decode(CleanResult.self, from: result.output) else {
            throw Failure(message: describe(result.error, status: result.status))
        }
        return decoded
    }
}
