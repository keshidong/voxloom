"""Fetch the same pinned local model assets used by the packaged app."""

import argparse
import json
from pathlib import Path
import runpy
import subprocess


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("catalog", type=Path)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--review", action="store_true")
    args = parser.parse_args()
    catalog = json.loads(args.catalog.read_text(encoding="utf-8"))
    download = runpy.run_path(str(Path(__file__).resolve().parents[1] / "prepare-qwen.py"))["download"]
    groups = ["qwen", "qwenVoiceActivity"]
    if args.review:
        groups.append("omniCorrection")
    for group in groups:
        for asset in catalog[group]:
            for url in [asset["url"], *asset.get("fallbackURLs", [])]:
                try:
                    download(url, args.directory / asset["path"], asset["sha256"])
                    break
                except (subprocess.CalledProcessError, RuntimeError):
                    continue
            else:
                raise SystemExit(f'Could not verify model asset {asset["path"]}')
