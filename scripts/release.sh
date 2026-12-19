#!/bin/bash
# 配布用の zip を作り、GitHub のリリースに載せる。
#   scripts/release.sh            zip を作って中身を確かめるだけ(公開しない)
#   scripts/release.sh --publish  確かめたうえで、タグ v<バージョン> のリリースを作って zip を載せる
# バージョンは Resources/Info.plist の CFBundleShortVersionString を使う。
set -euo pipefail

cd "$(dirname "$0")/.."
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
TAG="v$VERSION"
# ふだん使っているアプリ(build/ぎじろくん.app)を置き換えないよう、別の場所に作る。
OUT="build/release"
APP="$OUT/ぎじろくん.app"
# GitHub はファイル名の日本語を落とすので、zip の名前は英数字にする(中身のアプリ名は日本語のまま)。
ZIP="build/Gijirokun-$VERSION-macos-arm64.zip"
NOTES="build/release-notes-$VERSION.md"
PUBLISH=0
[ "${1:-}" = "--publish" ] && PUBLISH=1

if [ "$PUBLISH" = 1 ]; then
  if [ -n "$(git status --porcelain)" ]; then
    echo "コミットしていない変更があります。コミットしてからやり直してください。" >&2
    exit 1
  fi
  git fetch -q origin
  if [ "$(git rev-parse HEAD)" != "$(git rev-parse origin/main)" ]; then
    echo "HEAD が origin/main と一致しません。push してからやり直してください。" >&2
    exit 1
  fi
  if gh release view "$TAG" >/dev/null 2>&1; then
    echo "リリース $TAG は既にあります。Resources/Info.plist のバージョンを上げてください。" >&2
    exit 1
  fi
fi

GIJIROKUN_BUILD_DIR="$OUT" scripts/build-app.sh

echo "==> 配布物を確かめる"
if LC_ALL=C grep -rqa "/Users/" "$APP/Contents/MacOS"; then
  echo "アプリ本体にビルドした Mac のパスが残っています。" >&2
  exit 1
fi

echo "==> $ZIP を作る"
rm -f "$ZIP"
# 拡張属性は入れない(署名の検証には不要で、展開時に __MACOSX フォルダができるのを避ける)。
ditto -c -k --norsrc --noextattr --keepParent "$APP" "$ZIP"

echo "==> zip を展開して確かめる"
CHECK="$(mktemp -d)"
trap 'rm -rf "$CHECK"' EXIT
ditto -x -k "$ZIP" "$CHECK"
UNPACKED="$CHECK/ぎじろくん.app"
codesign --verify --deep --strict "$UNPACKED"
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$UNPACKED/Contents/Info.plist")" = "$VERSION" ]
[ -f "$UNPACKED/Contents/Resources/codex-helper/summarize.mjs" ]
[ -d "$UNPACKED/Contents/Resources/codex-helper/node_modules/@openai/codex-sdk" ]
# 展開したアプリが別の場所でも動くことを、画面を出さない確認モードで見る。
printf '# 確認\n\n| a | b |\n|---|---|\n| 1 | 2 |\n' > "$CHECK/check.md"
"$UNPACKED/Contents/MacOS/Gijirokun" --render-markdown "$CHECK/check.md" "$CHECK/check.png"
[ -s "$CHECK/check.png" ]

SHA="$(shasum -a 256 "$ZIP" | cut -d' ' -f1)"
SIZE="$(du -h "$ZIP" | cut -f1 | tr -d ' ')"

cat > "$NOTES" <<NOTES_EOF
カンファレンスのセッションを Mac のマイクで録音し、文字起こし・日本語訳・要約までを行う macOS アプリです。

## 入れ方

1. 下の **Gijirokun-$VERSION-macos-arm64.zip** をダウンロードして開く。
2. 出てきた「ぎじろくん」を「アプリケーション」フォルダへ移す。
3. 初めて開くときだけ、macOS の確認を通す(下の「初回の確認」)。

## 初回の確認

このアプリは Apple の公証を受けていないため、ダウンロードしたものを最初に開くと macOS が止めます。次のどちらかで開けます。

- 一度開いて警告を閉じたあと、「システム設定」→「プライバシーとセキュリティ」の下の方にある「このまま開く」を押す。
- または、ターミナルで次を実行する。

\`\`\`bash
xattr -dr com.apple.quarantine /Applications/ぎじろくん.app
\`\`\`

## 必要なもの

- macOS 26 以降、Apple シリコンの Mac
- 録音・文字起こし・日本語訳は、これだけで動く(初回にマイクと音声認識の許可を求められる)。
- 補正と要約には、さらに [Node.js](https://nodejs.org/) 18 以降と、Codex へのログインが必要。Codex を入れていなければ、同梱のものでログインできる。

\`\`\`bash
/Applications/ぎじろくん.app/Contents/Resources/codex-helper/node_modules/.bin/codex login
\`\`\`

## 同梱しているもの

OpenAI の Codex(\`@openai/codex-sdk\` と \`@openai/codex\`、Apache-2.0)を、npm の配布物のまま同梱しています。ライセンスは同梱物の中にあります。

## 確認用

- 大きさ: $SIZE
- SHA-256: \`$SHA\`
NOTES_EOF

echo "zip: $ZIP ($SIZE)"
echo "SHA-256: $SHA"
echo "説明文: $NOTES"

if [ "$PUBLISH" = 1 ]; then
  echo "==> リリース $TAG を作る"
  gh release create "$TAG" "$ZIP" --target main --title "ぎじろくん $VERSION" --notes-file "$NOTES"
  gh release view "$TAG" --json url --jq .url
else
  echo "公開していません。載せるときは scripts/release.sh --publish"
fi
