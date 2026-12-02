<p align="center">
  <img src="docs/branding/melt3d-hero.svg" width="100%" alt="Melt 3D — Shape freely. Build precisely.">
</p>

<h1 align="center">Melt 3D</h1>

<p align="center">
  <strong>形は自由に。寸法は正確に。</strong><br>
  Organic modeling meets dimensioned CAD — a free, open-source 3D modeling app written in Rust.
</p>

<p align="center">
  <a href="https://github.com/07egta/melt3D/releases"><img alt="Download releases" src="https://img.shields.io/badge/Download-Releases-159b77?style=for-the-badge"></a>
  <a href="LICENSE-MIT"><img alt="MIT or Apache 2.0" src="https://img.shields.io/badge/License-MIT%20%2F%20Apache--2.0-344852?style=for-the-badge"></a>
  <img alt="Written in Rust" src="https://img.shields.io/badge/Built%20with-Rust-b45c39?style=for-the-badge&logo=rust&logoColor=white">
</p>

<p align="center">
  <a href="docs/zenjyocon-2026/README.md">全情コン向け作品紹介・体験ガイド</a> ·
  <a href="#download">ダウンロード / Download</a> ·
  <a href="#features">機能 / Features</a> ·
  <a href="apps/meltcad/README.md">操作ガイド / Manual</a> ·
  <a href="#english">English</a>
</p>

---

## ひらめきから、実際に手に取れるものへ。

Melt 3D は、粘土のように形を組み合わせる自由なモデリングと、寸法・スケッチで作る精密 CAD を一つのアプリから使えるようにしたプロジェクトです。キャラクター、インテリア、彫刻、試作品、3Dプリント用パーツなど、作りたいものに合わせてアプローチを選べます。

<a id="features"></a>
## 主な機能 / Features

| **Melt — 自由な造形** | **SolidCraft — 精密な設計** |
| :--- | :--- |
| 形同士をなめらかに融合、くり抜き、交差、色塗り | 寸法拘束付きスケッチ、パラメトリックな設計履歴 |
| 溶け具合やたれ方を調整、ねじり変形 | SolidCraft の作業画面で立体を設計 |
| スケッチから押し出し、回転体、ロフト、スイープ、シェル | 確定した立体をメッシュとして Melt に取り込み |

| 機能 | できること |
| :--- | :--- |
| **デザインライブラリ** | 動物、家具、乗り物、デザイナーズチェアなどを配置して編集 |
| **マテリアル** | 色・金属感・透明感・発光・グラデーションを調整 |
| **パターン** | ミラー、矩形・円形・パス上の配置、リンクコピー |
| **3Dプリント支援** | メッシュの穴、肉厚、オーバーハング、体積などをチェック |
| **アニメーション** | ポーズの補間、クレイアニメ風の動き、GIF書き出し |
| **AI・自動化** | JSON コマンド、CLI、ローカル制御、MCP サーバー |
| **表示品質** | GPU プレビュー、品質の自動調整、簡易 CPU 表示 |

## 実際の操作と作品 / Showcase

<p align="center">
  <a href="docs/zenjyocon-2026/README.md"><img src="docs/zenjyocon-2026/app-demo.gif" alt="Melt 3Dの操作画面で球と輪を重ね、接合部を調整する" width="880"></a>
</p>

*Melt 3Dの操作画面。球と輪を重ね、つなぎ目をなめらかに調整しています。[体験用モデルと作例](docs/zenjyocon-2026/README.md#try)*

### 精密CADの作例 / SolidCraft

<p align="center">
  <a href="docs/gallery/README.md"><img src="docs/screenshots/rover-build.gif" alt="Recorded SolidCraft parametric rover design replay" width="880"></a>
</p>

*精密CADの統合元 SolidCraft 0.22.1 の実際の操作映像（15倍速）。SELENE rover のモデルは [0xlillith](https://github.com/0xlillith/solidcraft-rover) 作、録画は SolidCraft contributors。Melt 独自の画面ではありません。*

| Sample plate | Hinge assembly | Plastic enclosure |
| :---: | :---: | :---: |
| <img src="assets/samples/exports/0.png" alt="SolidCraft sample plate" width="260"> | <img src="assets/samples/exports/2.png" alt="SolidCraft hinge assembly" width="260"> | <img src="assets/samples/exports/3.png" alt="SolidCraft plastic enclosure" width="260"> |

**[作品ギャラリー / Full showcase](docs/gallery/README.md)** · **[Melt の作例と体験用モデル](docs/zenjyocon-2026/README.md#try)**

## 作る流れ / Workflow

| 01 — MODEL | 02 — REFINE | 03 — EXPORT |
| :--- | :--- | :--- |
| 球・箱・スケッチなどから形を作る | メルトや寸法、色、質感で仕上げる | プリントチェックを行い、必要な形式で書き出す |
| Start with a shape or sketch. | Blend, dimension and style it. | Check your model and export. |

### 使い方のアイデア

- **キャラクターやフィギュア** — 球などの形を組み合わせて、継ぎ目のなめらかな造形に。
- **オリジナルの家具や花瓶** — 曲線、回転体、ねじり、マテリアルで自由にアレンジ。
- **3Dプリンター用の試作品** — 寸法を指定して形を作り、書き出し前にメッシュを確認。
- **プログラムによる造形** — JSON コマンドからモデルやアニメーションを生成。

<a id="download"></a>
## ダウンロード / Download

**[公開配布版 0.1.0 のリリースページ](https://github.com/07egta/melt3D/releases/tag/melt3d-v0.1.0)** · [すべてのリリース](https://github.com/07egta/melt3D/releases)

公開配布版と開発中のソースでは、機能と画面表示が異なる場合があります。

| OS | ダウンロード | 起動方法 |
| :--- | :--- | :--- |
| Windows (x64) | [ZIP](https://github.com/07egta/melt3D/releases/download/melt3d-v0.1.0/Melt3D-0.1.0-windows-x64.zip) | 展開して `Melt3D.exe` |
| macOS (Apple Silicon) | [ZIP](https://github.com/07egta/melt3D/releases/download/melt3d-v0.1.0/Melt3D-0.1.0-macos-arm64.zip) | 展開してアプリを開く |
| macOS (Intel) | [ZIP](https://github.com/07egta/melt3D/releases/download/melt3d-v0.1.0/Melt3D-0.1.0-macos-intel.zip) | 展開してアプリを開く |
| Linux (x64) | [tar.gz](https://github.com/07egta/melt3D/releases/download/melt3d-v0.1.0/Melt3D-0.1.0-linux-x64.tar.gz) | 展開して `./Melt3D` |

> 個人開発の未署名アプリでは、OS の警告が表示される場合があります。入手元と内容を確認し、信頼できる場合のみ実行してください。

### はじめの一歩

1. アプリを起動する。
2. 形のボタンを使って、球や箱を追加する。
3. 「メルト」タブで形の溶け合い方を変更する。
4. Ctrl+S（Mac は Cmd+S）で保存し、「書き出し」から出力する。

初回の箱づくりガイドや、F / F1 キーによる検索・操作一覧も利用できます。詳しくは **[操作マニュアル](apps/meltcad/README.md)** へ。

## ファイル形式 / File formats

| 用途 | 形式 |
| :--- | :--- |
| Melt 3D の作品 | `.meltcad`（旧 `.yura` にも対応） |
| SolidCraft の精密設計 | `.solidcraft` |
| メッシュ入出力 | STL / 3MF / OBJ / PLY / GLB |
| 画像・アニメーションの書き出し | PNG / GIF |
| ベクター画像の読み込み | SVG |

3MF / OBJ / PLY / GLB の書き出しでは色の保持にも対応します（読み込みや材質の対応範囲は形式により異なります）。

## 開発者向け / Build from source

Rust のツールチェーンと各 OS のビルド依存関係を用意してください。

```sh
git clone https://github.com/07egta/melt3D.git
cd melt3D
cargo run --release -p meltcad
```

主な実装は `apps/meltcad/` にあります。Rust、egui / eframe、wgpu を使用し、精密設計には SolidCraft のコードを利用しています。

### AI とプログラムから操作

```sh
cargo run --release -p meltcad -- --mcp
```

MCP に対応したクライアントから造形コマンドを実行したり、画像を取得したりできます。JSON スクリプトでの一括処理にも対応しています。[コマンドとローカル制御の説明](apps/meltcad/README.md)を参照してください。

## 開発状況と注意点 / Project status

Melt 3D は開発中のプロジェクトです。OS・GPU・ドライバーによって動作や速度が異なります。精密 CAD から Melt に取り込む際には近似変換を行うため、元の設計履歴は Melt の作品ファイルには引き継がれません。精密な寸法を維持したい場合は SolidCraft の設計ファイルも別途保存してください。3Dプリント前にはスライサーで形状を確認することをおすすめします。

<a id="english"></a>
## English

**Melt 3D is a free, open-source desktop modeler for creative shapes and practical designs.** Blend primitives into organic forms, sketch and extrude geometry, add materials, create patterns and animations, or switch to the integrated SolidCraft workspace for dimensioned parametric modeling.

- Organic blending, subtraction, intersection and painting.
- Sketches, extrusions, revolves, lofts, sweeps and shells.
- Mesh export to STL, 3MF, OBJ, PLY and GLB, with printability checks.
- JSON scripting and MCP for programmatic modeling.
- Rust + egui + wgpu, with adjustable display quality.

[Get the app](https://github.com/07egta/melt3D/releases) · [User manual](apps/meltcad/README.md) · [Report a bug](https://github.com/07egta/melt3D/issues)

This project is under active development. SolidCraft designs are converted to approximate geometry when imported into Melt; keep the original `.solidcraft` files to preserve parametric history. Hardware support and release availability may vary.

## 参加する / Contributing

不具合報告、機能提案、改善の Pull Request を歓迎します。困ったときは [Issues](https://github.com/07egta/melt3D/issues) で、OS・GPU・再現手順・ログなどを共有してください（個人情報や機密データは除いてください）。

気に入ったら GitHub の **Star** で応援してもらえるとうれしいです。

## 土台にしているもの / Built on SolidCraft

Melt 3D は、オープンソースの CAD **SolidCraft**（<https://github.com/tangency-labs/solidcraft>、
MIT OR Apache-2.0）のソースコードを取り込み、その上に作った別のプログラムです。
`crates/`、`vendor/`、`xtask/` などは SolidCraft のコードで、Melt 3D 側の追加は主に `apps/meltcad/` にあります。
SolidCraft の作者や Melt 3D の利用者以外の会社・団体とは**無関係**で、公式のものでも、承認を受けたものでもありません。
SolidCraft の README は [docs/SOLIDCRAFT-UPSTREAM-README.md](docs/SOLIDCRAFT-UPSTREAM-README.md) に残してあります。

## ライセンス / Licence

[MIT](LICENSE-MIT) または [Apache-2.0](LICENSE-APACHE) のどちらかを選べます。
著作権表示は [NOTICE](NOTICE) と [LICENSE-MIT](LICENSE-MIT)、使っている画像・アイコンは [ATTRIBUTION.md](ATTRIBUTION.md)、
使っているライブラリのライセンスは [THIRD-PARTY-LICENSES.txt](THIRD-PARTY-LICENSES.txt) に書いてあります。
**無保証**です（作品の消失や破損について、作者は責任を負いません）。大切なデータは、こまめに別の場所にも保存してください。

## 他社製品との関係 / Independence and trademarks

- Melt 3D は、商用 CAD や 3D ソフトのコード・アイコン・画像・文章・テンプレートを使っていません。アイコンはコードで描くか、独自に作ったものです。
- 他の製品名（FreeCAD、Rhino、STEP など）は、読み込みや書き出しができるファイル形式を示すためだけに書いてあり、
  それぞれの持ち主の商標です。その会社とは関係がありません。
- This project is independent of, and not affiliated with or endorsed by, any CAD vendor or the SolidCraft authors.
  All product names are trademarks of their owners and are used only to name file formats.
- 問題に気づいたら（権利に関するものも）、[Issues](https://github.com/07egta/melt3D/issues) に書いてください。すぐ直します。

*This is not legal advice.*

---

<p align="center"><sub>Header artwork: original conceptual illustration for Melt 3D, not an application screenshot.</sub></p>
