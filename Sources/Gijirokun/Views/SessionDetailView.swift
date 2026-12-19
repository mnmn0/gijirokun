import SwiftUI

struct SessionDetailView: View {
    let sessionID: UUID
    @Environment(AppModel.self) private var model

    enum Tab: Hashable { case summary, transcript }
    @State private var tab: Tab = .transcript
    @State private var isEditingSummary = false
    @State private var showingOriginal = false
    @State private var confirmingDelete = false

    var body: some View {
        if let session = model.store.session(sessionID) {
            content(session)
        }
    }

    private func content(_ session: Session) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                SessionHeader(session: session)
                SlidesRow(session: session)
                StatusBanners(session: session)
                if let url = model.store.audioURL(for: session), !model.isRecording(sessionID) {
                    PlayerBar(url: url, fallbackDuration: session.duration)
                }
                HStack {
                    Picker("表示", selection: $tab) {
                        Text("要約").tag(Tab.summary)
                        Text("文字起こし").tag(Tab.transcript)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()

                    Spacer()

                    if tab == .summary, !session.summary.isEmpty {
                        if let date = session.summarizedAt {
                            Text("\(Format.shortDateTime(date)) に要約")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Toggle("編集", isOn: $isEditingSummary)
                            .toggleStyle(.button)
                    }
                    if tab == .transcript, session.hasCorrections {
                        Label("Codex で補正済み", systemImage: "wand.and.stars")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Toggle("補正前を表示", isOn: $showingOriginal)
                            .toggleStyle(.button)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)

            Divider()

            // 残りの領域いっぱいに広げる。「まだ要約がありません」などの案内が左上に寄らず、中央に来る。
            Group {
                switch tab {
                case .summary: summaryTab(session)
                case .transcript:
                    TranscriptView(session: session, showingOriginal: showingOriginal && session.hasCorrections)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { tab = session.summary.isEmpty ? .transcript : .summary }
        .onChange(of: session.summarizedAt) { tab = .summary }
        .toolbar { toolbar(session) }
        .confirmationDialog("「\(session.title)」を削除しますか?", isPresented: $confirmingDelete) {
            Button("セッションを削除", role: .destructive) { model.deleteSession(sessionID) }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("文字起こしと要約は元に戻せません。録音とスライドのファイルはゴミ箱に移動します。")
        }
    }

    // MARK: - 要約

    @ViewBuilder
    private func summaryTab(_ session: Session) -> some View {
        if session.summary.isEmpty, model.summarizing[sessionID] != nil {
            // 要約の作成中は「まだありません」ではなく、進行中であることを見せる。
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                Text("要約を作成しています…")
                    .font(.title2.bold())
                    .foregroundStyle(.secondary)
                Text("終わると、ここに表示されます。長いセッションでは数分かかることがあります。")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
        } else if session.summary.isEmpty {
            ContentUnavailableView {
                Label("まだ要約がありません", systemImage: "sparkles")
            } description: {
                Text(
                    session.hasTranscript
                        ? "Codex がセッションの概要・要点・キーワード・学びを日本語でまとめます。PDF のスライドを紐付けておくと、その内容も使います。"
                        : "文字起こしができると要約できます。")
            } actions: {
                Button("Codex で要約する") { model.summarize(sessionID) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSummarize(session))
            }
        } else if isEditingSummary {
            TextEditor(
                text: Binding(
                    get: { session.summary },
                    set: { text in model.store.update(sessionID) { $0.summary = text } })
            )
            .font(.body.monospaced())
            .scrollContentBackground(.hidden)
            .padding(14)
        } else {
            ScrollView {
                MarkdownView(markdown: session.summary)
                    .frame(maxWidth: 780, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 24)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func canSummarize(_ session: Session) -> Bool {
        session.hasTranscript && model.summarizing[sessionID] == nil && !model.isRecording(sessionID)
            && model.transcribing[sessionID] == nil && model.correcting[sessionID] == nil
    }

    private func canCorrect(_ session: Session) -> Bool {
        session.hasTranscript && model.correcting[sessionID] == nil && !model.isRecording(sessionID)
            && model.transcribing[sessionID] == nil && model.summarizing[sessionID] == nil
    }

    // MARK: - ツールバー

    @ToolbarContentBuilder
    private func toolbar(_ session: Session) -> some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                model.correctTranscript(sessionID)
            } label: {
                Label(session.hasCorrections ? "再補正" : "補正", systemImage: "wand.and.stars")
            }
            .labelStyle(.titleAndIcon)
            .disabled(!canCorrect(session))
            .help("Codex で文字起こしの誤認識を文脈から直す")

            Button {
                model.summarize(sessionID)
            } label: {
                Label(session.summary.isEmpty ? "要約" : "再要約", systemImage: "sparkles")
            }
            .labelStyle(.titleAndIcon)
            .disabled(!canSummarize(session))
            .help("Codex でセッションを要約")

            Button {
                model.exportSession(sessionID)
            } label: {
                Label("書き出す", systemImage: "square.and.arrow.up")
            }
            .help("Markdown で書き出す (⌘E)")

            Menu {
                let audioURL = model.store.audioURL(for: session)
                Menu("文字起こしをやり直す") {
                    ForEach(SpokenLanguage.allCases) { language in
                        Button("\(language.displayName)として認識") {
                            model.transcribe(sessionID, language: language)
                        }
                    }
                }
                .disabled(audioURL == nil || model.isRecording(sessionID) || model.transcribing[sessionID] != nil)

                Button("補正前の文字起こしに戻す") { model.revertCorrection(sessionID) }
                    .disabled(!session.hasCorrections || model.correcting[sessionID] != nil)

                if session.language.needsTranslation {
                    Button("日本語訳を作り直す") { model.translate(sessionID, redo: true) }
                        .disabled(!session.hasTranscript || model.isRecording(sessionID))
                }
                Divider()
                Button("文字起こしをコピー") { model.copyToPasteboard(model.transcriptForCopy(session)) }
                    .disabled(!session.hasTranscript)
                Button("要約をコピー") { model.copyToPasteboard(session.summary) }
                    .disabled(session.summary.isEmpty)
                Button("録音ファイルを Finder で表示") {
                    if let audioURL { NSWorkspace.shared.activateFileViewerSelecting([audioURL]) }
                }
                .disabled(audioURL == nil)
                Divider()
                Button("セッションを削除…", role: .destructive) { confirmingDelete = true }
                    .disabled(model.isRecording(sessionID))
            } label: {
                Label("その他", systemImage: "ellipsis.circle")
            }
        }
    }
}

// MARK: - 見出し

private struct SessionHeader: View {
    @Environment(AppModel.self) private var model
    let session: Session

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(
                "題名",
                text: Binding(
                    get: { session.title },
                    set: { title in
                        guard title != session.title else { return }
                        model.store.update(session.id) {
                            $0.title = title
                            $0.titleIsAuto = false
                        }
                    })
            )
            .textFieldStyle(.plain)
            .font(.title.bold())

            HStack(spacing: 14) {
                Label(Format.dateTime(session.createdAt), systemImage: "calendar")
                if !model.isRecording(session.id) {
                    Label(Format.duration(session.duration), systemImage: "clock")
                }
                Label(session.language.displayName, systemImage: "globe")

                Menu {
                    Button("未分類") { model.store.move(sessionID: session.id, to: nil) }
                    Divider()
                    ForEach(model.store.folders) { folder in
                        Button(folder.name) { model.store.move(sessionID: session.id, to: folder.id) }
                    }
                } label: {
                    Label(model.store.folder(session.folderID)?.name ?? "未分類", systemImage: "folder")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                HStack(spacing: 4) {
                    Image(systemName: "person")
                    TextField(
                        "登壇者",
                        text: Binding(
                            get: { session.speaker },
                            set: { speaker in model.store.update(session.id) { $0.speaker = speaker } })
                    )
                    .textFieldStyle(.plain)
                    .frame(minWidth: 80, maxWidth: 220)
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }
}

// MARK: - スライド

private struct SlidesRow: View {
    @Environment(AppModel.self) private var model
    let session: Session
    @State private var showingURLForm = false
    @State private var urlText = ""
    @State private var urlTitle = ""
    @State private var urlIsInvalid = false

    var body: some View {
        HStack(spacing: 8) {
            Label("スライド", systemImage: "rectangle.on.rectangle")
                .font(.callout)
                .foregroundStyle(.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(session.slides) { slide in
                        Button {
                            model.openSlide(slide, in: session.id)
                        } label: {
                            Label(slide.title, systemImage: slide.kind == .file ? "doc.richtext" : "link")
                                .lineLimit(1)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help(slide.kind == .url ? slide.location : slide.title)
                        .contextMenu {
                            Button("開く") { model.openSlide(slide, in: session.id) }
                            if slide.kind == .file, let url = model.store.url(for: slide, in: session.id) {
                                Button("Finder で表示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                            } else if slide.kind == .url {
                                Button("URL をコピー") { model.copyToPasteboard(slide.location) }
                            }
                            Divider()
                            Button("紐付けを外す", role: .destructive) {
                                model.store.removeSlide(slide.id, from: session.id)
                            }
                        }
                    }

                    Menu {
                        Button("ファイルを選ぶ…") { model.addSlideFiles(to: session.id) }
                        Button("URL を追加…") {
                            urlText = ""
                            urlTitle = ""
                            urlIsInvalid = false
                            showingURLForm = true
                        }
                    } label: {
                        Label(session.slides.isEmpty ? "スライドを紐付ける" : "追加", systemImage: "plus")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .controlSize(.small)
                }
            }
        }
        .popover(isPresented: $showingURLForm, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text("スライドの URL を追加")
                    .font(.headline)
                TextField("https://speakerdeck.com/…", text: $urlText)
                    .onSubmit(addURL)
                TextField("表示名(省略可)", text: $urlTitle)
                    .onSubmit(addURL)
                if urlIsInvalid {
                    Text("http または https の URL を入力してください。")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                HStack {
                    Spacer()
                    Button("キャンセル") { showingURLForm = false }
                        .keyboardShortcut(.cancelAction)
                    Button("追加", action: addURL)
                        .keyboardShortcut(.defaultAction)
                        .disabled(urlText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .textFieldStyle(.roundedBorder)
            .padding(16)
            .frame(width: 380)
        }
    }

    private func addURL() {
        if model.addSlideURL(urlText, title: urlTitle, to: session.id) {
            showingURLForm = false
        } else {
            urlIsInvalid = true
        }
    }
}

// MARK: - 進行状況

private struct StatusBanners: View {
    @Environment(AppModel.self) private var model
    let session: Session

    var body: some View {
        let id = session.id
        VStack(alignment: .leading, spacing: 8) {
            if model.isRecording(id) {
                recordingBanner
            }
            if let progress = model.transcribing[id] {
                banner {
                    ProgressView(value: progress)
                        .frame(width: 140)
                    Text("文字起こし中… \(Int(progress * 100))%")
                    Spacer()
                    Button("中止") { model.cancelTranscription(id) }
                }
            }
            if let status = model.correcting[id] {
                banner {
                    ProgressView().controlSize(.small)
                    Text("文字起こしを補正中: \(status)")
                        .lineLimit(1)
                    Spacer()
                    Button("中止") { model.cancelCorrection(id) }
                }
            }
            if model.translating.contains(id) {
                banner {
                    ProgressView().controlSize(.small)
                    Text("日本語に翻訳中…")
                    Spacer()
                }
            }
            if let status = model.summarizing[id] {
                banner {
                    ProgressView().controlSize(.small)
                    Text("要約中: \(status)")
                        .lineLimit(1)
                    Spacer()
                    Button("中止") { model.cancelSummary(id) }
                }
            }
        }
    }

    @ViewBuilder
    private var recordingBanner: some View {
        switch model.recordingPhase {
        case .preparing:
            banner {
                ProgressView().controlSize(.small)
                if let progress = model.modelDownloadProgress, progress < 1 {
                    Text("音声認識モデルをダウンロード中… \(Int(progress * 100))%")
                } else {
                    Text("音声認識を準備中…")
                }
                Spacer()
            }
        case .recording:
            banner(tint: .red) {
                Image(systemName: "record.circle.fill")
                    .foregroundStyle(.red)
                    .symbolEffect(.pulse)
                Text("録音中")
                    .fontWeight(.semibold)
                ElapsedTimeText(since: model.recordingStartedAt ?? Date())
                LevelMeter(level: model.inputLevel)
                    .frame(width: 120, height: 6)
                Spacer()
                Button("停止") { Task { await model.stopRecording() } }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
            }
        case .finishing:
            banner {
                ProgressView().controlSize(.small)
                Text("残りの文字起こしを仕上げています…")
                Spacer()
            }
        case .idle:
            EmptyView()
        }
    }

    private func banner(tint: Color = .secondary, @ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 10, content: content)
            .font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct LevelMeter: View {
    let level: Float

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(level > 0.9 ? Color.orange : Color.green)
                    .frame(width: max(0, proxy.size.width * CGFloat(level)))
                    .animation(.linear(duration: 0.1), value: level)
            }
        }
        .help("マイクの入力レベル")
    }
}

// MARK: - 再生

private struct PlayerBar: View {
    @Environment(AppModel.self) private var model
    let url: URL
    let fallbackDuration: TimeInterval

    var body: some View {
        let player = model.player
        let isLoaded = player.loadedURL == url
        let duration = isLoaded && player.duration > 0 ? player.duration : max(fallbackDuration, 1)
        let current = isLoaded ? player.currentTime : 0

        HStack(spacing: 10) {
            Button {
                player.toggle(url)
            } label: {
                Image(systemName: isLoaded && player.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 16)
            }
            .buttonStyle(.borderless)
            .help(isLoaded && player.isPlaying ? "一時停止" : "録音を再生")

            Text(Format.timestamp(current))
                .monospacedDigit()
            Slider(
                value: Binding(get: { min(current, duration) }, set: { player.seek(url, to: $0) }),
                in: 0...duration
            )
            .controlSize(.small)
            Text(Format.timestamp(duration))
                .monospacedDigit()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

// MARK: - 文字起こし

private struct TranscriptView: View {
    @Environment(AppModel.self) private var model
    let session: Session
    var showingOriginal = false

    var body: some View {
        let isRecording = model.isRecording(session.id)
        let audioURL = isRecording ? nil : model.store.audioURL(for: session)

        if session.segments.isEmpty, !isRecording, model.transcribing[session.id] == nil {
            ContentUnavailableView {
                Label("文字起こしがありません", systemImage: "text.alignleft")
            } description: {
                Text("音声が認識されませんでした。言語が合っているか確認してください。")
            } actions: {
                if audioURL != nil {
                    ForEach(SpokenLanguage.allCases) { language in
                        Button("\(language.displayName)として文字起こしする") {
                            model.transcribe(session.id, language: language)
                        }
                    }
                }
            }
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(session.segments) { segment in
                            SegmentRow(segment: segment, showingOriginal: showingOriginal, canPlay: audioURL != nil) {
                                if let audioURL { model.player.play(audioURL, from: segment.start) }
                            }
                        }
                        if isRecording {
                            Text(model.volatileText.isEmpty ? "…" : model.volatileText)
                                .foregroundStyle(.tertiary)
                                .padding(.leading, 66)
                        }
                        Color.clear
                            .frame(height: 1)
                            .id("bottom")
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
                    .frame(maxWidth: 860, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: session.segments.count) {
                    if isRecording { proxy.scrollTo("bottom", anchor: .bottom) }
                }
                .onChange(of: model.volatileText) {
                    if isRecording { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
        }
    }
}

private struct SegmentRow: View {
    let segment: TranscriptSegment
    var showingOriginal = false
    let canPlay: Bool
    let play: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Button(action: play) {
                Text(Format.timestamp(segment.start))
                    .font(.caption.monospacedDigit())
            }
            .buttonStyle(.plain)
            .foregroundStyle(canPlay ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            .disabled(!canPlay)
            .frame(width: 56, alignment: .leading)
            .help(canPlay ? "ここから再生" : "")

            VStack(alignment: .leading, spacing: 5) {
                let text = showingOriginal ? (segment.originalText ?? segment.text) : segment.text
                if let translation = segment.translation, !translation.isEmpty {
                    // 英語セッションは原文を控えめに、日本語訳を本文として見せる。
                    Text(text)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text(translation)
                } else {
                    Text(text)
                }
            }
            .lineSpacing(3)
            .textSelection(.enabled)
        }
    }
}
