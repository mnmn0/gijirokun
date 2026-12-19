import SwiftUI

struct SessionListView: View {
    @Environment(AppModel.self) private var model
    @State private var sessionToDelete: Session?

    var body: some View {
        @Bindable var model = model
        let sessions = model.store.sessions(in: model.sidebarSelection, matching: model.searchText)

        List(selection: $model.selectedSessionID) {
            ForEach(sessions) { session in
                SessionRow(session: session)
                    .tag(session.id)
                    .draggable(session.id.uuidString)
                    .contextMenu { menu(for: session) }
            }
        }
        // 表示したあとで加わった行は、題名や登壇者が変わっても高さが作成時のまま固定されてしまう
        // (macOS 26 の List)。行の増減があったら一覧を作り直して、どの行も高さが追従するようにする。
        .id(sessions.map(\.id))
        .overlay {
            if sessions.isEmpty {
                if model.searchText.isEmpty {
                    ContentUnavailableView(
                        "セッションがありません", systemImage: "waveform",
                        description: Text("ツールバーの「録音」で録音を始められます。"))
                } else {
                    ContentUnavailableView.search(text: model.searchText)
                }
            }
        }
        .searchable(text: $model.searchText, prompt: "題名・本文を検索")
        .navigationTitle(model.title(for: model.sidebarSelection))
        .navigationSubtitle("\(sessions.count) 件")
        .onDeleteCommand {
            if let session = model.store.session(model.selectedSessionID), !model.isRecording(session.id) {
                sessionToDelete = session
            }
        }
        .confirmationDialog(
            "「\(sessionToDelete?.title ?? "")」を削除しますか?",
            isPresented: Binding(get: { sessionToDelete != nil }, set: { if !$0 { sessionToDelete = nil } }),
            presenting: sessionToDelete
        ) { session in
            Button("セッションを削除", role: .destructive) { model.deleteSession(session.id) }
            Button("キャンセル", role: .cancel) {}
        } message: { _ in
            Text("文字起こしと要約は元に戻せません。録音とスライドのファイルはゴミ箱に移動します。")
        }
    }

    @ViewBuilder
    private func menu(for session: Session) -> some View {
        Menu("フォルダへ移動") {
            Button("未分類") { model.store.move(sessionID: session.id, to: nil) }
                .disabled(model.store.folder(session.folderID) == nil)
            Divider()
            ForEach(model.store.folders) { folder in
                Button(folder.name) { model.store.move(sessionID: session.id, to: folder.id) }
                    .disabled(session.folderID == folder.id)
            }
        }
        Button("Markdown で書き出す…") { model.exportSession(session.id) }
        Divider()
        Button("セッションを削除…", role: .destructive) { sessionToDelete = session }
            .disabled(model.isRecording(session.id))
    }
}

private struct SessionRow: View {
    @Environment(AppModel.self) private var model
    let session: Session

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if model.isRecording(session.id) {
                    Image(systemName: "record.circle.fill")
                        .foregroundStyle(.red)
                        .symbolEffect(.pulse)
                }
                Text(session.title)
                    .font(.headline)
                    .lineLimit(2)
            }
            HStack(spacing: 6) {
                Text(Format.shortDateTime(session.createdAt))
                if !model.isRecording(session.id) {
                    Text("·")
                    Text(Format.duration(session.duration))
                }
                Text("·")
                Text(session.language.displayName)
                Spacer(minLength: 0)
                if isBusy {
                    ProgressView().controlSize(.mini)
                } else if !session.summary.isEmpty {
                    Image(systemName: "sparkles")
                        .help("要約済み")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if !session.speaker.isEmpty {
                Text(session.speaker)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 3)
    }

    private var isBusy: Bool {
        model.summarizing[session.id] != nil || model.transcribing[session.id] != nil
            || model.correcting[session.id] != nil
            || model.translating.contains(session.id)
    }
}
