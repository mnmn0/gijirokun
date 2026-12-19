import AVFoundation
import Foundation
import SwiftUI

@main
enum Main {
    static func main() {
        // Codex のヘルパーが先に終了しても、パイプへの書き込みでアプリごと落ちないようにする。
        signal(SIGPIPE, SIG_IGN)

        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.first == "--render-markdown", arguments.count == 3 {
            // 開発用: 要約の表示(Markdown)を画像にして見た目を確かめる。
            //   Gijirokun --render-markdown <入力.md> <出力.png>
            Task { @MainActor in
                exit(SelfCheck.renderMarkdown(from: arguments[1], to: arguments[2]) ? 0 : 1)
            }
            dispatchMain()
        }
        if arguments.first == "--render-list", arguments.count == 2 {
            // 開発用: セッション一覧を画面外のウインドウに描き、題名を変える前後を PNG にする。
            //   GIJIROKUN_DATA_DIR=<試験用の保存先> Gijirokun --render-list <出力の接頭辞>
            let application = NSApplication.shared
            application.setActivationPolicy(.accessory)
            Task { @MainActor in
                exit(await SelfCheck.renderList(to: arguments[1]) ? 0 : 1)
            }
            application.run()
        }
        if arguments.first == "--render-detail", arguments.count == 2 {
            // 開発用: セッションの詳細(要約タブ)を画面外のウインドウに描いて PNG にする。
            //   GIJIROKUN_DATA_DIR=<試験用の保存先> Gijirokun --render-detail <出力の接頭辞>
            let application = NSApplication.shared
            application.setActivationPolicy(.accessory)
            Task { @MainActor in
                exit(await SelfCheck.renderDetail(to: arguments[1]) ? 0 : 1)
            }
            application.run()
        }
        if arguments.first == "--check-backup", arguments.count == 2 {
            // 開発用: バックアップと復元を、試験用のフォルダだけで通す。設定画面も PNG にする。
            //   GIJIROKUN_DATA_DIR=<試験用の保存先> GIJIROKUN_BACKUP_DIR=<試験用の控え> Gijirokun --check-backup <出力の接頭辞>
            let application = NSApplication.shared
            application.setActivationPolicy(.accessory)
            Task { @MainActor in
                exit(await SelfCheck.checkBackup(prefix: arguments[1]) ? 0 : 1)
            }
            application.run()
        }
        if arguments.first == "--check" {
            // 開発用: 画面を出さずに、音声ファイルの文字起こし → 翻訳 → 要約 → Markdown を通しで試す。
            //   Gijirokun --check <音声ファイル> <ja-JP|en-US> [--summarize | --live | --app]
            Task { @MainActor in
                let ok = await SelfCheck.run(Array(arguments.dropFirst()))
                exit(ok ? 0 : 1)
            }
            dispatchMain()
        }
        GijirokunApp.main()
    }
}

@MainActor
enum SelfCheck {
    static func run(_ arguments: [String]) async -> Bool {
        guard arguments.count >= 2, let language = SpokenLanguage(rawValue: arguments[1]) else {
            print("使い方: Gijirokun --check <音声ファイル> <ja-JP|en-US> [--summarize | --live | --app [--slide <PDF>]]")
            return false
        }
        let url = URL(fileURLWithPath: arguments[0])
        if arguments.contains("--live") { return await runLive(url: url, language: language) }
        if arguments.contains("--app") {
            // --slide <PDF> を付けると、補正の前にスライドとして紐付ける。
            let slide = arguments.firstIndex(of: "--slide").flatMap { index in
                arguments.indices.contains(index + 1) ? URL(fileURLWithPath: arguments[index + 1]) : nil
            }
            return await runApp(url: url, language: language, slide: slide)
        }
        let collected = Collector()
        do {
            try await FileTranscriber.transcribe(
                url: url, language: language,
                onDownloadProgress: { print(String(format: "モデルを準備中 %.0f%%", $0 * 100)) },
                onEvent: { event in
                    if case .final(let start, let text) = event { collected.append(start: start, text: text) }
                })
            var session = Session(title: url.deletingPathExtension().lastPathComponent)
            session.language = language
            session.segments = collected.segments
            session.duration = try FileTranscriber.duration(of: url)
            guard session.hasTranscript else {
                print("失敗: 何も認識できませんでした")
                return false
            }

            if language.needsTranslation {
                print("翻訳モデル: \(await Translator.readiness(for: language))")
                let groups = SentenceGrouper.groups(for: session.segments)
                let translations = try await Translator().translate(groups.map(\.text), from: language)
                for (group, translation) in zip(groups, translations) {
                    guard let last = group.segmentIDs.last,
                        let index = session.segments.firstIndex(where: { $0.id == last })
                    else { continue }
                    session.segments[index].translation = translation
                }
            }

            if arguments.contains("--summarize") {
                let result = try await CodexSummarizer.summarize(
                    session: session, folderName: "動作確認", options: .init(),
                    onProgress: { print("Codex: \($0)") })
                session.summary = result.markdown
                if !result.title.isEmpty { session.title = result.title }
            }

            print(MarkdownExporter.markdown(for: session, folderName: "動作確認"))
            return true
        } catch {
            print("失敗: \(error.localizedDescription) (\(error))")
            return false
        }
    }

    static func renderMarkdown(from input: String, to output: String) -> Bool {
        guard let markdown = try? String(contentsOfFile: input, encoding: .utf8) else { return false }
        let view = MarkdownView(markdown: markdown)
            .frame(width: 780, alignment: .leading)
            .padding(24)
            .background(Color.white)
            .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
            let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        else { return false }
        return (try? png.write(to: URL(fileURLWithPath: output))) != nil
    }

    /// 一覧の行の高さが、表示したあとの題名や登壇者の変更に追従するかを確かめる。
    /// 本番と同じ 3 列の画面を画面外のウインドウに作り、行の枠と中身の高さを数値で出す。
    static func renderList(to prefix: String) async -> Bool {
        guard ProcessInfo.processInfo.environment["GIJIROKUN_DATA_DIR"]?.isEmpty == false else {
            print("--render-list には GIJIROKUN_DATA_DIR(試験用の保存先)の指定が必要です")
            return false
        }
        let model = AppModel()
        for title in ["二行になるくらい長い題名を付けたセッションの見え方を確かめるための題名 ~ その 1 ~", "短い題名のセッション"] {
            var session = Session(title: title)
            session.duration = 936
            session.speaker = "登壇 太郎"
            model.store.add(session)
        }
        let target = Session(title: "新しいセッション")

        let host = NSHostingView(
            rootView: ContentView().environment(model).environment(\.colorScheme, .light))
        let window = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: 1240, height: 780),
            styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()

        func tables(in view: NSView) -> [NSTableView] {
            var found = (view as? NSTableView).map { [$0] } ?? []
            for child in view.subviews { found += tables(in: child) }
            return found
        }

        /// 行の枠より中身が大きければ、見切れている。
        func report(_ name: String) async -> Bool {
            try? await Task.sleep(for: .milliseconds(900))
            host.layoutSubtreeIfNeeded()
            var clipped = false
            // サイドバー(左端)の一覧は除く。
            for table in tables(in: host) {
                guard let origin = table.superview?.convert(table.frame.origin, to: nil), origin.x > 150 else { continue }
                print("[\(name)] \(type(of: table)) 行数 \(table.numberOfRows) / 表示範囲 y=\(Int(table.visibleRect.minY)) 高さ \(Int(table.visibleRect.height))")
                for row in 0..<table.numberOfRows {
                    let rect = table.rect(ofRow: row)
                    let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false)
                    let content = cell?.fittingSize.height ?? -1
                    let mark = content > rect.height + 0.5 ? "  ← 見切れ" : ""
                    if content > rect.height + 0.5 { clipped = true }
                    print(String(format: "   行%d: 枠 y=%.0f 高さ %.1f / 中身 %.1f%@", row, rect.minY, rect.height, content, mark))
                }
            }
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: "\(prefix)-\(name).png"))
            }
            return !clipped
        }

        // 実際の使い方に合わせる: 一覧を表示したあとで録音中の行が加わり、録音中に題名を 1 文字ずつ打ち込む。
        var ok = await report("0-initial")
        model.store.add(target)
        model.selectedSessionID = target.id
        model.debugMarkRecording(target.id)
        ok = await report("1-recording") && ok
        var typed = ""
        for character in "録音しながら打ち込んだ長い題名〜一覧で二行に折り返して末尾が省略されるくらいの長さにしたもの〜" {
            typed.append(character)
            let title = typed
            model.store.update(target.id) { $0.title = title }
            try? await Task.sleep(for: .milliseconds(40))
        }
        ok = await report("2-long-title") && ok
        model.store.update(target.id) { $0.speaker = "登壇 花子" }
        ok = await report("3-speaker") && ok
        model.selectedSessionID = nil
        ok = await report("4-deselected") && ok
        model.debugMarkRecording(nil)
        ok = await report("5-stopped") && ok
        // 前からあった行の題名を伸ばした場合も見る。
        if let existing = model.store.sessions(in: .all).first(where: { $0.title == "短い題名のセッション" }) {
            model.store.update(existing.id) { $0.title = "短い題名だったセッションの題名を、あとから 2 行になるまで長くした場合" }
            ok = await report("6-existing-row") && ok
        }
        print(ok ? "見切れなし" : "見切れあり")
        return ok
    }

    /// 要約タブの 3 つの状態(まだ無い・作成中・ある)を、本番と同じ 3 列の画面で PNG にする。
    static func renderDetail(to prefix: String) async -> Bool {
        guard ProcessInfo.processInfo.environment["GIJIROKUN_DATA_DIR"]?.isEmpty == false else {
            print("--render-detail には GIJIROKUN_DATA_DIR(試験用の保存先)の指定が必要です")
            return false
        }
        let model = AppModel()
        var session = Session(title: "詳細画面の見出しに収まりきらないくらい長い題名を付けたセッションの見え方を確かめる")
        session.duration = 1184
        session.speaker = "登壇 太郎"
        session.segments = [TranscriptSegment(start: 0, text: "本日はお集まりいただきありがとうございます。")]
        model.store.add(session)
        model.selectedSessionID = session.id

        let host = NSHostingView(
            rootView: ContentView().environment(model).environment(\.colorScheme, .light))
        let window = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: 1240, height: 780),
            styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()

        func segmentedControls(in view: NSView) -> [NSSegmentedControl] {
            var found = (view as? NSSegmentedControl).map { [$0] } ?? []
            for child in view.subviews { found += segmentedControls(in: child) }
            return found
        }
        func snapshot(_ name: String) async -> Bool {
            try? await Task.sleep(for: .milliseconds(900))
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
            host.cacheDisplay(in: host.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else { return false }
            return (try? png.write(to: URL(fileURLWithPath: "\(prefix)-\(name).png"))) != nil
        }

        // 「要約 / 文字起こし」の切り替えを、要約の側にする。
        try? await Task.sleep(for: .milliseconds(900))
        guard let picker = segmentedControls(in: host).first(where: { $0.segmentCount == 2 }) else {
            print("要約タブの切り替えが見つかりません")
            return false
        }
        picker.selectedSegment = 0
        picker.sendAction(picker.action, to: picker.target)

        guard await snapshot("1-empty") else { return false }
        model.debugMarkSummarizing(session.id, "Codex に送信しました")
        guard await snapshot("2-summarizing") else { return false }
        model.debugMarkSummarizing(session.id, nil)
        model.store.update(session.id) {
            $0.summary = "## セッション概要\n要約の本文がここに入ります。\n\n## 要点\n- 一つ目の要点\n- 二つ目の要点"
            $0.summarizedAt = Date()
        }
        return await snapshot("3-summary")
    }

    /// バックアップ(世代・スライドの写し・自動の間隔・読めないライブラリの扱い)と復元を確かめる。
    static func checkBackup(prefix: String) async -> Bool {
        let environment = ProcessInfo.processInfo.environment
        guard let dataPath = environment["GIJIROKUN_DATA_DIR"], !dataPath.isEmpty,
            let backupPath = environment["GIJIROKUN_BACKUP_DIR"], !backupPath.isEmpty
        else {
            print("--check-backup には GIJIROKUN_DATA_DIR と GIJIROKUN_BACKUP_DIR(どちらも試験用)の指定が必要です")
            return false
        }
        let fm = FileManager.default
        let root = URL(fileURLWithPath: dataPath, isDirectory: true)
        let destination = URL(fileURLWithPath: backupPath, isDirectory: true)
        var ok = true
        func expect(_ condition: Bool, _ label: String) {
            print("\(condition ? "OK " : "NG ") \(label)")
            if !condition { ok = false }
        }
        func count() -> Int { LibraryBackup.generations(in: destination).count }

        let model = AppModel()
        expect(model.backup.isEnabled && model.backup.destination?.path == destination.path, "試験用の控えの場所を使う")
        let folder = model.store.addFolder(named: "動作確認")
        var first = Session(title: "一つ目のセッション")
        first.folderID = folder.id
        first.summary = "要約の本文"
        model.store.add(first)
        model.store.add(Session(title: "二つ目のセッション"))
        let slide = root.appendingPathComponent("slide-source.pdf")
        try? Data("スライドの中身".utf8).write(to: slide)
        try? model.store.addSlideFile(slide, to: first.id)

        await model.backup.backupNow()
        expect(count() == 1 && model.backup.lastError == nil, "最初のバックアップで 1 世代できる")
        let copiedSlide = LibraryBackup.attachmentsURL(in: destination)
            .appendingPathComponent(first.id.uuidString).appendingPathComponent("slide-source.pdf")
        expect(fm.fileExists(atPath: copiedSlide.path), "スライドのファイルが控えに写る")
        expect(!fm.fileExists(atPath: destination.appendingPathComponent("Recordings").path), "録音は写さない")

        await model.backup.backupNow()
        expect(count() == 1, "中身が同じなら世代を増やさない")

        // 区切りの保存(saveNow)のあとは、何もしなくても数秒後に写る。
        try? await Task.sleep(for: .seconds(1.1))
        model.store.update(first.id) { $0.title = "題名を変えたセッション" }
        model.store.saveNow()
        expect(count() == 1, "保存の直後はまだ写さない")
        try? await Task.sleep(for: .seconds(BackupController.soon + 2))
        expect(count() == 2, "区切りの保存から数秒で自動的に写る")

        // 編集中の保存(間隔あけ)は、すぐには写さない。
        try? await Task.sleep(for: .seconds(1.1))
        model.store.update(first.id) { $0.speaker = "登壇 太郎" }
        try? await Task.sleep(for: .seconds(BackupController.soon + 2))
        expect(count() == 2, "編集中の保存だけでは、すぐには写さない")
        model.backup.backupBeforeQuit()
        expect(count() == 3, "終了時に、まだ写していない変更を写す")

        // 復元: いちばん古い世代へ戻す。消えたスライドのファイルも戻る。
        let originalSlide = model.store.attachmentsURL(for: first.id).appendingPathComponent("slide-source.pdf")
        try? fm.removeItem(at: originalSlide)
        if let oldest = LibraryBackup.generations(in: destination).last {
            expect(LibraryBackup.sessionCount(of: oldest) == 2, "世代のセッション数を読める")
            model.selectedSessionID = first.id
            model.restoreBackup(oldest)
            expect(model.store.session(first.id)?.title == "一つ目のセッション", "復元で題名が元に戻る")
            expect(model.store.session(first.id)?.summary == "要約の本文", "復元で要約が残っている")
            expect(fm.fileExists(atPath: originalSlide.path), "復元でスライドのファイルが戻る")
            let aside = ((try? fm.contentsOfDirectory(atPath: root.path)) ?? [])
                .filter { $0.hasPrefix("library.before-restore-") }
            expect(aside.count == 1, "復元前のライブラリを別名で残す")
            if let name = aside.first, let data = try? Data(contentsOf: root.appendingPathComponent(name)) {
                expect(String(decoding: data, as: UTF8.self).contains("登壇 太郎"), "別名で残したファイルに復元前の内容がある")
            }
        } else {
            expect(false, "復元する世代がある")
        }

        // 読めないライブラリ(空で始まった状態)は、控えに重ねない。
        let broken = root.appendingPathComponent("broken", isDirectory: true)
        try? fm.createDirectory(at: broken, withIntermediateDirectories: true)
        try? Data("{ 壊れた JSON".utf8).write(to: broken.appendingPathComponent(LibraryBackup.libraryFileName))
        let brokenStore = LibraryStore(rootURL: broken)
        let brokenBackup = BackupController(store: brokenStore)
        let before = count()
        await brokenBackup.backupNow()
        expect(brokenStore.loadFailed && count() == before && brokenBackup.lastError != nil, "読めないライブラリはバックアップしない")

        // 世代の整理: 新しい 10 件はすべて、それより古いものは 1 日 1 件を 30 日ぶん。
        let calendar = Calendar.current
        let base = calendar.startOfDay(for: Date()).addingTimeInterval(12 * 3600)
        var many: [LibraryBackup.Generation] = []
        for day in 0..<45 {
            for slot in 0..<4 {
                let date = calendar.date(byAdding: .day, value: -day, to: base)!.addingTimeInterval(Double(-slot) * 600)
                many.append(.init(url: URL(fileURLWithPath: "/dev/null/\(day)-\(slot)"), date: date))
            }
        }
        let deleted = Set(LibraryBackup.generationsToDelete(many))
        let kept = many.filter { !deleted.contains($0) }.sorted { $0.date > $1.date }
        let olderDays = Set(kept.dropFirst(LibraryBackup.recentGenerations).map { calendar.startOfDay(for: $0.date) })
        expect(
            kept.count == LibraryBackup.recentGenerations + LibraryBackup.dailyGenerations
                && olderDays.count == LibraryBackup.dailyGenerations
                && kept.prefix(LibraryBackup.recentGenerations).elementsEqual(
                    many.sorted { $0.date > $1.date }.prefix(LibraryBackup.recentGenerations)),
            "世代の整理(180 件 → \(kept.count) 件)")

        // 設定画面を画面外のウインドウに描いて PNG にする。
        let host = NSHostingView(rootView: SettingsView().environment(model).environment(\.colorScheme, .light))
        let window = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: 540, height: 900),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        try? await Task.sleep(for: .seconds(1.5))
        host.layoutSubtreeIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: "\(prefix)-settings.png"))
        }

        print(ok ? "すべて通過" : "失敗あり")
        return ok
    }

    /// アプリ本体と同じ手順(取り込み → 文字起こし → 日本語訳 → 要約 → 書き出し)を、画面なしで通す。
    /// 本番のライブラリを汚さないよう、GIJIROKUN_DATA_DIR の指定を必須にしている。
    private static func runApp(url: URL, language: SpokenLanguage, slide: URL?) async -> Bool {
        guard ProcessInfo.processInfo.environment["GIJIROKUN_DATA_DIR"]?.isEmpty == false else {
            print("--app には GIJIROKUN_DATA_DIR(試験用の保存先)の指定が必要です")
            return false
        }
        let model = AppModel()
        let folder = model.store.addFolder(named: "動作確認")
        model.sidebarSelection = .folder(folder.id)

        func settle(_ label: String) async {
            var waited = 0.0
            while !(model.transcribing.isEmpty && model.translating.isEmpty && model.summarizing.isEmpty
                && model.correcting.isEmpty)
            {
                try? await Task.sleep(for: .milliseconds(200))
                waited += 0.2
                if waited > 600 { print("時間切れ: \(label)"); return }
            }
        }

        guard let id = model.importAudio([url], language: language).first else {
            print("失敗: \(model.alert?.detail ?? "取り込めませんでした")")
            return false
        }
        await settle("文字起こし")
        let audioRemains = model.store.session(id).flatMap { model.store.audioURL(for: $0) } != nil
        let recordingsLeft = (try? FileManager.default.contentsOfDirectory(atPath: model.store.recordingsURL.path).count) ?? -1
        print("録音ファイル: \(audioRemains ? "残っている" : "消去済み")(Recordings に \(recordingsLeft) 件)")
        if let slide {
            do { try model.store.addSlideFile(slide, to: id) } catch { print("失敗: \(error.localizedDescription)") }
        }

        model.translate(id)
        await settle("日本語訳")

        // 補正: 依頼が複数回に分かれるよう、1 回あたりの量を小さくして通す。
        model.correctionChunkCharacters = 500
        model.correctTranscript(id)
        await settle("補正")
        let corrected = model.store.session(id)?.segments.filter { $0.originalText != nil } ?? []
        print("補正した区切り: \(corrected.count) / \(model.store.session(id)?.segments.count ?? 0)")
        for segment in corrected.prefix(6) {
            print("  前: \(segment.originalText ?? "")\n  後: \(segment.text)")
        }
        // 補正で本文が変わると日本語訳も作り直されるので、それが済むのを待つ。
        await settle("補正後の日本語訳")
        model.summarize(id)
        await settle("要約")

        guard let session = model.store.session(id) else { return false }
        let translated = session.segments.filter { $0.translation?.isEmpty == false }.count
        let groups = SentenceGrouper.groups(for: session.segments).count
        print("区切り \(session.segments.count) / 文 \(groups) / 訳 \(translated) / 要約 \(session.summary.count) 文字 / 題名「\(session.title)」")
        if let alert = model.alert { print("警告: \(alert.title): \(alert.detail)") }

        do {
            try model.store.addSlideFile(url, to: id)
            model.addSlideURL("example.com/slides", title: "発表資料", to: id)
            let exported = try MarkdownExporter.export(
                model.store.sessions(in: .folder(folder.id)),
                folderNameFor: { model.store.folder($0.folderID)?.name },
                slideURL: { model.store.url(for: $1, in: $0.id) },
                named: "書き出し", into: model.store.rootURL)
            model.store.saveNow()
            print("書き出し先: \(exported.path)")
        } catch {
            print("失敗: \(error.localizedDescription)")
            return false
        }

        let reloaded = LibraryStore().session(id)
        return model.alert == nil && session.hasTranscript && !session.summary.isEmpty
            && !audioRemains && recordingsLeft == 0
            && (!language.needsTranslation || translated == groups)
            && reloaded?.segments.count == session.segments.count
    }

    /// 録音と同じ経路(形式変換 → m4a 保存 → 逐次認識)に、マイクの代わりにファイルの音声を流す。
    private static func runLive(url: URL, language: SpokenLanguage) async -> Bool {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("gijirokun-live-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: output) }
        let collected = Collector()
        do {
            let source = try AVAudioFile(forReading: url)
            let format = source.processingFormat
            let pipeline = try await LivePipeline(
                language: language, inputFormat: format, audioURL: output,
                onDownloadProgress: { _ in },
                onEvent: { event in
                    switch event {
                    case .volatile(let text): print("  途中: \(text)")
                    case .final(let start, let text):
                        print("確定 [\(Format.timestamp(start))] \(text)")
                        collected.append(start: start, text: text)
                    }
                },
                onLevel: { _ in },
                onFailure: { print("失敗: \($0)") })

            // マイクと同じく、実時間の速さで少しずつ渡す。
            while source.framePosition < source.length {
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) else { break }
                try source.read(into: buffer, frameCount: 4096)
                pipeline.process(buffer)
                try await Task.sleep(for: .seconds(Double(buffer.frameLength) / format.sampleRate))
            }
            await pipeline.finish()

            let saved = try FileTranscriber.duration(of: output)
            let original = try FileTranscriber.duration(of: url)
            print(String(format: "保存した m4a: %.1f 秒(元の音声: %.1f 秒)", saved, original))
            return !collected.segments.isEmpty && abs(saved - original) < 1
        } catch {
            print("失敗: \(error.localizedDescription) (\(error))")
            return false
        }
    }

    private final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [TranscriptSegment] = []
        func append(start: TimeInterval, text: String) {
            lock.withLock { stored.append(TranscriptSegment(start: start, text: text)) }
        }
        var segments: [TranscriptSegment] { lock.withLock { stored } }
    }
}
