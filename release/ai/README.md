# Mapleus AI Vision (YOLO sidecar)

This folder adds real YOLO object detection to the Mapleus tool.
It is optional: the main C# tool works with template matching without Python.

## 1. Install

```powershell
cd ai
python -m venv .venv
.\.venv\Scripts\activate
pip install -r requirements.txt
```

Python 3.10+ recommended. CUDA GPU is optional; CPU works for YOLOv8n at low FPS.

## 2. Capture training images

Start Mapleus in **windowed mode** (same resolution you will play), then:

```powershell
python capture.py --out dataset/images --interval 1 --count 300
```

Play normally while it captures. 300-500 images per map/monster is enough
for a small YOLOv8n model.

## 3. Label

Label with [Roboflow](https://roboflow.com/) or LabelImg. Use these classes:

- `player`
- `mob`
- `rune`
- `captcha`

Export as **YOLOv8** and place the dataset here:

```text
dataset/
  images/train/*.png
  images/val/*.png
  labels/train/*.txt
  labels/val/*.txt
  data.yaml
```

Example `data.yaml`:

```yaml
path: .
train: images/train
val: images/val
names: [player, mob, rune, captcha]
```

## 4. Train

```powershell
python train.py --data dataset/data.yaml --epochs 100 --imgsz 640 --batch 8
```

The best model is copied to `ai/models/best.pt`.

## 5. Run the sidecar

```powershell
python yolo_sidecar.py --model models/best.pt --out ../ai_targets.json --conf 0.5 --fps 8
```

Or from the C# tool:

1. `인식` tab → check **YOLO 사이드카 사용**
2. Set **신뢰도**
3. Click **YOLO 시작**
4. Start hunting with F5

The sidecar writes `ai_targets.json` about every 125 ms. The C# tool reads it,
selects the nearest `mob`, moves/attacks, and uses the `player` box for position.
If the JSON disappears or is stale, it falls back to template matching.

## 6. Notes

- Starter models are included in `ai/models/` (`crocodile.pt`, `stump.pt`, `wild_boar.pt`)
  from the public MapleStoryAuto project. They are classic MapleStory/Artale models,
  not Mapleus-specific; train your own `best.pt` for best accuracy.
- The sidecar loads every `*.pt` when `best.pt` is absent. Once you train a Mapleus
  model, `best.pt` takes priority.
- YOLO execution needs Python + `ultralytics`. Without them, the C# AI button
  silently uses template matching; no error is shown.
- Keep the game window at a fixed size; the sidecar scales boxes to the C# frame.
- Use `--preview` to see detections.
- If Python is not on PATH, start the sidecar manually and leave the checkbox on.
- For multiple monster types, train one `mob` class first; add classes later.
