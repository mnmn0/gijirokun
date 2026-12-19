import SwiftUI

struct SettingsView: View {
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
        }
        .formStyle(.grouped)
        .frame(width: 540)
        .fixedSize(horizontal: false, vertical: true)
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
}
