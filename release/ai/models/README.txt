Starter YOLO models
===================

These are public YOLOv8 weights trained on MapleStory Worlds (Artale) classic
monsters by the MapleStoryAuto project:
https://github.com/Jeremyzzzzz/MapleStoryAuto

Included as a starter pack because Mapleus uses similar classic MapleStory
sprites:
  - crocodile.pt   (class: crocodile)
  - stump.pt       (class: stump)
  - wild_boar.pt   (class: wild_boar)

The sidecar loads all *.pt files when best.pt is absent. If you train your own
Mapleus model with ai\train.py, it creates models\best.pt and the sidecar will
use only that model.

These starter models are not guaranteed to detect every Mapleus monster. When
they miss, the C# tool falls back to the captured templates.
