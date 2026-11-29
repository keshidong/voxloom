"""Versioned conversational audio fixtures for transcription regression."""

import argparse
from collections import defaultdict
from decimal import Decimal
import hashlib
import json
from pathlib import Path
import re
import subprocess


CORPUS = Path(__file__).resolve().parent / "fixtures" / "ascend"
UNKNOWN = re.compile(r"\[UNK\]", re.IGNORECASE)


def spoken_text(text):
    return UNKNOWN.sub(" ", text).strip()


def link_history(rows):
    conversations = defaultdict(list)
    for row in rows:
        conversations[row["split"], row["speaker"], row["session"], row["topic"]].append(row)
    for turns in conversations.values():
        turns.sort(key=lambda row: (row["start_ms"], row["id"]))
        previous = []
        for turn in turns:
            turn["history"] = [row["id"] for row in previous if row["end_ms"] <= turn["start_ms"]][-32:]
            if any(char.isalnum() for char in spoken_text(turn["reference"])):
                previous.append(turn)
    return sorted(rows, key=lambda row: row["id"])


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def source_files(cache):
    lock = json.loads((CORPUS / "source.json").read_text(encoding="utf-8"))
    cache.mkdir(parents=True, exist_ok=True)
    for entry in lock["files"]:
        filename = Path(entry["path"]).name
        path = cache / filename
        if not path.is_file() or sha256(path) != entry["sha256"]:
            part = path.with_suffix(".part")
            url = f'https://huggingface.co/datasets/{lock["dataset"]}/resolve/{lock["revision"]}/{entry["path"]}'
            subprocess.run(["curl", "-fsSL", "--retry", "3", "--connect-timeout", "30", "--max-time", "900",
                            "-o", str(part), url], check=True)
            if sha256(part) != entry["sha256"]:
                raise ValueError(f"Source checksum mismatch for {filename}")
            part.replace(path)
        yield filename.split("-", 1)[0], path


def read_source(cache, audio_directory=None, wanted=None):
    import duckdb

    if audio_directory is not None:
        audio_directory.mkdir(parents=True, exist_ok=True)
    metadata = []
    with duckdb.connect() as connection:
        for split, path in source_files(cache):
            connection.execute("""SELECT id, path, transcription, language, original_speaker_id,
                                  session_id, topic, audio.bytes FROM read_parquet(?)""", [str(path)])
            batches = iter(lambda: connection.fetchmany(64), [])
            for batch in batches:
                for native_id, source, reference, group, speaker, session, topic, wav in batch:
                    identifier = f"{split}-{native_id}"
                    _, start, duration = Path(source).stem.rsplit("_", 2)
                    start_ms = int(Decimal(start) * 1000)
                    end_ms = int((Decimal(start) + Decimal(duration)) * 1000)
                    metadata.append(dict(id=identifier, split=split, speaker=speaker, session=session,
                                         topic=topic, start_ms=start_ms, end_ms=end_ms, reference=reference,
                                         group=group, audio_sha256=hashlib.sha256(wav).hexdigest()))
                    if audio_directory is not None and (wanted is None or identifier in wanted):
                        (audio_directory / f"{identifier}.wav").write_bytes(wav)
    if len({row["id"] for row in metadata}) != len(metadata):
        raise ValueError("Duplicate ASCEND utterance ID")
    return link_history(metadata)


def eligible(row):
    return bool(row["history"]) and any(char.isalnum() for char in spoken_text(row["reference"]))


def write_index(cache):
    rows = read_source(cache)
    with (CORPUS / "index.jsonl").open("w", encoding="utf-8") as index:
        for row in rows:
            index.write(json.dumps(row, ensure_ascii=False, separators=(",", ":")) + "\n")
    sample = []
    for group in ("zh", "en", "mixed"):
        subset = [row["id"] for row in rows if row["split"] == "test" and row["group"] == group and eligible(row)]
        sample.extend(sorted(subset, key=lambda identifier: hashlib.sha256(identifier.encode()).digest())[:18])
    (CORPUS / "smoke-ids.txt").write_text("\n".join(sorted(sample)) + "\n", encoding="utf-8")
    read_source(cache, CORPUS / "audio", set(sample))


def prepare_manifest(tier, work):
    with (CORPUS / "index.jsonl").open(encoding="utf-8") as source:
        rows = {row["id"]: row for row in map(json.loads, source)}
    if tier == "smoke":
        ids = (CORPUS / "smoke-ids.txt").read_text(encoding="utf-8").splitlines()
        audio_directory = CORPUS / "audio"
    else:
        ids = [identifier for identifier, row in rows.items() if eligible(row)]
        audio_directory = work / "audio"
        if any(not (audio_directory / f"{identifier}.wav").is_file() for identifier in ids):
            read_source(work / "source", audio_directory, set(ids))

    clips = []
    for identifier in ids:
        row = rows[identifier]
        audio = audio_directory / f"{identifier}.wav"
        if not eligible(row) or sha256(audio) != row["audio_sha256"]:
            raise ValueError(f"Invalid benchmark fixture {identifier}")
        clips.append(dict(id=identifier, group=row["group"], split=row["split"], audio=str(audio.resolve()),
                          audioSHA256=row["audio_sha256"], reference=spoken_text(row["reference"]),
                          context="\n".join(spoken_text(rows[prior]["reference"]) for prior in row["history"])))
    work.mkdir(parents=True, exist_ok=True)
    manifest = work / f"{tier}.json"
    manifest.write_text(json.dumps({"clips": clips}, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"{tier}: {len(clips)} contextual clips")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("smoke", "full", "rebuild-index"))
    parser.add_argument("work", type=Path)
    args = parser.parse_args()
    if args.command == "rebuild-index":
        write_index(args.work / "source")
    else:
        prepare_manifest(args.command, args.work)
