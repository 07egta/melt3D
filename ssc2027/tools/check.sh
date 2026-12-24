#!/bin/zsh
# 使い方: ./tools/check.sh          課題1の採点と、提出前の確認
#         ./tools/check.sh --zip    さらに提出用ZIPを作る
set -u
cd "${0:A:h}/.."
app=Melt.swiftpm
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
bad=0

echo "課題1：溶け合わせる"
if swiftc tools/main.swift $app/MeltShader.swift -o "$work/check"; then
  "$work/check" || bad=1
else
  bad=1
fi

echo "\n提出前の確認（自動で分かる範囲）"
if grep -rnE 'TASK [0-9]' $app; then
  echo "  ❌ 課題の目印（TASK）が残っています"; bad=1
else
  echo "  ✅ 課題の目印は残っていません"
fi
if LC_ALL=C grep -rnI '[^ -~	]' $app --include='*.swift'; then
  echo "  ⚠️ 英数字以外の文字があります。画面の文字は英語にしてください"
else
  echo "  ✅ 英数字以外の文字はありません"
fi
if grep -rnE 'URLSession|https?://|import (Network|WebKit)' $app --include='*.swift'; then
  echo "  ⚠️ 通信に関係しそうなコードがあります。オフラインで動くか確かめてください"
else
  echo "  ✅ 通信のコードは見つかりません"
fi
size=$(du -sm $app | cut -f1)
if (( size <= 500 )); then echo "  ✅ 大きさは約${size}MB（上限500MB）"; else echo "  ❌ 500MBを超えています"; bad=1; fi

if [[ "${1:-}" == --zip ]]; then
  if (( bad )); then
    echo "\n❌が残っているので、ZIPは作りませんでした。"
  else
    mkdir -p build && rm -f build/Melt.zip
    ditto -c -k --norsrc --keepParent $app build/Melt.zip && echo "\n作成しました：ssc2027/build/Melt.zip"
  fi
fi
exit $bad
