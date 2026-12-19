import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(SettingsKey.backupEnabled) private var backupEnabled = false
    @AppStorage(SettingsKey.backupFolder) private var backupFolder = ""
    @State private var showingRestore = false
    @AppStorage(SettingsKey.language) private var language = SpokenLanguage.japanese.rawValue
    @AppStorage(SettingsKey.autoTranslate) private var autoTranslate = true
    @AppStorage(SettingsKey.autoSummarize) private var autoSummarize = false
    @AppStorage(SettingsKey.autoCorrect) private var autoCorrect = false
    @AppStorage(SettingsKey.discardAudio) private var discardAudio = true
    @AppStorage(SettingsKey.codexModel) private var codexModel = ""
    @AppStorage(SettingsKey.nodePath) private var nodePath = ""
    @AppStorage(SettingsKey.extraInstructions) private var extraInstructions = ""
    @State private var nodeStatus = "確認中…"

    var body: some View {
        Form {
            Section("文字起こし") {
                Picker("録音・取り込みの言語", selection: $language) {
                    ForEach(SpokenLanguage.allCases) { language in
                        Text(language.displayName).tag(language.rawValue)
                    }
                }
                Toggle("英語のセッションに日本語訳を付ける", isOn: $autoTranslate)
                Text("文字起こしと翻訳は、この Mac の中だけで処理されます。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("文字起こしが済んだら録音を自動で消す", isOn: $discardAudio)
                Text("消した録音はゴミ箱に入らず、再生と文字起こしのやり直しはできなくなります。何も認識できなかったときは消しません。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("補正と要約(Codex)") {
                Toggle("録音・取り込みが終わったら自動で文字起こしを補正する", isOn: $autoCorrect)
                Toggle("録音・取り込みが終わったら自動で要約する", isOn: $autoSummarize)
                TextField("モデル", text: $codexModel, prompt: Text("Codex の既定のモデル"))
                TextField("node の場所", text: $nodePath, prompt: Text("自動で探す"))
                Text(nodeStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                VStack(alignment: .leading, spacing: 4) {
                    Text("要約への追加の指示")
                    TextEditor(text: $extraInstructions)
                        .font(.body)
                        .frame(height: 80)
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(.quaternary))
                    Text("例: 「iOS 開発者向けに、実装上の注意点を厚めに」")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text("補正と要約のときは、文字起こしの全文を Codex(OpenAI)へ送信します。紐付けた PDF スライドの文字も、表記の手がかりと要約の資料として送ります。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("バックアップ") {
                Toggle("ライブラリを自動でバックアップする", isOn: $backupEnabled)
                LabeledContent("保存先") {
                    HStack(spacing: 8) {
                        Text(backupLocation)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(model.backup.destination == nil ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                        Button("変更…") { chooseBackupFolder() }
                        if !backupFolder.isEmpty {
                            Button("既定に戻す") { backupFolder = "" }
                        }
                    }
                }
                LabeledContent("状態") {
                    Text(backupStatus)
                        .foregroundStyle(model.backup.lastError == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                        .multilineTextAlignment(.trailing)
                }
                HStack {
                    Button("今すぐバックアップ") { Task { await model.backup.backupNow() } }
                        .disabled(!backupEnabled || model.backup.isRunning)
                    Button("バックアップから復元…") { showingRestore = true }
                        .disabled(model.backup.destination == nil)
                }
                Text("文字起こし・要約と、紐付けたスライドのファイルを保存先へコピーします(録音は含みません)。録音・補正・要約が終わったときと終了時に取り、編集が続いている間は 5 分おきに取ります。古い世代は自動で整理します。iCloud Drive を保存先にすると、内容は Apple のサーバーに保存されます。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 540)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: backupEnabled) { _, enabled in
            if enabled { Task { await model.backup.backupNow() } }
        }
        .onChange(of: backupFolder) {
            if backupEnabled { Task { await model.backup.backupNow() } }
        }
        .sheet(isPresented: $showingRestore) {
            BackupRestoreSheet()
                .environment(model)
        }
        .task(id: nodePath) {
            if let node = await NodeLocator.locate(override: nodePath) {
                nodeStatus = "使用する node: \(node.path)"
            } else {
                nodeStatus = nodePath.isEmpty
                    ? "node が見つかりません。Node.js を入れるか、場所を指定してください。"
                    : "指定した場所に実行できる node がありません。"
            }
        }
    }

    private var backupLocation: String {
        // backupFolder を読むことで、保存先を変えたときに表示が更新される。
        _ = backupFolder
        guard let destination = model.backup.destination else { return "iCloud Drive が見つかりません" }
        return LibraryBackup.displayPath(destination)
    }

    private var backupStatus: String {
        if model.backup.isRunning { return "バックアップ中…" }
        if let error = model.backup.lastError { return error }
        if let date = model.backup.lastBackupAt { return "最後のバックアップ: \(Format.dateTime(date))" }
        return backupEnabled ? "まだバックアップしていません" : "オフ"
    }

    private func chooseBackupFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "ここに保存"
        panel.message = "バックアップを置くフォルダを選んでください。"
        panel.directoryURL = model.backup.destination?.deletingLastPathComponent() ?? LibraryBackup.iCloudDriveURL
        if panel.runModal() == .OK, let url = panel.url {
            backupFolder = url.path
        }
    }
}

/// バックアップの世代を選んで、ライブラリを戻す。
private struct BackupRestoreSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var generations: [(generation: LibraryBackup.Generation, sessions: Int?)]?
    @State private var selection: LibraryBackup.Generation?
    @State private var confirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("バックアップから復元")
                .font(.headline)
            Text("戻したい時点を選んでください。いまのライブラリは消さず、別名のファイルとして残します。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Group {
                if let generations {
                    if generations.isEmpty {
                        ContentUnavailableView(
                            "バックアップがありません", systemImage: "externaldrive.badge.questionmark",
                            description: Text("保存先にまだ控えがありません。"))
                    } else {
                        List(generations, id: \.generation, selection: $selection) { item in
                            HStack {
                                Text(Format.dateTime(item.generation.date))
                                Spacer()
                                Text(item.sessions.map { "セッション \($0) 件" } ?? "読めません")
                                    .foregroundStyle(.secondary)
                            }
                            .tag(item.generation)
                        }
                    }
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(height: 260)

            HStack {
                Spacer()
                Button("キャンセル", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("復元…") { confirming = true }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selection == nil || !model.isIdle)
            }
        }
        .padding(20)
        .frame(width: 460)
        .task { generations = await model.backup.generations() }
        .confirmationDialog(
            "いまのライブラリを、\(selection.map { Format.dateTime($0.date) } ?? "") の控えに置き換えますか?",
            isPresented: $confirming
        ) {
            Button("置き換える", role: .destructive) {
                if let selection { model.restoreBackup(selection) }
                dismiss()
            }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("その時点より後に録音・編集した内容は一覧から消えます。いまの内容は別名のファイルとして残るので、あとで戻せます。")
        }
    }
}
