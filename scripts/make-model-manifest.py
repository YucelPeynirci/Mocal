#!/usr/bin/env python3 -I
"""Pin the single supported checkpoint: repo revision, file sizes and SHA-256 (release-time tool).
Usage: make-model-manifest.py [revision] > release/model-manifest.json
The revision defaults to the pinned one below, so the output is reproducible. Large files take
their SHA-256 from Hugging Face LFS metadata; small non-LFS files are downloaded and hashed here.
Nothing is stored except metadata."""
import hashlib, json, sys, urllib.request

REPO = "mlx-community/Qwen4-35B-A3B-oQ3e-mtp"
REVISION = "95e250a45e26d247056b33964ccea908bc3ac1cf"
# Smallest resident working set microMLX needs for this checkpoint, in GiB. Routed experts
# are read from the model file through the macOS file cache and are not part of it.
# A property of the model, not a RAM tier; the app only uses it to explain an unsafe start.
MIN_WORKING_SET_GIB = 6.0

def get(url):
    with urllib.request.urlopen(url, timeout=60) as r:
        return r.read()

rev = sys.argv[1] if len(sys.argv) > 1 else REVISION
info = json.loads(get(f"https://huggingface.co/api/models/{REPO}/revision/{rev}"))
assert info["sha"] == rev
tree = json.loads(get(f"https://huggingface.co/api/models/{REPO}/tree/{rev}?recursive=1"))
files = []
for f in tree:
    if f["type"] != "file":
        continue
    path = f["path"]
    if path.endswith((".md", ".py")) and not path.endswith("config.py"):
        continue  # documentation and remote-code files are never downloaded or executed
    sha = f.get("lfs", {}).get("oid") or hashlib.sha256(
        get(f"https://huggingface.co/{REPO}/resolve/{rev}/{path}")).hexdigest()
    files.append({"path": path, "size": f["size"], "sha256": sha})
json.dump({"version": 2, "model": {
    "repo": REPO, "revision": rev, "license": info.get("cardData", {}).get("license"),
    "min_working_set_gib": MIN_WORKING_SET_GIB,
    "files": sorted(files, key=lambda x: x["path"])}}, sys.stdout, indent=1)
print()
