"""Generates a high-resolution cyberpunk macOS AppIcon.icns for Tandem.app."""

from __future__ import annotations

import subprocess
from pathlib import Path
from PIL import Image, ImageDraw


def draw_tandem_icon(size: int = 1024) -> Image.Image:
    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    draw = ImageDraw.Draw(img)

    pad = int(size * 0.08)
    box = [pad, pad, size - pad, size - pad]
    radius = int(size * 0.21)

    # Deep void obsidian squircle background
    draw.rounded_rectangle(box, radius=radius, fill=(7, 9, 16, 255), outline=(173, 88, 252, 255), width=max(4, size // 42))

    # Inner subtle emerald border glow
    inner_pad = pad + max(6, size // 36)
    draw.rounded_rectangle(
        [inner_pad, inner_pad, size - inner_pad, size - inner_pad],
        radius=int(radius * 0.86),
        outline=(0, 255, 157, 110),
        width=max(2, size // 96),
    )

    # Cyberpunk corner L-brackets
    c_pad = int(size * 0.21)
    c_len = int(size * 0.12)
    bw = max(4, size // 28)
    emerald = (0, 255, 157, 255)
    violet = (173, 88, 252, 255)
    cyan = (34, 211, 238, 255)

    # Top-left & bottom-right in Neon Emerald; Top-right & bottom-left in Cyber Violet
    draw.line([(c_pad, c_pad + c_len), (c_pad, c_pad), (c_pad + c_len, c_pad)], fill=emerald, width=bw)
    draw.line([(size - c_pad - c_len, size - c_pad), (size - c_pad, size - c_pad), (size - c_pad, size - c_pad - c_len)], fill=emerald, width=bw)
    draw.line([(size - c_pad - c_len, c_pad), (size - c_pad, c_pad), (size - c_pad, c_pad + c_len)], fill=violet, width=bw)
    draw.line([(c_pad, size - c_pad - c_len), (c_pad, size - c_pad), (c_pad + c_len, size - c_pad)], fill=violet, width=bw)

    # Central dual-brain Tandem targeting rings (Split Control motif)
    cx, cy = size // 2, size // 2
    r_outer = int(size * 0.19)
    r_mid = int(size * 0.115)
    r_core = int(size * 0.045)

    draw.ellipse([cx - r_outer, cy - r_outer, cx + r_outer, cy + r_outer], outline=violet, width=max(3, size // 34))
    draw.ellipse([cx - r_mid, cy - r_mid, cx + r_mid, cy + r_mid], outline=cyan, width=max(3, size // 44))
    draw.ellipse([cx - r_core, cy - r_core, cx + r_core, cy + r_core], fill=emerald)

    # Tactical reticle crosshairs
    gap = int(size * 0.075)
    arm = int(size * 0.25)
    cw = max(3, size // 40)
    draw.line([(cx - arm, cy), (cx - gap, cy)], fill=emerald, width=cw)
    draw.line([(cx + gap, cy), (cx + arm, cy)], fill=emerald, width=cw)
    draw.line([(cx, cy - arm), (cx, cy - gap)], fill=emerald, width=cw)
    draw.line([(cx, cy + gap), (cx, cy + arm)], fill=emerald, width=cw)

    return img


def build_icns(output_icns: Path) -> None:
    iconset_dir = output_icns.parent / "AppIcon.iconset"
    iconset_dir.mkdir(parents=True, exist_ok=True)
    master = draw_tandem_icon(1024)

    specs = [
        ("icon_16x16.png", 16),
        ("icon_16x16@2x.png", 32),
        ("icon_32x32.png", 32),
        ("icon_32x32@2x.png", 64),
        ("icon_128x128.png", 128),
        ("icon_128x128@2x.png", 256),
        ("icon_256x256.png", 256),
        ("icon_256x256@2x.png", 512),
        ("icon_512x512.png", 512),
        ("icon_512x512@2x.png", 1024),
    ]
    for filename, px in specs:
        resized = master.resize((px, px), Image.Resampling.LANCZOS)
        resized.save(iconset_dir / filename, format="PNG")

    subprocess.run(
        ["/usr/bin/iconutil", "-c", "icns", str(iconset_dir), "-o", str(output_icns)],
        check=True,
    )


if __name__ == "__main__":
    out = Path(__file__).resolve().parent.parent / "dist" / "AppIcon.icns"
    out.parent.mkdir(parents=True, exist_ok=True)
    build_icns(out)
    print(f"Generated {out}")
