#!/bin/bash
# ぎじろくんをビルドして build/ぎじろくん.app を作る。
#   scripts/build-app.sh          リリースビルド
#   scripts/build-app.sh --open   ビルド後に起動する
# 出力先は GIJIROKUN_BUILD_DIR で変えられる(既定は build)。起動中のアプリを置き換えずに作りたいときに使う。
set -euo pipefail

cd "$(dirname "$0")/.."
APP="${GIJIROKUN_BUILD_DIR:-build}/ぎじろくん.app"
HELPER="codex-helper"

echo "==> Swift をビルド"
swift build -c release
BIN="$(swift build -c release --show-bin-path)/Gijirokun"

echo "==> Codex SDK のヘルパーを準備"
if [ ! -d "$HELPER/node_modules/@openai/codex-sdk" ]; then
  if ! command -v npm >/dev/null 2>&1; then
    echo "npm が見つかりません。Node.js を入れてからやり直してください。" >&2
    exit 1
  fi
  (cd "$HELPER" && npm install --omit=dev --no-audit --no-fund)
fi

echo "==> $APP を組み立て"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Gijirokun"
# デバッグ用の情報を落とす。ビルドした Mac のフォルダ名(ユーザー名を含む)が配布物に残らないようにする。
strip -S -x "$APP/Contents/MacOS/Gijirokun"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Codex SDK と Codex 本体(node_modules)ごと同梱する。
cp -R "$HELPER" "$APP/Contents/Resources/codex-helper"

echo "==> 署名(アドホック)"
codesign --force --sign - "$APP"

echo "完成: $APP"
if [ "${1:-}" = "--open" ]; then
  open "$APP"
fi
