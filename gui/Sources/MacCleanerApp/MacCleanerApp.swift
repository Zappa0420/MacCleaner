import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // .app にまとめず実行ファイルを直接起動した場合（開発時）だけ、通常のアプリとして前面に出す。
        // .app から起動したときは、ほかのアプリの操作を邪魔しないよう前面へ割り込まない
        if !Bundle.main.bundlePath.hasSuffix(".app") {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct MacCleanerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup("MacCleaner") {
            ContentView().frame(minWidth: 980, minHeight: 540)
        }
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}
