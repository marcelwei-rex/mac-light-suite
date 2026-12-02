#!/usr/bin/env python3
import io
import struct
import sys
from PIL import Image


def pack_icns(src_png: str, dst_icns: str) -> None:
    master = Image.open(src_png).convert("RGBA")
    entries = [
        (b"icp4", 16),
        (b"icp5", 32),
        (b"ic11", 32),
        (b"icp6", 64),
        (b"ic12", 64),
        (b"ic07", 128),
        (b"ic13", 256),
        (b"ic08", 256),
        (b"ic14", 512),
        (b"ic09", 512),
        (b"ic10", 1024),
    ]
    chunks = bytearray()
    for tag, px in entries:
        resized = master if master.size == (px, px) else master.resize((px, px), Image.Resampling.LANCZOS)
        buf = io.BytesIO()
        resized.save(buf, format="PNG", optimize=True)
        png_bytes = buf.getvalue()
        chunks += tag
        chunks += struct.pack(">I", len(png_bytes) + 8)
        chunks += png_bytes

    total_len = len(chunks) + 8
    with open(dst_icns, "wb") as f:
        f.write(b"icns")
        f.write(struct.pack(">I", total_len))
        f.write(chunks)
    print(f"wrote {dst_icns} ({total_len} bytes)")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        print("usage: pack-icns.py <src_1024.png> <dst.icns>", file=sys.stderr)
        sys.exit(1)
    pack_icns(sys.argv[1], sys.argv[2])
