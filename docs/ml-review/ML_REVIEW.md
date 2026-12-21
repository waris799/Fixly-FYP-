# Fixly ML Review — merged 3-class YOLOv8n (2026-12-21)

No merge, deployment, or retrain in this lane. Measured facts are separated from notebook claims.

## Artifact (measured locally)
- `best.tflite` SHA-256 `196d73ebf9923e9a66ab45521314a35583f2a6ede0980a177a9e22f00ec9b284`, identical in Kaggle download and app asset `assets/models/fixly_merged.tflite`.
- Input float32 NCHW `[1,3,640,640]`, output float32 `[1,7,8400]` (cx,cy,w,h + 3 scores), unquantized FP32. Classes: 0 pothole, 1 garbage, 2 sewage.
- App preprocessing matches: letterbox 640 grey-114, normalize 0..1, channel-planar NCHW, shape asserted at load; per-class thresholds pothole 0.35 / garbage 0.35 / sewage 0.70, class-agnostic NMS IoU 0.45.
- Parity (measured 2026-12-21, local LiteRT): pothole 2/2, garbage 3/3, sewage 1/2, negative 0 detections. PyTorch/TFLite top-class agreement on 3 references (~0.874/0.916/0.874).

## Split lineage (notebook claims, Kaggle Version #2)
- Sources: pothole 665 imgs (cleaned, split 465/100/100, train oversampled x3), garbage capped train 3000/valid 500/test 500, sewage v3 cleaned (stagnant-water cap 800 + waterlogging; standing-water proxy, not true sewage).
- Totals: train 9,450 images (8,520 unique exact hashes; 930 within-train duplicates from oversampling), valid 1,232, test 1,232. Background images: 0 in all splits — background FP rate unmeasured by split metrics.
- Train box support: pothole 4,173, garbage 4,324, sewage 6,542 (sewage-heavy; matches field sewage FPs).
- Config (args.yaml in outputs zip, verified): yolov8n pretrained, epochs 60, batch 32, imgsz 640, seed 42, patience 15.

## Leakage audit
- Exact-hash overlap train/valid, train/test, valid/test: 0 (notebook validation claim).
- dHash near-duplicates: train-valid 91, valid-test 11, train-test present — retrained metrics are optimistic; treat as upper bound, not field performance.
- Original merged run (lost artifact) test mAP50 0.7072 is historical; retrained 0.8540 is a different artifact/split realization. Do not mix.

## Held-out metrics (notebook claims, retrained test)
| class | P | R | mAP50 | mAP50-95 |
|---|---|---|---|---|
| pothole | 0.819 | 0.698 | 0.803 | 0.497 |
| garbage | 0.834 | 0.808 | 0.888 | 0.737 |
| sewage | 0.755 | 0.816 | 0.872 | 0.626 |
| overall | 0.803 | 0.774 | 0.854 | 0.620 |

Confusion (val, from outputs zip SVG, counts incl. background): pothole 190 TP with 1174 background-FN column entries dominating misses; garbage 750 TP; sewage 1188 TP. Background row/column dwarfs class confusion — misses (FN) >> cross-class confusion. Cross-class: pothole→garbage 2, garbage→sewage 9, sewage→garbage 7 (small vs background).

## Field evidence (measured, iQOO Neo 10, 2026-12-21 screenshots)
- Sewage FP: manhole 59%, plain road 75% labelled sewage leak.
- Misses: rubble/garbage no detection, broken road pothole no box, broken stones no box.
- Latency CPU FP32: 853–918 ms/frame. GPU delegate (GPU→NNAPI→XNNPack→CPU) implemented after; GPU latency UNMEASURED until new APK test.

## Reproducible eval
`python docs/ml-review/eval_tflite.py --model assets/models/fixly_merged.tflite --images <dir> --labels <dir>`
Reports per-class P/R at app thresholds, FP/FN counts, mean latency. Requires `ai-edge-litert` (or `tflite-runtime`) + Pillow + numpy.

## Recommendations (not executed)
Balanced retrain: cap sewage, hard negatives (plain road, manhole, wet patches), hard positives (rubble garbage, broken-surface pothole), Punjab field photos, background images in split, dedupe near-duplicates before split, compare YOLOv8s vs n on GPU latency.
