#!/usr/bin/env python3
"""Capture the real Melt 3D window and render shipped library models (Linux/X11)."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import secrets
import socket
import subprocess
import tempfile
import time

from PIL import Image, ImageGrab, ImageChops

ROOT = Path(__file__).resolve().parents[2]
MODELS = [
    ("animals.json", "cat", "cat.png"),
    ("furniture.json", "lamp", "lamp.png"),
    ("vehicles.json", "sports car", "sports-car.png"),
]

def run(*args, **kw):
    return subprocess.run([str(x) for x in args], check=True, **kw)

def command(port, token, cmd, **fields):
    request = {"cmd": cmd, "token": token, **fields}
    with socket.create_connection(("127.0.0.1", port), timeout=15) as conn:
        conn.settimeout(30)
        with conn.makefile("rwb") as stream:
            stream.write((json.dumps(request) + "\n").encode())
            stream.flush()
            reply = json.loads(stream.readline())
    if not reply.get("ok"):
        raise RuntimeError(f"{cmd}: {reply.get('error')}")
    return reply["result"]

def screenshot():
    image = ImageGrab.grab(xdisplay=os.environ["DISPLAY"]).convert("RGB")
    if image.width < 960 or image.height < 600 or len(image.resize((80, 50)).getcolors(4000) or []) < 12:
        raise RuntimeError("Capture is blank or too small")
    return image.resize((960, 600), Image.Resampling.LANCZOS)

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    binary = args.binary.resolve(strict=True)
    out = args.output.resolve()
    out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="melt-gallery-") as temporary:
        tmp = Path(temporary)
        env = dict(os.environ)
        for key, part in [("XDG_CONFIG_HOME", "config"), ("XDG_DATA_HOME", "data"), ("XDG_STATE_HOME", "state"), ("XDG_CACHE_HOME", "cache")]:
            (tmp / part).mkdir()
            env[key] = str(tmp / part)
        env["LIBGL_ALWAYS_SOFTWARE"] = "1"
        env["MELTCAD_BACKEND"] = "gl"
        env["MELT3D_CONTROL_TOKEN"] = token = secrets.token_hex(24)
        with socket.socket() as reservation:
            reservation.bind(("127.0.0.1", 0))
            port = reservation.getsockname()[1]

        for file, tag, filename in MODELS:
            models = json.loads((ROOT / "apps/meltcad/library" / file).read_text(encoding="utf-8"))
            item = next(x for x in models["items"] if tag in x["tags"])
            scene = tmp / (filename + ".yura")
            scene.write_text(json.dumps({"groups": [item["group"]]}, ensure_ascii=False), encoding="utf-8")
            run(binary, "--render", scene, out / filename, 440, env=env, timeout=180)
            with Image.open(out / filename) as image:
                image.verify()

        with (tmp / "app.log").open("wb") as log:
            proc = subprocess.Popen([str(binary), "--control", str(port)], cwd=tmp, env=env, stdout=log, stderr=log)
            try:
                deadline = time.monotonic() + 150
                while time.monotonic() < deadline:
                    if proc.poll() is not None:
                        raise RuntimeError("Melt 3D exited before capture")
                    try:
                        command(port, token, "scene.summary")
                        break
                    except (OSError, ValueError, RuntimeError):
                        time.sleep(1)
                else:
                    raise RuntimeError("Melt 3D control channel not ready")

                window = subprocess.check_output(["xdotool", "search", "--onlyvisible", "--name", "Melt 3D|MELTCAD"], text=True).splitlines()[-1]
                run("xdotool", "windowmove", window, 0, 0)
                run("xdotool", "windowsize", window, 1440, 900)
                run("xdotool", "windowfocus", window)
                send = lambda cmd, **kw: command(port, token, cmd, **kw)
                send("scene.new")
                send("shape.add", kind="Sphere", name="Mint", pos=[-14, 0, 26], size=[26, 1, 1], color=[0.15, 0.8, 0.65], blend=22)
                send("shape.add", kind="Sphere", name="Blue", pos=[22, 0, 24], size=[24, 1, 1], color=[0.2, 0.55, 0.95], blend=22)
                send("melt.set", amount=0)
                run("xdotool", "key", "--window", window, "Home")
                time.sleep(4)
                frames, delays = [], []
                def capture(delay=220):
                    time.sleep(0.85)
                    frames.append(screenshot())
                    delays.append(delay)
                capture(700)
                for i in range(1, 13):
                    send("melt.set", amount=round(i * 0.25, 3))
                    capture()
                capture(700)
                for i in range(11, -1, -1):
                    send("melt.set", amount=round(i * 0.25, 3))
                    capture()
                if send("scene.summary")["shape_count"] != 2:
                    raise RuntimeError("Unexpected demo scene")
                # Screen capture, not synthesized interpolation. Verify the actual central viewport changes.
                bounds = (300, 140, 660, 490)
                if ImageChops.difference(frames[0].crop(bounds), frames[12].crop(bounds)).getbbox() is None:
                    raise RuntimeError("Melt changes were not visible in the captured viewport")
                frames[0].save(out / "melt-workflow.gif", save_all=True, append_images=frames[1:],
                               duration=delays, loop=0, optimize=True, disposal=2)
                with Image.open(out / "melt-workflow.gif") as gif:
                    if gif.n_frames < 10:
                        raise RuntimeError("Capture contains too few distinct GIF frames")
            finally:
                proc.terminate()
                try:
                    proc.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()

    revision = subprocess.check_output(["git", "-C", str(ROOT), "rev-parse", "HEAD"], text=True).strip()
    (out / "README.md").write_text(f"""# Melt — actual app captures / 実アプリ作品

[← Showcase](../README.md) · [Download](https://github.com/07egta/melt3D/releases)

## Smooth fusion / なめらか合体

<img src="melt-workflow.gif" width="880" alt="Actual Melt 3D desktop window: two spheres blend as the Melt amount changes">

Real application window, captured on Linux/X11 with the local control API. This is a stepped recording, not a performance benchmark or a Windows hardware test.

## Native library / ライブラリ作品

| Cat / ねこ | Lamp / ランプ | Sports car / スポーツカー |
| :---: | :---: | :---: |
| <img src="cat.png" width="270" alt="Cat model, four rendered views"> | <img src="lamp.png" width="270" alt="Lamp model, four rendered views"> | <img src="sports-car.png" width="270" alt="Sports car model, four rendered views"> |

These are genuine four-view CPU renders from Melt's own model library, not screenshots of the GUI or AI-generated mockups.

Captured source revision: `{revision}`. [Capture script](../capture.py) · [Attribution](../../../ATTRIBUTION.md).
""", encoding="utf-8")
    for name in ["melt-workflow.gif", "cat.png", "lamp.png", "sports-car.png"]:
        data = (out / name).read_bytes()
        if len(data) > 9_000_000:
            raise RuntimeError(f"{name} exceeds gallery size budget")
        print(name, len(data), hashlib.sha256(data).hexdigest())

if __name__ == "__main__":
    main()
