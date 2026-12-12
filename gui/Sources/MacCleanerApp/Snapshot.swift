import AppKit

/// 画面確認用の撮影（MACCLEANER_SHOT を付けたときだけ使う。通常の起動では働かない）。
/// 外から screencapture で撮るには画面収録の許可が要るため、アプリ自身が自分のウィンドウを描いて保存する
enum Snapshot {
    /// 見えているウィンドウを <prefix>-<連番>.png に保存し、書き出したパスを返す。
    /// 併せて <prefix>.txt に各画像のファイル名・タイトル・大きさ・シートかどうかを書く
    @MainActor
    static func saveAllWindows(prefix: String) -> [String] {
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
            do {
                try data.write(to: URL(fileURLWithPath: path))
            } catch {
                continue
            }
            paths.append(path)
            let name = (path as NSString).lastPathComponent
            let size = "\(Int(bounds.width))x\(Int(bounds.height))"
            lines.append("\(name)\t\(window.title)\t\(size)\tsheet=\(window.sheetParent != nil)")
        }
        let text = lines.joined(separator: "\n") + "\n"
        try? text.write(toFile: "\(prefix).txt", atomically: true, encoding: .utf8)
        return paths
    }
}
