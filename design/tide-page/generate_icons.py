"""Regenerate launcher assets from tide-page.svg with Chrome and Pillow."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

from PIL import Image


HERE = Path(__file__).resolve().parent
APP = HERE.parents[1] / "app"
RES = APP / "android/app/src/main/res"
CHROME = (os.environ.get("CHROME") or shutil.which("google-chrome")
          or shutil.which("chromium") or "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
SAMPLE = Image.Resampling.LANCZOS


def render(tmp, svg):
    page = tmp / "icon.html"
    page.write_text('<style>*{margin:0}svg{display:block;width:1024px;height:1024px}</style>' + svg)
    png = tmp / "icon.png"
    subprocess.run([CHROME, "--headless", f"--user-data-dir={tmp / 'profile'}",
                    "--window-size=1024,1024", "--force-device-scale-factor=1",
                    "--default-background-color=00000000", "--hide-scrollbars",
                    f"--screenshot={png}", page.as_uri()], check=True, stderr=subprocess.DEVNULL)
    return Image.open(png).convert("RGBA")


def padded(image, fraction):
    canvas = Image.new("RGBA", image.size)
    side = round(image.width * fraction)
    offset = (image.width - side) // 2
    canvas.alpha_composite(image.resize((side, side), SAMPLE), (offset, offset))
    return canvas


def catalog(platform, master):
    folder = APP / platform / "Runner/Assets.xcassets/AppIcon.appiconset"
    images = json.loads((folder / "Contents.json").read_text())["images"]
    for entry in images:
        side = round(float(entry["size"].split("x")[0]) * int(entry["scale"][:-1]))
        master.resize((side, side), SAMPLE).save(folder / entry["filename"])


def main():
    svg = (HERE / "tide-page.svg").read_text()
    with tempfile.TemporaryDirectory() as tmp:
        rounded = render(Path(tmp), svg)
        square = render(Path(tmp), svg.replace('rx="28"', 'rx="0"'))
        foreground = render(Path(tmp), svg.replace('fill="url(#sea)"', 'fill="none"'))
    assert square.getchannel("A").getextrema() == (255, 255)
    assert rounded.getpixel((0, 0))[3] == 0 and rounded.getpixel((64, 512))[3] == 255
    catalog("ios", square.convert("RGB"))
    catalog("macos", padded(rounded, 0.81))
    rounded.resize((128, 128), SAMPLE).save(APP / "assets/tide-page.png")
    rounded.save(APP / "windows/runner/resources/app_icon.ico",
                 sizes=[(s, s) for s in (16, 20, 24, 32, 40, 48, 64, 128, 256)])
    square.convert("RGB").resize((512, 512), SAMPLE).save(HERE / "google-play-512.png")
    # A 108dp adaptive layer has a 66dp safe zone; keep both pen and pages inside it.
    layer = padded(foreground, 0.66)
    for density, scale in (("mdpi", 1), ("hdpi", 1.5), ("xhdpi", 2),
                           ("xxhdpi", 3), ("xxxhdpi", 4)):
        folder = RES / ("mipmap-" + density)
        for name, master, dp in (("ic_launcher", rounded, 48), ("ic_launcher_foreground", layer, 108)):
            side = int(dp * scale)
            master.resize((side, side), SAMPLE).save(folder / (name + ".png"))


if __name__ == "__main__":
    main()
