"""Train a YOLOv8 model for Mapleus.

Dataset layout:
  dataset/
    images/train/*.png
    images/val/*.png
    labels/train/*.txt
    labels/val/*.txt
    data.yaml

data.yaml:
  path: .
  train: images/train
  val: images/val
  names: [player, mob, rune, captcha]
"""

from __future__ import annotations

import argparse
import shutil
from pathlib import Path

from ultralytics import YOLO


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--data", default="dataset/data.yaml")
    parser.add_argument("--base", default="yolov8n.pt")
    parser.add_argument("--epochs", type=int, default=100)
    parser.add_argument("--imgsz", type=int, default=640)
    parser.add_argument("--batch", type=int, default=8)
    parser.add_argument("--device", default="")
    parser.add_argument("--out", default="models/best.pt")
    args = parser.parse_args()

    data_path = Path(args.data)
    if not data_path.exists():
        print(f"dataset yaml not found: {data_path}")
        return 1
    model = YOLO(args.base)
    kwargs = {
        "data": str(data_path),
        "epochs": args.epochs,
        "imgsz": args.imgsz,
        "batch": args.batch,
        "project": "runs",
        "name": "mapleus",
        "exist_ok": True,
    }
    if args.device:
        kwargs["device"] = args.device
    model.train(**kwargs)

    best = Path("runs/mapleus/weights/best.pt")
    if best.exists():
        out = Path(args.out)
        out.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(best, out)
        print(f"copied: {out}")
    else:
        print("best.pt not found; check runs/mapleus/weights")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
