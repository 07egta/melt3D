# Melt — actual app captures / 実アプリ作品

[← Showcase](../README.md) · [Download](https://github.com/07egta/melt3D/releases)

This gallery is prepared for the first capture run. No Melt-only GIF or render is claimed until the actual app has run successfully.

Melt 独自の操作 GIF と作品画像は、実際のアプリで生成した素材だけを掲載します。現在はキャプチャ実行前です。既存の精密 CAD の操作 GIF と作品は [こちら](../README.md)。

The [capture workflow](../../../.github/workflows/melt3d-gallery.yml) builds the Rust app, records its real Linux desktop window via the local control API, and renders three native library models. Successful captures replace this page. The same script can be run locally on Linux:

```sh
cargo build --release --locked -p meltcad
xvfb-run -a -s "-screen 0 1440x900x24" python3 docs/gallery/capture.py target/release/meltcad /tmp/melt-gallery
```

Requires Xvfb, xdotool and Pillow. The script uses a fresh application profile and only operates on demo scenes.
