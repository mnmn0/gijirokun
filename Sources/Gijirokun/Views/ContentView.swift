import SwiftUI
import Translation

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(SettingsKey.language) private var language = SpokenLanguage.japanese.rawValue

    var body: some View {
        @Bindable var model = model

        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 320)
        } content: {
            SessionListView()
                .navigationSplitViewColumnWidth(min: 260, ideal: 300, max: 440)
        } detail: {
            if let id = model.selectedSessionID, model.store.session(id) != nil {
                SessionDetailView(sessionID: id)
                    .id(id)
            } else {
                ContentUnavailableView {
                    Label("セッションを選択", systemImage: "waveform")
                } description: {
                    Text("録音を始めるか、一覧からセッションを選んでください。")
                } actions: {
                    Button("録音を開始") { model.startRecording() }
                        .disabled(model.recordingPhase != .idle)
                    Button("音声ファイルを取り込む…") { model.importAudioFiles() }
                }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Picker("言語", selection: $language) {
                    ForEach(SpokenLanguage.allCases) { language in
                        Text(language.displayName).tag(language.rawValue)
                    }
                }
                .pickerStyle(.menu)
                .disabled(model.recordingPhase != .idle)
                .help("録音・取り込みで認識する言語")

                RecordButton()
            }
        }
        .alert(
            model.alert?.title ?? "",
            isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } }),
            presenting: model.alert
        ) { _ in
            Button("OK") {}
        } message: { alert in
            Text(alert.detail)
        }
        // 翻訳モデルが未導入のときは、システムのダウンロード確認を出す。
        .translationTask(model.translationDownload) { session in
            await model.completeTranslationDownload(using: session)
        }
    }
}

/// ツールバーの録音ボタン。録音中は経過時間を表示する。
struct RecordButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.recordingPhase {
        case .idle:
            Button {
                model.startRecording()
            } label: {
                Label("録音", systemImage: "record.circle")
            }
            .labelStyle(.titleAndIcon)
            .tint(.red)
            .help("録音を開始 (⌘R)")
        case .preparing:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("準備中")
            }
            .padding(.horizontal, 6)
        case .recording:
            Button {
                Task { await model.stopRecording() }
            } label: {
                Label {
                    ElapsedTimeText(since: model.recordingStartedAt ?? Date())
                } icon: {
                    Image(systemName: "stop.circle.fill")
                }
            }
            .labelStyle(.titleAndIcon)
            .tint(.red)
            .help("録音を停止 (⌘R)")
        case .finishing:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("仕上げ中")
            }
            .padding(.horizontal, 6)
        }
    }
}

struct ElapsedTimeText: View {
    let since: Date

    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { context in
            Text(Format.timestamp(context.date.timeIntervalSince(since)))
                .monospacedDigit()
        }
    }
}
