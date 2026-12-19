import AppKit
import SwiftUI

struct GijirokunApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel.shared

    var body: some Scene {
        Window("ぎじろくん", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 960, minHeight: 560)
        }
        .defaultSize(width: 1240, height: 780)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(model.recordingPhase == .recording ? "録音を停止" : "録音を開始") {
                    model.toggleRecording()
                }
                .keyboardShortcut("r")
                .disabled(model.recordingPhase == .preparing || model.recordingPhase == .finishing)

                Button("音声ファイルを取り込む…") { model.importAudioFiles() }
                    .keyboardShortcut("i")

                Button("新規フォルダ…") { model.folderEditor = FolderEditor(id: nil, name: "") }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .importExport) {
                Button("セッションを Markdown で書き出す…") {
                    if let id = model.selectedSessionID { model.exportSession(id) }
                }
                .keyboardShortcut("e")
                .disabled(model.selectedSessionID == nil)

                Button("「\(model.title(for: model.sidebarSelection))」をまとめて書き出す…") {
                    model.exportAll(in: model.sidebarSelection)
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// 録音中に終了しても音声ファイルが壊れないよう、録音を止めてから終了する。
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let model = AppModel.shared
        if model.recordingPhase == .idle {
            model.store.saveNow()
            model.backup.backupBeforeQuit()
            return .terminateNow
        }
        Task { @MainActor in
            while model.recordingPhase != .idle {
                if model.recordingPhase == .recording {
                    await model.stopRecording()
                } else {
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            model.store.saveNow()
            model.backup.backupBeforeQuit()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
