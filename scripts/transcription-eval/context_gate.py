"""Compare reports produced with the same versioned contextual corpus."""

import argparse
from collections import defaultdict
import json
import math
from pathlib import Path
from statistics import median


def cohorts(report):
    groups = defaultdict(list)
    observations = report["observations"]
    multiple_splits = len({row["split"] for row in observations}) > 1
    for row in observations:
        groups["all"].append(row)
        groups[row["group"]].append(row)
        if multiple_splits:
            groups[f'{row["split"]}/{row["group"]}'].append(row)
    return groups


def score(rows, stage):
    return (sum(row[stage]["edits"] for row in rows),
            sum(row[stage]["referenceUnits"] for row in rows))


def timing(rows, mode):
    samples = {"asr": [row["asrSeconds"] for row in rows]}
    if mode == "context-review":
        samples["pipeline"] = [row["asrSeconds"] + row.get("reviewSeconds", 0) for row in rows]
        samples["review"] = [row["reviewSeconds"] for row in rows if "reviewSeconds" in row]
    return {stage: (median(values), sorted(values)[math.ceil(len(values) * 0.95) - 1])
            for stage, values in samples.items() if values}


def input_identity(report):
    rows = report["observations"]
    inputs = {row["id"]: (row["inputSHA256"], row["group"], row["split"],
                          row["asrScore"]["referenceUnits"], row["finalScore"]["referenceUnits"]) for row in rows}
    if not inputs or len(inputs) != len(rows):
        raise ValueError("Invalid report input IDs")
    return inputs


def regressions(baseline, candidate, max_slowdown=None, p95_seconds=None):
    if any(baseline[key] != candidate[key] for key in ("formatVersion", "mode", "usesVAD")):
        raise ValueError("Reports use different versions or inference modes")
    if input_identity(baseline) != input_identity(candidate):
        raise ValueError("Reports have different benchmark inputs")
    if any("failure" in row for row in baseline["observations"]):
        raise ValueError("Baseline has engine failures")
    failures = []
    engine_failures = sum("failure" in row for row in candidate["observations"])
    if engine_failures:
        failures.append(f"{engine_failures} clips had an engine failure")
    old = cohorts(baseline)
    for label, rows in sorted(cohorts(candidate).items()):
        for stage in ("asrScore", "finalScore") if candidate["mode"] == "context-review" else ("asrScore",):
            edits, _ = score(rows, stage)
            limit, _ = score(old[label], stage)
            if edits > limit:
                failures.append(f"{label} {stage} edits increased from {limit} to {edits}")
        empty = sum(row["empty"] for row in rows)
        if empty > sum(row["empty"] for row in old[label]):
            failures.append(f"{label} has more empty outputs")

    old_times = timing(old["all"], baseline["mode"])
    new_times = timing(candidate["observations"], candidate["mode"])
    for stage, (p50, p95) in new_times.items():
        if max_slowdown is not None and stage in old_times:
            for percentile, value, prior in zip(("p50", "p95"), (p50, p95), old_times[stage]):
                if value > prior * (1 + max_slowdown):
                    failures.append(f"{stage} {percentile} increased from {prior:.3f}s to {value:.3f}s")
        if p95_seconds is not None and p95 > p95_seconds:
            failures.append(f"{stage} p95 {p95:.3f}s exceeds the {p95_seconds:.3f}s budget")
    return failures


def print_summary(report):
    mode = report["mode"]
    print(f'{mode} warmup {report["warmupSeconds"]:.3f}s')
    for label, rows in sorted(cohorts(report).items()):
        results = []
        for stage in ("asrScore", "finalScore") if mode == "context-review" else ("asrScore",):
            edits, units = score(rows, stage)
            results.append(f"{stage} {edits / units:.2%} ({edits}/{units})")
        empty = sum(row["empty"] for row in rows)
        failed = sum("failure" in row for row in rows)
        print(f'{label} ({len(rows)} clips, {empty} empty, {failed} failures) ' + ", ".join(results))
    rows = report["observations"]
    for stage, (p50, p95) in timing(rows, mode).items():
        print(f"{stage} p50 {p50:.3f}s, p95 {p95:.3f}s")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--baseline", type=Path)
    parser.add_argument("--max-slowdown", type=float, help="Allowed latency increase as a fraction on the same runner")
    parser.add_argument("--p95-seconds", type=float, help="Absolute p95 budget in seconds")
    args = parser.parse_args()
    if not args.baseline and (args.max_slowdown is not None or args.p95_seconds is not None):
        parser.error("Latency gates require a baseline")
    candidate = json.loads(args.candidate.read_text(encoding="utf-8"))
    print_summary(candidate)
    if args.baseline:
        baseline = json.loads(args.baseline.read_text(encoding="utf-8"))
        failures = regressions(baseline, candidate, args.max_slowdown, args.p95_seconds)
        if failures:
            print("Regression check failed")
            print(*failures, sep="\n")
            raise SystemExit(1)
