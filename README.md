# ぎじろくん

カンファレンスのセッションを Mac のマイクで録音し、文字起こし・日本語訳・要約までを行う macOS アプリ(SwiftUI)。

- **録音と文字起こし**: 録音しながらその場で文字にする。日本語と英語に対応。音声は Mac の中だけで処理する(`SpeechAnalyzer`)。
- **日本語訳**: 英語のセッションは、macOS 標準のオンデバイス翻訳(Translation フレームワーク)で日本語訳を添える。
- **補正**: 文字起こしの誤認識(同音異義語、固有名詞の表記、句読点)を Codex に文脈から直させる。紐付けた PDF スライドの文字も手がかりにする。補正前の本文は残るので、見比べたり戻したりできる。
- **要約**: Codex SDK で「セッション概要・要点・内容の詳細・キーワード・学び」を日本語でまとめる。紐付けた PDF スライドの文字も資料として使い、話されていない内容には「(スライドより)」と添える。
- **フォルダ**: カンファレンスやイベントごとにセッションをまとめる。ドラッグ&ドロップで移動できる。
- **スライド**: セッションに PDF などのファイルや URL を紐付ける。補正と要約で中身を使えるのは PDF の文字だけ(画像だけのスライドや URL 先の中身は読まない)。
- **Markdown 書き出し**: セッション単体(⌘E)、またはフォルダごと(⇧⌘E)。
- 既存の音声ファイルの取り込み(⌘I)もできる。
- 録音は、文字起こしが済むと自動で消す(設定で残すこともできる。残した場合は再生と文字起こしのやり直しができる)。
- **バックアップ**: ライブラリを iCloud Drive などのフォルダへ自動でコピーし、世代を選んで復元できる(設定でオンにする)。

## 入手

ビルドせずに使うときは、[Releases](https://github.com/mnmn0/gijirokun/releases/latest) から `Gijirokun-<バージョン>-macos-arm64.zip` をダウンロードする。

1. zip を開き、出てきた「ぎじろくん」を「アプリケーション」フォルダへ移す。
2. 初めて開くときだけ、macOS の確認を通す。このアプリは Apple の公証を受けていないため、ダウンロードしたものを最初に開くと macOS が止める。次のどちらかで開ける。
   - 一度開いて警告を閉じたあと、「システム設定」→「プライバシーとセキュリティ」の下の方にある「このまま開く」を押す。
   - または、ターミナルで `xattr -dr com.apple.quarantine /Applications/ぎじろくん.app` を実行する。

録音・文字起こし・日本語訳は、これだけで動く。補正と要約には、さらに Node.js と Codex へのログインが必要(下の「必要なもの」)。
Codex を入れていなければ、同梱のものでログインできる。

```bash
/Applications/ぎじろくん.app/Contents/Resources/codex-helper/node_modules/.bin/codex login
```

## 必要なもの

- macOS 26 以降(Apple シリコン)
- Node.js 18 以降(補正と要約に使う Codex SDK の実行用)
- Codex へのログイン(`codex login`)。補正と要約のときだけ使う。
- 自分でビルドするときは、Swift 6.2 以降(Xcode または Command Line Tools)

## ビルドと起動

```bash
scripts/build-app.sh --open
```

`build/ぎじろくん.app` ができる。初回は Codex SDK(`codex-helper/node_modules`)を `npm install` で取得する。
Codex 本体ごとアプリに同梱するため、アプリは約 370 MB になる。

初めて録音するときにマイクの使用許可を求められる。署名はアドホックなので、ビルドし直すと再度確認されることがある。

### リリースの作り方

バージョンは `Resources/Info.plist` の `CFBundleShortVersionString` で決める。上げてコミット・push したあと、次を実行する。

```bash
scripts/release.sh            # 配布用の zip を作って確かめるだけ(公開しない)
scripts/release.sh --publish  # 確かめたうえで、タグ v<バージョン> のリリースを作って zip を載せる
```

zip は、ふだん使う `build/ぎじろくん.app` とは別の `build/release/` に作ったアプリから作る。
展開して署名と動作を確かめ、アプリ本体にビルドした Mac のパスが残っていないことも見る。
OpenAI の Codex(Apache-2.0)を npm の配布物のまま同梱している。

## 使い方

1. ツールバーで言語(日本語/英語)を選び、「録音」(⌘R)で録音を始める。
2. もう一度押して停止する。英語なら日本語訳が付く。
3. 誤認識が気になるときは「補正」で Codex に直させる。スライドを先に紐付けておくと固有名詞が合いやすい。
4. 「要約」で Codex にまとめさせる。題名も内容に合わせて付け直される(自分で題名を書き換えたあとは上書きしない)。
5. 「書き出す」で Markdown にする。

設定(⌘,)で、録音を残すかどうか、自動補正、自動要約、Codex のモデル、node の場所、要約への追加の指示、バックアップを変えられる。

## データの保存先

`~/Library/Application Support/Gijirokun/`

- `library.json`: セッションとフォルダ
- `Recordings/`: 録音(m4a)。文字起こしが済むと消える。何も認識できなかったときと、設定で残すことにしたときは残る。
- `Attachments/`: 紐付けたスライドのファイル

文字起こしと翻訳は Mac の外に出ない。補正と要約のときだけ、文字起こしの全文を Codex(OpenAI)へ送る(PDF スライドの文字も送る)。

### バックアップ

設定で「ライブラリを自動でバックアップする」をオンにすると、保存先のフォルダへコピーを取る。
保存先の既定は iCloud Drive の「ぎじろくん」フォルダで、ほかのフォルダ(別の同期サービスや外付けディスク)にも変えられる。
iCloud Drive を保存先にすると、内容は Apple のサーバーに保存される。

- `履歴/library-<日時>.json`: `library.json` の世代。新しい 10 件はすべて残し、それより古いものは 1 日 1 件を 30 日ぶん残す。
- `Attachments/`: 紐付けたスライドのファイル(世代を分けず 1 組。控えからは消さない)
- 録音は含めない。

取るタイミングは、録音・補正・要約が終わったときと終了時。編集が続いている間は 5 分おき。中身が変わっていなければ世代は増やさない。
ライブラリ本体は `~/Library/Application Support/Gijirokun/` から動かさない(同期されるフォルダに置くと、保存のたびに競合が起きうるため)。
アプリは Apple Developer の署名を付けていないので、iCloud の専用領域(CloudKit)ではなく、iCloud Drive の通常のフォルダを使っている。

復元は、設定の「バックアップから復元…」で世代を選ぶ。復元前のライブラリは `library.before-restore-<日時>.json` として残る。
別の Mac へ移すときも、同じ保存先を選んで復元すればよい。

## 構成

```
Sources/Gijirokun/
  Transcription.swift     録音、SpeechAnalyzer による文字起こし
  Translator.swift        オンデバイス翻訳
  CodexSummarizer.swift   要約の指示文と、Codex SDK ヘルパーの起動
  TranscriptCorrector.swift  文字起こしの補正(区切りごとに本文だけ差し替える)
  LibraryStore.swift      保存と読み込み
  LibraryBackup.swift     バックアップと復元
  MarkdownExporter.swift  Markdown 書き出し
  AppModel.swift          画面の状態と処理の進行
  Views/                  画面
codex-helper/summarize.mjs  Codex SDK(TypeScript)を呼ぶ Node スクリプト
scripts/build-app.sh        .app の組み立て
scripts/release.sh          配布用の zip 作りと GitHub リリース
scripts/make-icon.sh        アイコンの作り直し
```

Codex SDK は TypeScript 製で Swift 版がないため、アプリから Node のヘルパーを起動し、標準入出力でやり取りしている。

## 開発用の確認

画面を出さずに、音声ファイルで一連の処理を試せる。

```bash
swift build
.build/debug/Gijirokun --check talk.m4a en-US               # 文字起こし → 日本語訳 → Markdown
.build/debug/Gijirokun --check talk.m4a en-US --live        # 録音と同じ経路(逐次認識と m4a 保存)
```

要約まで通すときは、ヘルパーの場所を教える。

```bash
GIJIROKUN_HELPER_DIR=codex-helper .build/debug/Gijirokun --check talk.m4a en-US --summarize
```

`--app` は、アプリ本体と同じ手順(取り込み → 文字起こし → 日本語訳 → 補正 → 要約 → フォルダ書き出し)を通す。`--slide <PDF>` を付けると、補正の手がかりとしてスライドを紐付ける。
本番のライブラリを汚さないよう、試験用の保存先を `GIJIROKUN_DATA_DIR` で指定する。

```bash
GIJIROKUN_DATA_DIR=/tmp/gijirokun-test GIJIROKUN_HELPER_DIR=codex-helper .build/debug/Gijirokun --check talk.m4a en-US --app
```

要約の表示(Markdown)は画像にして確かめられる。

```bash
.build/debug/Gijirokun --render-markdown summary.md out.png
```

バックアップと復元は、試験用のフォルダだけを使って確かめられる(設定画面も `<接頭辞>-settings.png` に書き出す)。
`GIJIROKUN_DATA_DIR` を指定している間は、`GIJIROKUN_BACKUP_DIR` も指定しない限りバックアップは動かない。

```bash
GIJIROKUN_DATA_DIR=/tmp/gijirokun-test GIJIROKUN_BACKUP_DIR=/tmp/gijirokun-backup .build/debug/Gijirokun --check-backup /tmp/backup
```

セッション一覧の行が見切れないかは、画面外のウインドウに本番と同じ画面を作って確かめられる。
録音中の行を加え、題名と登壇者を変えながら、行の枠と中身の高さを出す(見切れがあれば終了コード 1)。
`<接頭辞>-<段階>.png` に画面も書き出す。

```bash
GIJIROKUN_DATA_DIR=/tmp/gijirokun-test .build/debug/Gijirokun --render-list /tmp/list
```

要約タブの 3 つの状態(まだ無い・作成中・ある)も、同じ方法で `<接頭辞>-<状態>.png` に書き出せる。

```bash
GIJIROKUN_DATA_DIR=/tmp/gijirokun-test .build/debug/Gijirokun --render-detail /tmp/detail
```

`GIJIROKUN_DATA_DIR` はアプリの起動時にも効く(`open --env GIJIROKUN_DATA_DIR=... build/ぎじろくん.app`)。
