"""Report wall time and summed runner time for completed GitHub Actions runs."""

import argparse
import json
import math
import subprocess
from datetime import datetime


def seconds(start, end):
    return (datetime.fromisoformat(end) - datetime.fromisoformat(start)).total_seconds()


def report(run_id):
    fields = "workflowName,headSha,createdAt,status,conclusion,attempt,jobs"
    run = json.loads(
        subprocess.check_output(["gh", "run", "view", str(run_id), "--json", fields])
    )
    if run["status"] != "completed" or run["attempt"] != 1:
        raise SystemExit(f"{run_id}: use a completed first attempt for comparisons")
    jobs = [j for j in run["jobs"] if j["conclusion"] != "skipped"]
    if not jobs:
        raise SystemExit(f"{run_id}: no executed jobs")
    durations = [seconds(j["startedAt"], j["completedAt"]) for j in jobs]
    wall = seconds(run["createdAt"], max(j["completedAt"] for j in jobs))
    total = sum(durations)
    rounded = sum(math.ceil(s / 60) for s in durations)
    print(
        f"{run_id} {run['workflowName']} {run['headSha'][:7]} {run['conclusion']}: "
        f"wall {wall / 60:.2f} min, {len(jobs)} jobs, "
        f"{total / 60:.2f} runner min ({rounded} rounded per job)"
    )
    # Migration and smoke jobs can continue after the Required gate closes.
    for job in jobs:
        if job["name"] == "Required":
            elapsed = seconds(run["createdAt"], job["completedAt"])
            print(f"  Required: {job['conclusion']} at {elapsed / 60:.2f} min")
    for duration, job in sorted(zip(durations, jobs), key=lambda pair: -pair[0])[:5]:
        print(f"  {duration / 60:6.2f} min  {job['name']}")
    return total, rounded


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("run_ids", type=int, nargs="+")
    args = parser.parse_args()
    totals, rounded = zip(*(report(i) for i in dict.fromkeys(args.run_ids)))
    print(f"Total: {sum(totals) / 60:.2f} runner min ({sum(rounded)} rounded per job)")
