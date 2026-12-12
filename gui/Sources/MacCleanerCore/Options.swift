import Foundation

/// スキャンの条件のうち、利用者が画面で指定するもの。
public struct ScanOptions: Equatable, Sendable {
    /// 検出から外すフォルダやディスク
    public var excludes: [String]
    /// Mac 特有のファイル（.DS_Store など）を探すフォルダやディスク
    public var macTargets: [String]

    public init(excludes: [String] = [], macTargets: [String] = []) {
        self.excludes = excludes
        self.macTargets = macTargets
    }

    /// CLI（maccleaner）へ渡す引数。scan と clean で同じものを渡す
    /// （clean は内部で再スキャンし、そこで検出されたものだけを処理するため）。
    public var arguments: [String] {
        excludes.flatMap { ["--exclude", $0] } + macTargets.flatMap { ["--mac-files-in", $0] }
    }

    /// 一覧に場所を足す。表記をそろえ（末尾の / や . を除く）、同じ場所は重ねない。
    /// 絶対パスでないものは足さない。
    public static func adding(_ paths: [String], to list: [String]) -> [String] {
        var result = list
        for path in paths {
            let normalized = (path as NSString).standardizingPath
            guard normalized.hasPrefix("/"), !result.contains(normalized) else { continue }
            result.append(normalized)
        }
        return result
    }

    /// 今は見つからない探す場所（取り外したディスクなど）を除いた条件と、除いた場所を返す。
    /// CLI は見つからない場所があると全体を中止するので、スキャンでも削除でも渡す前に除く。
    /// exists は「その場所がフォルダとして存在するか」を答える関数。
    public func droppingMissingTargets(exists: (String) -> Bool) -> (options: ScanOptions, missing: [String]) {
        let missing = macTargets.filter { !exists($0) }
        var result = self
        result.macTargets.removeAll { missing.contains($0) }
        return (result, missing)
    }

    /// 表示用に、ホームの配下を ~ で始まる書き方にする。
    public static func display(_ path: String, home: String = NSHomeDirectory()) -> String {
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}
