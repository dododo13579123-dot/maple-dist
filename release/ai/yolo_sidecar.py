"""YOLO sidecar for the Mapleus tool.

It watches the Mapleus client, runs a trained YOLO model, and writes
`ai_targets.json` next to the tool. The C# app reads that file when
"YOLO 사이드카 사용" is enabled.

Example:
  python yolo_sidecar.py --model models/best.pt --out ../ai_targets.json
"""

from __future__ import annotations

import argparse
import json
import os
import time
from pathlib import Path
from typing import Iterable, List, Optional

import cv2
import mss
import numpy as np
import win32gui

from winutil import find_game_window

try:
    from ultralytics import YOLO
except Exception as exc:  # pragma: no cover - user environment
    YOLO = None
    IMPORT_ERROR = exc
else:
    IMPORT_ERROR = None


def _names(model: "YOLO") -> Iterable[str]:
    names = getattr(model, "names", None)
    if isinstance(names, dict):
        return [str(names[i]) for i in sorted(names)]
    if isinstance(names, (list, tuple)):
        return [str(x) for x in names]
    return []


def _atomic_write(path: Path, payload: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(json.dumps(payload, ensure_ascii=False), encoding="utf-8")
    os.replace(tmp, path)


def _write_empty(path: Path, width: int, height: int) -> None:
    _atomic_write(
        path,
        {"ts": time.time(), "frame": {"w": width, "h": height}, "detections": []},
    )


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", default="models/best.pt")
    parser.add_argument("--out", default="../ai_targets.json")
    parser.add_argument("--process", default="msw.exe")
    parser.add_argument("--title", default="")
    parser.add_argument("--conf", type=float, default=0.5)
    parser.add_argument("--fps", type=float, default=8.0)
    parser.add_argument("--classes", default="")
    parser.add_argument("--preview", action="store_true")
    parser.add_argument("--once", action="store_true")
    parser.add_argument("--log", default="ai_sidecar.log")
    args = parser.parse_args()

    if YOLO is None:
        print(f"ultralytics import failed: {IMPORT_ERROR}")
        return 1
    model_path = Path(args.model)
    if not model_path.exists():
        print(f"model not found: {model_path}")
        print("train one with train.py or put best.pt in ai/models/")
        return 1

    model = YOLO(str(model_path))
    names = _names(model)
    wanted = {x.strip().lower() for x in args.classes.split(",") if x.strip()}
    out_path = Path(args.out)
    log_path = Path(args.log)
    frame_interval = 1.0 / max(1.0, args.fps)
    last_frame = 0.0

    print(f"model: {model_path}")
    print(f"classes: {', '.join(names) if names else 'model default'}")
    print(f"out: {out_path.resolve()}")

    window = None
    last_find = 0.0
    with mss.mss() as sct:
        while True:
            now_find = time.time()
            if window is None or not win32gui.IsWindow(window.hwnd) or now_find - last_find > 2.0:
                window = find_game_window(args.process, args.title or None)
                last_find = now_find
            if window is None:
                print("waiting for Mapleus window...")
                time.sleep(1.0)
                continue
            region = {
                "left": window.left,
                "top": window.top,
                "width": window.width,
                "height": window.height,
            }
            now = time.perf_counter()
            if now - last_frame < frame_interval:
                time.sleep(0.01)
                continue
            last_frame = now
            frame = np.array(sct.grab(region))[:, :, :3]
            results = model.predict(frame, conf=args.conf, verbose=False)
            detections: List[dict] = []
            annotated = frame.copy()
            for result in results:
                boxes = getattr(result, "boxes", None)
                if boxes is None:
                    continue
                for i in range(len(boxes)):
                    cls_id = int(boxes.cls[i].item())
                    label = names[cls_id] if cls_id < len(names) else str(cls_id)
                    if wanted and label.lower() not in wanted:
                        continue
                    conf = float(boxes.conf[i].item())
                    x1, y1, x2, y2 = [float(v) for v in boxes.xyxy[i].tolist()]
                    detections.append(
                        {
                            "label": label,
                            "conf": round(conf, 4),
                            "x": round(x1, 1),
                            "y": round(y1, 1),
                            "w": round(max(1.0, x2 - x1), 1),
                            "h": round(max(1.0, y2 - y1), 1),
                        }
                    )
                    if args.preview:
                        cv2.rectangle(annotated, (int(x1), int(y1)), (int(x2), int(y2)), (0, 0, 255), 2)
                        cv2.putText(
                            annotated,
                            f"{label} {conf:.2f}",
                            (int(x1), max(16, int(y1) - 6)),
                            cv2.FONT_HERSHEY_SIMPLEX,
                            0.5,
                            (0, 0, 255),
                            1,
                            cv2.LINE_AA,
                        )
            _atomic_write(
                out_path,
                {
                    "ts": time.time(),
                    "frame": {"w": window.width, "h": window.height},
                    "detections": detections,
                },
            )
            log_path.write_text(
                f"{time.strftime('%H:%M:%S')} frame={window.width}x{window.height} det={len(detections)}\n",
                encoding="utf-8",
            )
            if args.preview:
                cv2.imshow("Mapleus YOLO", annotated)
                if cv2.waitKey(1) & 0xFF == ord("q"):
                    break
            if args.once:
                break
    if args.preview:
        cv2.destroyAllWindows()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
