#!/usr/bin/env python3
"""Regenerate launcher assets from the SVG (requires rsvg-convert and Pillow)."""

import io
import json
from pathlib import Path
import subprocess
import xml.etree.ElementTree as ET

from PIL import Image


ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "apps/calendar"
SOURCE = APP / "branding/app-icon.svg"
RES = APP / "android/app/src/main/res"
IOS = APP / "ios/Runner/Assets.xcassets/AppIcon.appiconset"
SVG = "{http://www.w3.org/2000/svg}"
ANDROID = "http://schemas.android.com/apk/res/android"


def write_xml(path, content):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content + "\n", encoding="utf-8")


def main():
    source = ET.parse(SOURCE).getroot()
    background = source.find(f"{SVG}rect").attrib["fill"]
    mark = source.find(f"{SVG}g")
    rendered = subprocess.run(
        ["rsvg-convert", "--width", "4096", "--height", "4096", str(SOURCE)],
        check=True, capture_output=True,
    ).stdout
    master = Image.open(io.BytesIO(rendered)).convert("RGB")

    def png(path, size):
        path.parent.mkdir(parents=True, exist_ok=True)
        master.resize((size, size), Image.Resampling.LANCZOS).save(path)

    png(APP / "branding/app-icon.png", 1024)
    for density, size in {"mdpi": 48, "hdpi": 72, "xhdpi": 96,
                          "xxhdpi": 144, "xxxhdpi": 192}.items():
        png(RES / f"mipmap-{density}/ic_launcher.png", size)
    for entry in json.loads((IOS / "Contents.json").read_text())["images"]:
        size = round(float(entry["size"].split("x")[0]) * float(entry["scale"][:-1]))
        png(IOS / entry["filename"], size)

    # The same SVG paths drive Android's adaptive foreground and themed mask.
    paths = []
    mapping = {"d": "pathData", "fill": "fillColor", "stroke": "strokeColor",
               "stroke-width": "strokeWidth", "stroke-linecap": "strokeLineCap"}
    for element in mark:
        attributes = {f"android:{mapping[key]}":
                      ("#00000000" if value == "none" else value)
                      for key, value in element.attrib.items()}
        if "fill" not in element.attrib:
            attributes["android:fillColor"] = "#00000000"
        path = ET.Element("path", attributes)
        paths.append("    " + ET.tostring(path, encoding="unicode"))
    # Extra inset keeps the complete mark inside circular/squircle launcher masks.
    vector = (
        f'<vector xmlns:android="{ANDROID}" android:width="108dp" '
        'android:height="108dp" android:viewportWidth="1024" android:viewportHeight="1024">\n'
        '  <group android:pivotX="512" android:pivotY="512" '
        'android:scaleX="0.75" android:scaleY="0.75">\n'
        + "\n".join(paths) + '\n  </group>\n</vector>'
    )
    write_xml(RES / "drawable/ic_launcher_foreground.xml", vector)
    write_xml(RES / "values/ic_launcher_colors.xml",
              f'<resources><color name="ic_launcher_background">{background}</color></resources>')
    adaptive = (
        f'<adaptive-icon xmlns:android="{ANDROID}">\n'
        '  <background android:drawable="@color/ic_launcher_background"/>\n'
        '  <foreground android:drawable="@drawable/ic_launcher_foreground"/>\n'
    )
    write_xml(RES / "mipmap-anydpi-v26/ic_launcher.xml", adaptive + '</adaptive-icon>')
    write_xml(RES / "mipmap-anydpi-v33/ic_launcher.xml", adaptive +
              '  <monochrome android:drawable="@drawable/ic_launcher_foreground"/>\n</adaptive-icon>')


if __name__ == "__main__":
    main()
