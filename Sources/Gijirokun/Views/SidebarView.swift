import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @State private var showingEditor = false
    @State private var draftName = ""
    @State private var folderToDelete: SessionFolder?

    var body: some View {
        let selection = Binding<SidebarItem?>(
            get: { model.sidebarSelection },
            set: { if let item = $0 { model.sidebarSelection = item } })

        List(selection: selection) {
            Section("ライブラリ") {
                row("すべてのセッション", systemImage: "tray.full", item: .all)
                row("未分類", systemImage: "tray", item: .unfiled)
                    .dropDestination(for: String.self) { ids, _ in move(ids, to: nil) }
            }
            Section("フォルダ") {
                ForEach(model.store.folders) { folder in
                    row(folder.name, systemImage: "folder", item: .folder(folder.id))
                        .dropDestination(for: String.self) { ids, _ in move(ids, to: folder.id) }
                        .contextMenu {
                            Button("名前を変更…") {
                                model.folderEditor = FolderEditor(id: folder.id, name: folder.name)
                            }
                            Button("まとめて Markdown で書き出す…") {
                                model.exportAll(in: .folder(folder.id))
                            }
                            Divider()
                            Button("フォルダを削除…", role: .destructive) { folderToDelete = folder }
                        }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button {
                    model.folderEditor = FolderEditor(id: nil, name: "")
                } label: {
                    Label("新規フォルダ", systemImage: "plus.circle")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .onChange(of: model.folderEditor) { _, editor in
            draftName = editor?.name ?? ""
            showingEditor = editor != nil
        }
        .alert(model.folderEditor?.id == nil ? "新規フォルダ" : "フォルダ名を変更", isPresented: $showingEditor) {
            TextField("カンファレンス名など", text: $draftName)
            Button("キャンセル", role: .cancel) { model.folderEditor = nil }
            Button(model.folderEditor?.id == nil ? "作成" : "変更") { commitEditor() }
        } message: {
            Text("カンファレンスやイベントごとにセッションをまとめられます。")
        }
        .confirmationDialog(
            "フォルダ「\(folderToDelete?.name ?? "")」を削除しますか?",
            isPresented: Binding(get: { folderToDelete != nil }, set: { if !$0 { folderToDelete = nil } }),
            presenting: folderToDelete
        ) { folder in
            Button("フォルダを削除", role: .destructive) { model.deleteFolder(folder.id) }
            Button("キャンセル", role: .cancel) {}
        } message: { _ in
            Text("中のセッションは削除されず、「未分類」に移動します。")
        }
    }

    private func row(_ title: String, systemImage: String, item: SidebarItem) -> some View {
        Label(title, systemImage: systemImage)
            .badge(model.store.count(in: item))
            .tag(item)
    }

    private func move(_ ids: [String], to folderID: UUID?) {
        for id in ids.compactMap(UUID.init(uuidString:)) where model.store.session(id) != nil {
            model.store.move(sessionID: id, to: folderID)
        }
    }

    private func commitEditor() {
        defer { model.folderEditor = nil }
        guard let editor = model.folderEditor else { return }
        let name = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if let id = editor.id {
            model.store.renameFolder(id, to: name)
        } else {
            let folder = model.store.addFolder(named: name)
            model.sidebarSelection = .folder(folder.id)
        }
    }
}
