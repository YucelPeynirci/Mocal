#!/usr/bin/env python3 -I
"""Pin model checkpoints: repo revision, file sizes and SHA-256 (release-time tool).
Usage: make-model-manifest.py > models/manifest.json
Large files take their SHA-256 from Hugging Face LFS metadata; small non-LFS files are
downloaded and hashed here. Nothing is stored except metadata."""
import hashlib, json, sys, urllib.request

MODELS = [
    # id, repo, role, working-set GiB measured/documented by Oxil for the mmap-PLE profile
    ("qwen4-oq3e", "mlx-community/Qwen4-35B-A3B-oQ3e-mtp", "model", 17.3),
    ("qwen4-oq2.5e", "mlx-community/Qwen4-35B-A3B-oQ2.5e-mtp", "model", 14.5),
    ("dflash2", "RadixArk/Qwen4-35B-A3B-Dflash2", "drafter", 0.8),
]

def get(url):
    with urllib.request.urlopen(url, timeout=60) as r:
        return r.read()

out = []
for mid, repo, role, ram in MODELS:
    info = json.loads(get(f"https://huggingface.co/api/models/{repo}"))
    rev = info["sha"]
    tree = json.loads(get(f"https://huggingface.co/api/models/{repo}/tree/{rev}?recursive=1"))
    files = []
    for f in tree:
        if f["type"] != "file":
            continue
        path = f["path"]
        if path.endswith((".md", ".py")) and not path.endswith("config.py"):
            continue  # documentation and remote-code files are never downloaded or executed
        sha = f.get("lfs", {}).get("oid")
        if not sha:
            sha = hashlib.sha256(get(f"https://huggingface.co/{repo}/resolve/{rev}/{path}")).hexdigest()
        files.append({"path": path, "size": f["size"], "sha256": sha})
    out.append({"id": mid, "repo": repo, "revision": rev, "role": role,
                "license": info.get("cardData", {}).get("license"), "working_set_gib": ram,
                "files": sorted(files, key=lambda x: x["path"])})
json.dump({"version": 1, "models": out}, sys.stdout, indent=1)
