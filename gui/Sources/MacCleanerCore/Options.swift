import Foundation

/// ディスクの種類。外付けとネットワークは、削除の前に注意を促す。
public enum VolumeKind: String, Sendable {
    case builtIn
    case external
    case network

    /// ディスクの性質から種類を決める。分からないときは注意を促す側（外付け）に倒す。
    /// - isLocal: この Mac に直接つながっているか（false ならネットワーク）
    /// - isInternal: 内蔵か
    public static func classify(isLocal: Bool?, isInternal: Bool?) -> VolumeKind {
        if isLocal == false { return .network }
        if isInternal == true { return .builtIn }
        return .external
    }

    /// 一覧に添える短い名前。内蔵は何も付けない
    public var label: String {
        switch self {
        case .builtIn: return ""
        case .external: return "外付け"
        case .network: return "ネットワーク"
        }
    }

    public var needsWarning: Bool { self != .builtIn }
}

/// スキャンの条件のうち、利用者が画面で指定するもの。
public struct ScanOptions: Equatable, Sendable {
    /// この Mac の中（ホームのライブラリと一時フォルダ）を探す種類。CLI のカテゴリ名
    public static let localCategories = ["logs", "temp", "caches", "orphans", "launchagents", "leftovers"]
    /// Mac 特有のファイルを表す CLI のカテゴリ名
    public static let macFilesCategory = "macfiles"

    /// 検出から外すフォルダやディスク
    public var excludes: [String]
    /// Mac 特有のファイル（.DS_Store など）を探す場所として登録したフォルダやディスク
    public var macTargets: [String]
    /// 登録した場所のうち、今回は探さないもの
    public var disabledTargets: Set<String>
    /// この Mac の中を探す種類のうち、今回は探さないもの
    public var disabledCategories: Set<String>

    public init(excludes: [String] = [], macTargets: [String] = [],
                disabledTargets: Set<String> = [], disabledCategories: Set<String> = []) {
        self.excludes = excludes
        self.macTargets = macTargets
        self.disabledTargets = disabledTargets
        self.disabledCategories = disabledCategories
    }

    /// 今回探す、Mac 特有のファイルの場所
    public var enabledTargets: [String] {
        macTargets.filter { !disabledTargets.contains($0) }
    }

    /// 今回探す種類。Mac 特有のファイルは、探す場所が 1 つでもあるときだけ含める
    public var enabledCategories: [String] {
        Self.localCategories.filter { !disabledCategories.contains($0) }
            + (enabledTargets.isEmpty ? [] : [Self.macFilesCategory])
    }

    /// 探す対象が 1 つでもあるか
    public var hasAnythingToScan: Bool { !enabledCategories.isEmpty }

    /// CLI（maccleaner）へ渡す引数。scan と clean で同じものを渡す
    /// （clean は内部で再スキャンし、そこで検出されたものだけを処理するため）。
    public var arguments: [String] {
        // 種類は必ず明示する。CLI は種類の指定がないと「すべて」を探すので、何も選ばれていないときは
        // 探す場所のない macfiles だけを渡し、何も探さないようにする
        let categories = enabledCategories.isEmpty ? [Self.macFilesCategory] : enabledCategories
        return categories.flatMap { ["-c", $0] }
            + excludes.flatMap { ["--exclude", $0] }
            + enabledTargets.flatMap { ["--mac-files-in", $0] }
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

    /// 今回探す場所のうち、今は見つからないもの（取り外したディスクなど）を除いた条件と、除いた場所を返す。
    /// CLI は見つからない場所があると全体を中止するので、スキャンでも削除でも渡す前に除く。
    /// exists は「その場所がフォルダとして存在するか」を答える関数。
    public func droppingMissingTargets(exists: (String) -> Bool) -> (options: ScanOptions, missing: [String]) {
        let missing = enabledTargets.filter { !exists($0) }
        var result = self
        result.macTargets.removeAll { missing.contains($0) }
        return (result, missing)
    }

    /// paths のうち、places のどれかの配下にあるものの数。
    public static func count(_ paths: some Sequence<String>, under places: [String]) -> Int {
        let prefixes = places.map { $0.hasSuffix("/") ? $0 : $0 + "/" }
        return paths.reduce(0) { total, path in
            prefixes.contains { path.hasPrefix($0) } ? total + 1 : total
        }
    }

    /// 表示用に、ホームの配下を ~ で始まる書き方にする。
    public static func display(_ path: String, home: String = NSHomeDirectory()) -> String {
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}
