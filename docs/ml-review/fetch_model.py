#!/usr/bin/env python3
"""Fetch + verify the Fixly merged TFLite model artifact.

The model binary is NOT in git: the apk-tflite-build tree has no
assets/ directory even though pubspec.yaml requires
assets/models/fixly_merged.tflite, so a reproducible APK build is
blocked until a fetch step like this one runs in the workflow before
`flutter pub get` / `flutter build apk`.

This script downloads the artifact, verifies its SHA-256, and only
then places it at assets/models/fixly_merged.tflite. On hash mismatch
it aborts and leaves any existing file untouched.

Sources (pick one):
  1. Direct URL (GitHub release asset / workflow artifact / any HTTPS
     link to the .tflite or to a .zip containing it):
         python3 docs/ml-review/fetch_model.py --url <URL>
     or set FIXLY_MODEL_URL. DEFAULT_MODEL_URL below is a placeholder:
     fill it in once a durable release asset exists, e.g.
     https://github.com/waris799/Fixly-FYP-/releases/download/<tag>/fixly_merged.tflite
     Do not use expiring file-host links; the build must stay
     reproducible after they die.
  2. Kaggle dataset lucifer490/fixly-merged-v1-outputs (private;
     needs Kaggle API credentials in KAGGLE_USERNAME/KAGGLE_KEY or
     ~/.kaggle/kaggle.json):
         python3 docs/ml-review/fetch_model.py --source kaggle
  3. A local copy already on disk (offline / manual download):
         python3 docs/ml-review/fetch_model.py --from-file best.tflite

Verify an existing asset without downloading:
    python3 docs/ml-review/fetch_model.py --check-only

Stdlib only, so it can run in CI before any pip install.
"""
import argparse, base64, hashlib, io, json, os, shutil, sys, tempfile
import urllib.request, zipfile
from pathlib import Path

EXPECTED_SHA256 = (
    "196d73ebf9923e9a66ab45521314a35583f2a6ede0980a177a9e22f00ec9b284"
)
KAGGLE_DATASET = "lucifer490/fixly-merged-v1-outputs"
# Placeholder: set to a durable GitHub release-asset URL when published,
# or pass --url / FIXLY_MODEL_URL. Empty means "not published yet".
DEFAULT_MODEL_URL = ""

REPO_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_DEST = REPO_ROOT / "assets" / "models" / "fixly_merged.tflite"


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def extract_tflite(data: bytes) -> bytes:
    """Return .tflite bytes from raw bytes or a zip containing one."""
    if not zipfile.is_zipfile(io.BytesIO(data)):
        return data
    with zipfile.ZipFile(io.BytesIO(data)) as z:
        names = [n for n in z.namelist() if n.lower().endswith(".tflite")]
        if not names:
            # A .tflite with appended metadata is itself zip-readable
            # (metadata.json entry); treat it as the raw model and let
            # the SHA-256 check judge it.
            return data
        for preferred in ("fixly_merged.tflite", "best.tflite"):
            match = [n for n in names if Path(n).name == preferred]
            if match:
                print(f"extracting {match[0]} from zip")
                return z.read(match[0])
        if len(names) > 1:
            sys.exit(f"error: zip has multiple .tflite files {names}; "
                     "refusing to guess")
        print(f"extracting {names[0]} from zip")
        return z.read(names[0])


def download(url: str, headers=None) -> bytes:
    req = urllib.request.Request(url, headers=headers or {})
    with urllib.request.urlopen(req) as resp:  # noqa: S310 (configured URL)
        return resp.read()


def kaggle_headers():
    user = os.environ.get("KAGGLE_USERNAME")
    key = os.environ.get("KAGGLE_KEY")
    if not (user and key):
        cfg = Path.home() / ".kaggle" / "kaggle.json"
        if cfg.exists():
            creds = json.loads(cfg.read_text())
            user, key = creds.get("username"), creds.get("key")
    if not (user and key):
        sys.exit(
            "error: Kaggle source needs credentials "
            "(KAGGLE_USERNAME/KAGGLE_KEY or ~/.kaggle/kaggle.json); "
            f"dataset {KAGGLE_DATASET} is private. "
            "Alternatively use --url / FIXLY_MODEL_URL."
        )
    token = base64.b64encode(f"{user}:{key}".encode()).decode()
    return {"Authorization": f"Basic {token}"}


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--source", choices=["url", "kaggle"], default="url")
    ap.add_argument("--url", default=os.environ.get("FIXLY_MODEL_URL",
                                                    DEFAULT_MODEL_URL),
                    help="direct URL to .tflite or .zip containing it "
                         "(default: $FIXLY_MODEL_URL)")
    ap.add_argument("--kaggle-dataset", default=KAGGLE_DATASET)
    ap.add_argument("--from-file", help="local .tflite/.zip to verify+place")
    ap.add_argument("--dest", default=str(DEFAULT_DEST),
                    help=f"destination (default {DEFAULT_DEST})")
    ap.add_argument("--sha256", default=EXPECTED_SHA256,
                    help="expected SHA-256 (default: pinned artifact)")
    ap.add_argument("--check-only", action="store_true",
                    help="verify --dest exists and matches; no download")
    args = ap.parse_args()
    dest = Path(args.dest)

    if args.check_only:
        if not dest.exists():
            sys.exit(f"error: {dest} missing; run fetch_model.py to get it")
        digest = sha256(dest.read_bytes())
        print(f"{dest} sha256 {digest}")
        if digest != args.sha256:
            sys.exit(f"error: hash mismatch, expected {args.sha256}")
        print("OK: model artifact verified")
        return

    if args.from_file:
        data = Path(args.from_file).read_bytes()
        origin = args.from_file
    elif args.source == "kaggle":
        url = ("https://www.kaggle.com/api/v1/datasets/download/"
               + args.kaggle_dataset)
        print(f"downloading Kaggle dataset {args.kaggle_dataset}")
        data = download(url, kaggle_headers())
        origin = f"kaggle:{args.kaggle_dataset}"
    else:
        if not args.url:
            sys.exit(
                "error: no model URL configured. Pass --url, set "
                "FIXLY_MODEL_URL, publish a GitHub release asset and set "
                "DEFAULT_MODEL_URL, or use --source kaggle / --from-file."
            )
        print(f"downloading {args.url}")
        data = download(args.url)
        origin = args.url

    model = extract_tflite(data)
    digest = sha256(model)
    print(f"downloaded from {origin}: {len(model)} bytes, sha256 {digest}")
    if digest != args.sha256:
        sys.exit(f"error: hash mismatch, expected {args.sha256}; "
                 "not placing file")

    dest.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=dest.parent, delete=False) as tmp:
        tmp.write(model)
        tmp_path = Path(tmp.name)
    shutil.move(tmp_path, dest)  # atomic-ish replace after verification
    print(f"OK: verified model placed at {dest}")


if __name__ == "__main__":
    main()
