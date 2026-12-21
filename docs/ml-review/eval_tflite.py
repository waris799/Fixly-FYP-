#!/usr/bin/env python3
"""Reproducible TFLite eval matching Fixly app preprocessing/thresholds.

Usage: python eval_tflite.py --model assets/models/fixly_merged.tflite \
           --images DIR --labels DIR
Labels: YOLO txt (class cx cy w h normalized). Classes 0 pothole
1 garbage 2 sewage (already remapped to merged-model class ids).

App parity (lib/services/detection_service.dart):
- Letterbox.fit: scale = min(640/W, 640/H); resized dims are
  (W*scale).round() / (H*scale).round() with Dart rounding (half away
  from zero, not Python banker's rounding); padX/padY are the exact
  halves (640-resized)/2 and may be x.5.
- _preprocess: linear interpolation resize, grey-114 canvas, image
  pasted at (padX.round(), padY.round()) -- rounded placement -- then
  normalized 0..1 float32 NCHW [1,3,640,640].
- parseYoloOutput: cx/cy/w/h are normalized 0..1 relative to the
  letterboxed input (NOT pixels; never scaled up by the input size).
  Boxes are mapped back with the *unrounded* pad (Letterbox.toSource),
  clamped to 0..1, and dropped if width/height <= 0 before or after
  clamping. A candidate is labelled by its highest-scoring class that
  strictly clears that class's own threshold; class-agnostic NMS
  suppresses IoU > 0.45.
- Latency: two numbers are reported. "inference-only" is
  set_tensor+invoke+get_tensor. "end-to-end" is letterbox/preprocess +
  inference + parse/NMS, matching the app's DetectionResult.latencyMs
  scope (which excludes image decode/EXIF and model load). Neither is
  on-device latency; both are this host's CPU numbers.
"""
import argparse, hashlib, math, time
from pathlib import Path
import numpy as np
from PIL import Image

THRESHOLDS = [0.35, 0.35, 0.70]
NAMES = ["pothole", "garbage", "sewage"]
SIZE = 640


def dart_round(v):
    """Dart double.round(): half away from zero."""
    return math.floor(v + 0.5) if v >= 0 else math.ceil(v - 0.5)


def interpreter(path):
    try:
        from ai_edge_litert.interpreter import Interpreter
    except ImportError:
        from tflite_runtime.interpreter import Interpreter
    i = Interpreter(model_path=path); i.allocate_tensors(); return i


def preprocess(img):
    """Returns (input array, letterbox dict) exactly as the app builds it."""
    w, h = img.size
    scale = min(SIZE / w, SIZE / h)
    nw, nh = dart_round(w * scale), dart_round(h * scale)
    pad_x, pad_y = (SIZE - nw) / 2, (SIZE - nh) / 2  # exact, may be x.5
    canvas = Image.new("RGB", (SIZE, SIZE), (114, 114, 114))
    # App: img.copyResize(interpolation: linear), pasted at rounded pad.
    canvas.paste(
        img.resize((nw, nh), Image.BILINEAR),
        (dart_round(pad_x), dart_round(pad_y)),
    )
    a = np.asarray(canvas, dtype=np.float32) / 255.0
    lb = {"scale": scale, "pad_x": pad_x, "pad_y": pad_y, "w": w, "h": h}
    return a.transpose(2, 0, 1)[None], lb


def to_source(box, lb):
    """Normalized letterbox-space box -> normalized source box.

    Equivalent to the app's Letterbox.toSource, written in normalized
    coordinates: subtract the pad fraction, divide by the fraction of
    the input the source image occupies. Coordinates stay 0..1-scale;
    they are not converted to pixels.
    """
    def x(v):
        return (v - lb["pad_x"] / SIZE) / (lb["scale"] * lb["w"] / SIZE)

    def y(v):
        return (v - lb["pad_y"] / SIZE) / (lb["scale"] * lb["h"] / SIZE)

    return [x(box[0]), y(box[1]), x(box[2]), y(box[3])]


def parse_output(pred, lb):
    """pred: [7, N] cx,cy,w,h (normalized) + 3 scores. App rules."""
    dets = []
    for j in range(pred.shape[1]):
        scores = pred[4:, j]
        # app rule: highest class strictly clearing its own threshold
        cand = [(float(scores[k]), k) for k in range(3)
                if scores[k] > THRESHOLDS[k]]
        if not cand:
            continue
        score, c = max(cand)
        cx, cy, w, h = (float(v) for v in pred[:4, j])  # normalized 0..1
        if w <= 0 or h <= 0:
            continue
        box = to_source([cx - w / 2, cy - h / 2, cx + w / 2, cy + h / 2], lb)
        box = [min(1.0, max(0.0, v)) for v in box]  # app clamp 0..1
        if box[2] - box[0] <= 0 or box[3] - box[1] <= 0:
            continue
        dets.append((score, c, box))
    dets.sort(key=lambda d: d[0], reverse=True)
    kept = []
    for d in dets:  # class-agnostic NMS, suppress IoU > 0.45
        if all(iou(d[2], k[2]) <= 0.45 for k in kept):
            kept.append(d)
    return kept


def iou(a, b):
    x1, y1 = max(a[0], b[0]), max(a[1], b[1])
    x2, y2 = min(a[2], b[2]), min(a[3], b[3])
    inter = max(0, x2 - x1) * max(0, y2 - y1)
    ua = (a[2]-a[0])*(a[3]-a[1]) + (b[2]-b[0])*(b[3]-b[1]) - inter
    return inter / ua if ua else 0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", required=True)
    ap.add_argument("--images", required=True)
    ap.add_argument("--labels", required=True)
    args = ap.parse_args()
    print("sha256", hashlib.sha256(Path(args.model).read_bytes()).hexdigest())
    interp = interpreter(args.model)
    inp, out = interp.get_input_details()[0], interp.get_output_details()[0]
    print("input", inp["shape"], inp["dtype"],
          "output", out["shape"], out["dtype"])
    tp = np.zeros(3); fp = np.zeros(3); fn = np.zeros(3)
    infer_times = []; e2e_times = []; n_images = 0
    for img_path in sorted(Path(args.images).glob("*.*")):
        img = Image.open(img_path).convert("RGB")
        n_images += 1
        t_e2e = time.perf_counter()
        x, lb = preprocess(img)
        t = time.perf_counter()
        interp.set_tensor(inp["index"], x); interp.invoke()
        pred = interp.get_tensor(out["index"])[0]
        infer_times.append(time.perf_counter() - t)
        kept = parse_output(pred, lb)
        e2e_times.append(time.perf_counter() - t_e2e)
        label_path = Path(args.labels) / (img_path.stem + ".txt")
        gts = []
        if label_path.exists():
            for line in label_path.read_text().splitlines():
                if not line.strip():
                    continue
                p = line.split(); c, cx, cy, w, h = int(p[0]), *map(float, p[1:5])
                gts.append([c, [cx-w/2, cy-h/2, cx+w/2, cy+h/2], False])
        for score, c, box in kept:
            hit = next((g for g in gts
                        if not g[2] and g[0] == c and iou(box, g[1]) >= 0.5), None)
            if hit:
                hit[2] = True; tp[c] += 1
            else:
                fp[c] += 1
        for g in gts:
            if not g[2]:
                fn[g[0]] += 1
    for c in range(3):
        p = tp[c] / (tp[c] + fp[c]) if tp[c] + fp[c] else 0
        r = tp[c] / (tp[c] + fn[c]) if tp[c] + fn[c] else 0
        print(f"{NAMES[c]}: TP={int(tp[c])} FP={int(fp[c])} FN={int(fn[c])} "
              f"P={p:.3f} R={r:.3f}")
    print(f"images {n_images}")
    print(f"mean inference-only latency "
          f"{1000*np.mean(infer_times):.1f} ms over {len(infer_times)} images "
          f"(set_tensor+invoke+get_tensor, host CPU)")
    print(f"mean end-to-end latency "
          f"{1000*np.mean(e2e_times):.1f} ms over {len(e2e_times)} images "
          f"(letterbox/preprocess+inference+parse/NMS, excl. decode/load, "
          f"host CPU; app latencyMs scope)")


if __name__ == "__main__":
    main()
