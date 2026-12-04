"""Capture Mapleus client frames for YOLO labeling.

Run this while playing normally. Save 300-500 frames per map/monster set.
"""

from __future__ import annotations

import argparse
import time
from pathlib import Path

import cv2
import mss
import numpy as np

from winutil import find_game_window


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", default="dataset/images")
    parser.add_argument("--interval", type=float, default=1.0)
    parser.add_argument("--count", type=int, default=300)
    parser.add_argument("--process", default="msw.exe")
    parser.add_argument("--title", default="")
    parser.add_argument("--prefix", default="mapleus")
    args = parser.parse_args()

    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    window = find_game_window(args.process, args.title or None)
    if window is None:
        print("game window not found; start Mapleus in windowed mode")
        return 1
    print(f"window: {window.title} {window.width}x{window.height}")

    saved = 0
    with mss.mss() as sct:
        region = {"left": window.left, "top": window.top, "width": window.width, "height": window.height}
        while saved < args.count:
            frame = np.array(sct.grab(region))[:, :, :3]
            name = out / f"{args.prefix}_{int(time.time() * 1000)}_{saved:04d}.png"
            cv2.imwrite(str(name), frame)
            saved += 1
            print(f"{saved}/{args.count} {name.name}")
            time.sleep(max(0.05, args.interval))
    print("done")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
