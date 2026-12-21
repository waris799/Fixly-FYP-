#!/usr/bin/env python3
"""Reproducible TFLite eval matching Fixly app preprocessing/thresholds.
Usage: python eval_tflite.py --model best.tflite --images DIR --labels DIR
Labels: YOLO txt (class cx cy w h normalized). Classes 0 pothole 1 garbage 2 sewage.
"""
import argparse, hashlib, time
from pathlib import Path
import numpy as np
from PIL import Image

THRESHOLDS = [0.35, 0.35, 0.70]
NAMES = ["pothole", "garbage", "sewage"]

def interpreter(path):
    try:
        from ai_edge_litert.interpreter import Interpreter
    except ImportError:
        from tflite_runtime.interpreter import Interpreter
    i = Interpreter(model_path=path); i.allocate_tensors(); return i

def preprocess(img):
    w, h = img.size; s = 640 / max(w, h)
    nw, nh = round(w * s), round(h * s)
    canvas = Image.new("RGB", (640, 640), (114, 114, 114))
    canvas.paste(img.resize((nw, nh)), ((640 - nw) // 2, (640 - nh) // 2))
    a = np.asarray(canvas, dtype=np.float32) / 255.0
    return a.transpose(2, 0, 1)[None], s, (640 - nw) // 2, (640 - nh) // 2

def iou(a, b):
    x1, y1 = max(a[0], b[0]), max(a[1], b[1]); x2, y2 = min(a[2], b[2]), min(a[3], b[3])
    inter = max(0, x2 - x1) * max(0, y2 - y1)
    ua = (a[2]-a[0])*(a[3]-a[1]) + (b[2]-b[0])*(b[3]-b[1]) - inter
    return inter / ua if ua else 0

def main():
    ap = argparse.ArgumentParser(); ap.add_argument("--model", required=True)
    ap.add_argument("--images", required=True); ap.add_argument("--labels", required=True)
    args = ap.parse_args()
    print("sha256", hashlib.sha256(Path(args.model).read_bytes()).hexdigest())
    interp = interpreter(args.model)
    inp, out = interp.get_input_details()[0], interp.get_output_details()[0]
    print("input", inp["shape"], inp["dtype"], "output", out["shape"], out["dtype"])
    tp = np.zeros(3); fp = np.zeros(3); fn = np.zeros(3); times = []
    for img_path in sorted(Path(args.images).glob("*.*")):
        img = Image.open(img_path).convert("RGB"); W, H = img.size
        x, s, px, py = preprocess(img)
        t = time.time(); interp.set_tensor(inp["index"], x); interp.invoke()
        pred = interp.get_tensor(out["index"])[0]; times.append(time.time() - t)
        dets = []
        for j in range(pred.shape[1]):
            scores = pred[4:, j]; c = int(np.argmax(scores))
            # app rule: highest class clearing its own threshold
            cand = [(scores[k], k) for k in range(3) if scores[k] > THRESHOLDS[k]]
            if not cand: continue
            score, c = max(cand); cx, cy, w, h = pred[:4, j] * 640
            box = [ (cx-w/2-px)/s/W, (cy-h/2-py)/s/H, (cx+w/2-px)/s/W, (cy+h/2-py)/s/H ]
            dets.append((score, c, box))
        dets.sort(reverse=True); kept = []
        for d in dets:
            if all(iou(d[2], k[2]) <= 0.45 for k in kept): kept.append(d)
        label_path = Path(args.labels) / (img_path.stem + ".txt")
        gts = []
        if label_path.exists():
            for line in label_path.read_text().splitlines():
                p = line.split(); c, cx, cy, w, h = int(p[0]), *map(float, p[1:5])
                gts.append([c, [cx-w/2, cy-h/2, cx+w/2, cy+h/2], False])
        for score, c, box in kept:
            hit = next((g for g in gts if not g[2] and g[0] == c and iou(box, g[1]) >= 0.5), None)
            if hit: hit[2] = True; tp[c] += 1
            else: fp[c] += 1
        for g in gts:
            if not g[2]: fn[g[0]] += 1
    for c in range(3):
        p = tp[c] / (tp[c] + fp[c]) if tp[c] + fp[c] else 0
        r = tp[c] / (tp[c] + fn[c]) if tp[c] + fn[c] else 0
        print(f"{NAMES[c]}: TP={int(tp[c])} FP={int(fp[c])} FN={int(fn[c])} P={p:.3f} R={r:.3f}")
    print(f"mean latency {1000*np.mean(times):.1f} ms over {len(times)} images")

if __name__ == "__main__":
    main()
