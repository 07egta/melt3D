# Melt 3D — つなぎ目まで作れる、3Dプリント向けモデラー

[アプリを入手する](../../README.md#download) · [体験用モデル](#try) · [実装と出典](#implementation)

学校の工作や部活動で、キャラクターや試作品を3Dプリントするとき、立体の作り方と、書き出した形が印刷に使えるかを覚える必要があります。Melt 3Dでは、球や箱を並べて形を作り、つなぎ目のなめらかさを変え、書き出す前にメッシュの状態を確認できます。たとえば、球を組み合わせたキャラクターの頭と胴体の境目を丸めて、見た目の違いをその場で比べられます。

![Melt 3Dの操作画面で球と輪を重ね、接合部を調整する](app-demo.gif)

応募用に収録した Melt 3D の操作から、球と輪を組み合わせる約7秒を抜粋しています。

![Melt 3Dで描画した2つの球。左はメルト量0、右は1.5](fusion-comparison.webp)

同じ位置・半径の球を、メルト量 0（左）と 1.5（右）で比較。公開配布版 0.1.0 の CPU レンダラーで描画し、各画像の斜め視点を掲載しています。カメラは形状に合わせて自動で調整されます。

<a id="try"></a>
## 体験用モデルを開く

1. [Windows x64用の ZIP](https://github.com/07egta/melt3D/releases/download/melt3d-v0.1.0/Melt3D-0.1.0-windows-x64.zip) を展開し、`Melt3D.exe` を起動します。[macOS・Linux向けの配布ファイル](../../README.md#download) もあります。
2. [smooth-fusion.meltcad](smooth-fusion.meltcad) を開き、GitHub の **Download raw file** で保存します。アプリの「ファイル → 開く」で選び、2つの球が見えることを確かめます。
3. 右側の **メルト / Melt** タブにある **量 / Amount** を 0 まで下げ、1.5 に戻してつなぎ目を見比べます。左のシーン一覧から個々の球を選ぶと、位置や大きさも変えられます。
4. 「書き出し」から STL を選び、スライサーに読み込んでプレビューします。アプリの「プリントチェック」では、メッシュの大きさや表面が閉じているかを確認できます。

![Melt 3Dのライブラリのねこ、ランプ、スポーツカー](model-library.webp)

Melt 3D の編集可能なライブラリ作例。左から、ねこ、ランプ、スポーツカー。公開配布版の CPU レンダラーで描画しました。各モデルのデータは [動物](../../apps/meltcad/library/animals.json)、[家具](../../apps/meltcad/library/furniture.json)、[乗り物](../../apps/meltcad/library/vehicles.json) にあります。

<a id="implementation"></a>
## 実装の工夫と出典

| 工夫 | 実装 |
| --- | --- |
| 球や箱を、面の集合から直接編集する代わりに、位置・寸法・色といった値の組として保持する | [シーンと形状データ](../../apps/meltcad/src/model.rs) |
| 空間内の点が形の内側か外側かを符号付き距離で表し、2つの形の距離をなめらかにつないで接合部を作る | [距離の評価と合成](../../apps/meltcad/src/sdf.rs) |
| 3D画面で編集した立体を三角形のメッシュにして、3Dプリント用ファイルへ書き出す | [メッシュ生成](../../apps/meltcad/src/export_mesh.rs)・[出力形式](../../apps/meltcad/src/export_formats.rs) |

**Melt 3Dの開発範囲**は、なめらかな造形、形状を組み合わせる編集画面、プリントチェック、精密CAD画面との受け渡しなどです。実装は主に [`apps/meltcad/`](../../apps/meltcad/) にあります。寸法拘束や設計履歴を扱う精密CAD画面には、オープンソースの [SolidCraft](https://github.com/tangency-labs/solidcraft) を統合しています。SolidCraft から形を渡すとメッシュを介した近似形状になるため、寸法や設計履歴を編集し続けるときは元の `.solidcraft` ファイルも保存します。

開発中のソースでは、[形を数個置いて丸みを試せる「なめらか合体」](../../apps/meltcad/SMOOTH_FUSION.md) のほか、[スケッチから箱を作る初回ガイド](../../apps/meltcad/README.md#はじめての操作ガイド) を追加しています。画面・機能を比較する際は、[0.1.0のソース](https://github.com/07egta/melt3D/tree/melt3d-v0.1.0) と開発中のソースの版を確認してください。

開発では、制作者が方針を決め、生成AIを設計・実装の支援に使っています。アプリを外部から操作する機能については、[制作者の開発記事](https://note.com/07egta/n/n6b98e0689b70) に実装例があります。

コードは [MIT](../../LICENSE-MIT) または [Apache-2.0](../../LICENSE-APACHE) で公開しています。[著作権表示](../../NOTICE) · [素材・コードの出典](../../ATTRIBUTION.md) · [このページの素材の出典](../../attribution/pending/zenjyocon-2026.md) · [依存ライブラリのライセンス](../../THIRD-PARTY-LICENSES.txt)

## 確認した範囲

- 公開配布版 0.1.0 の Windows x64 と Linux x64 の配布ファイルは、公開済みの SHA-256 と一致。Windows ZIP は展開できることを確認しました。
- Linux x64版の実行ファイルで体験用 `.meltcad` を読み込み、メルト量だけを変えた2条件と、ライブラリ3作例のPNGを生成しました。
- Windows実機での画面操作、STL書き出し、実際の3Dプリントは、このページ用の検証では未確認です。
