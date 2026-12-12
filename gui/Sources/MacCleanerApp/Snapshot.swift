import AppKit

/// 撮影の失敗
enum SnapshotError: LocalizedError {
    /// 書き出せた画像が 1 枚もない
    case noWindows

    var errorDescription: String? {
        switch self {
        case .noWindows: return "保存できるウィンドウがありませんでした"
        }
    }
}

/// 画面確認用の撮影（MACCLEANER_SHOT を付けたときだけ使う。通常の起動では働かない）。
/// 外から screencapture で撮るには画面収録の許可が要るため、アプリ自身が自分のウィンドウを描いて保存する
enum Snapshot {
    /// 見えているウィンドウを <prefix>-<連番>.png に保存し、書き出したパスを返す。
    /// 併せて <prefix>.txt に各画像のファイル名・タイトル・大きさ・シートかどうかを書く。
    /// 書き込みに失敗したら最初のエラーで中断して投げる。1 枚も書き出せなければ SnapshotError.noWindows を投げる
    @MainActor
    static func saveAllWindows(prefix: String) throws -> [String] {
        var paths: [String] = []
        var lines: [String] = []
        // シートや確認の画面も別ウィンドウとして含まれる。小さなもの（補助ウィンドウ等）は除く
        let windows = NSApp.windows.filter {
            $0.isVisible && $0.frame.width >= 200 && $0.frame.height >= 100
        }
        for window in windows {
            // タイトルバーとツールバーも入るよう、枠のビュー（contentView の親）を描く
            guard let view = window.contentView?.superview ?? window.contentView else { continue }
            let bounds = view.bounds
            guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { continue }
            view.cacheDisplay(in: bounds, to: rep)
            guard let data = rep.representation(using: .png, properties: [:]) else { continue }
            let path = "\(prefix)-\(paths.count + 1).png"
            // 描画できないウィンドウは上で飛ばすが、書き込みの失敗（出力先が無い・書けない）は投げる
            try data.write(to: URL(fileURLWithPath: path))
            paths.append(path)
            let name = (path as NSString).lastPathComponent
            let size = "\(Int(bounds.width))x\(Int(bounds.height))"
            lines.append("\(name)\t\(window.title)\t\(size)\tsheet=\(window.sheetParent != nil)")
        }
        if paths.isEmpty { throw SnapshotError.noWindows }
        let text = lines.joined(separator: "\n") + "\n"
        try text.write(toFile: "\(prefix).txt", atomically: true, encoding: .utf8)
        return paths
    }
}
