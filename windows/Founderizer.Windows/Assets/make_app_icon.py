#!/usr/bin/env python3
"""Writes Founderizer.ico beside this file: the icon of the PC app's programs (Founderizer.App.exe, the launcher
Founderizer.exe and the setup, through ApplicationIcon in Founderizer.Windows/Brand.props) and of its window
(AppWindow.SetIcon).

The art is the Mac's own icon, app/AppIcon-1024.png (make-icon.py: the violet plate and the two white chevrons at 1.1
times the mark's, the owner's yes of 28 October and 3 November 2026), which the iPhone has too. macOS draws that square
in its own rounded frame; Windows draws an icon as it is, so this script gives the plate the corner of the product's
mark (founderizer-mark.svg: rx 116 of 512, as the window's title bar draws it) and makes the corners clear.

--source names another master of 1024 square. A master with its own clear corners keeps them, as the Soft Foundry
app icon (the owner's yes of 5 December 2026, P1: AppIcon-SoftFoundry-macOS-1024.png of its brand pack, a masked
squircle), which Founderizer.ico has been made from since then, until P1 makes it app/AppIcon-1024.png.

Windows reads one picture for each size that it shows: 16 to 48 for the title bar, the taskbar, Alt+Tab and the Start
menu at each display scale, up to 256 for File Explorer's large icons. Each size up to 128 is a 32-bit bitmap with its
mask; 256 is a PNG, as Windows' own icons have it. Run it again after the master changes:

    python3 app/windows/Founderizer.Windows/Assets/make_app_icon.py [--source <master.png>]
"""
import argparse
import io
import pathlib
import struct

from PIL import Image, ImageDraw

here = pathlib.Path(__file__).resolve().parent
target = here / "Founderizer.ico"
SIZES = (16, 20, 24, 32, 40, 48, 64, 96, 128, 256)
CORNER = 116 / 512  # the mark's plate: rx 116 of its 512


def art(source):
    """The master with clear corners: its own, or the mark's corner, drawn at four times its size, then made smaller,
    so the edge is smooth."""
    square = Image.open(source).convert("RGBA")
    if square.width != square.height:
        raise SystemExit(f"{source}: a master is square, not {square.width} x {square.height}")
    side = square.width
    corners = [(0, 0), (side - 1, 0), (0, side - 1), (side - 1, side - 1)]
    if all(square.getpixel(corner)[3] == 0 for corner in corners):
        return square
    big = side * 4
    mask = Image.new("L", (big, big), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, big - 1, big - 1), radius=round(big * CORNER), fill=255)
    square.putalpha(mask.resize((side, side), Image.LANCZOS))
    return square


def scaled(picture, size):
    # Premultiplied while it is made smaller, so that no dark fringe comes from the clear corners.
    return picture.convert("RGBa").resize((size, size), Image.LANCZOS).convert("RGBA")


def bitmap(picture):
    """One entry as Windows' icon format has it: a BITMAPINFOHEADER of twice the height, the BGRA rows from the bottom,
    and the 1-bit mask (all clear: the alpha says it)."""
    size = picture.width
    header = struct.pack("<IiiHHIIiiII", 40, size, size * 2, 1, 32, 0, 0, 0, 0, 0, 0)
    rows = []
    for y in range(size - 1, -1, -1):
        for x in range(size):
            r, g, b, a = picture.getpixel((x, y))
            rows.append(bytes((b, g, r, a)))
    mask_row = ((size + 31) // 32) * 4
    return header + b"".join(rows) + bytes(mask_row * size)


def png(picture):
    data = io.BytesIO()
    picture.save(data, format="PNG", optimize=True)
    return data.getvalue()


def main():
    parser = argparse.ArgumentParser(description="Writes Founderizer.ico from a master of 1024 square.")
    parser.add_argument("--source", type=pathlib.Path, default=here.parents[2] / "AppIcon-1024.png",
                        help="the master (default: the Mac's app/AppIcon-1024.png)")
    picture = art(parser.parse_args().source)
    images = [(size, png(scaled(picture, size)) if size == 256 else bitmap(scaled(picture, size))) for size in SIZES]
    out = io.BytesIO()
    out.write(struct.pack("<HHH", 0, 1, len(images)))
    offset = 6 + 16 * len(images)
    for size, data in images:
        side = 0 if size == 256 else size
        out.write(struct.pack("<BBBBHHII", side, side, 0, 0, 1, 32, len(data), offset))
        offset += len(data)
    for _, data in images:
        out.write(data)
    target.write_bytes(out.getvalue())
    print(f"{target.name}: {', '.join(str(s) for s in SIZES)} px, {len(out.getvalue())} bytes")


if __name__ == "__main__":
    main()
