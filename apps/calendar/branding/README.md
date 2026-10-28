# Calendar icon

The monochrome calendar and its three event blocks echo the app's three-day view.
Colours match the app's `Ink` palette. The SVG is the editable source; the opaque
1024px PNG is also suitable for previews. Platform assets are checked in, so a
normal Flutter build needs no graphics tooling.

To regenerate all Android and iOS sizes from the repository root, install
`rsvg-convert` (librsvg) and Python Pillow, then run:

```sh
python3 tool/generate_icons.py
```

The script also derives Android adaptive and themed icons from the same paths,
with an inset for launcher masks. iOS PNGs are RGB with no alpha or baked-in
corner mask; the OS supplies the final shape.
