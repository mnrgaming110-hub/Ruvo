"""Fail-closed RUVO ledger operations. Persist changes with a non-force Git CAS push."""
import json
import re
from pathlib import Path

FILES = ("AGENTS.md", "MASTER_PLAN.md", "TASK_REGISTRY.json", "PROJECT_STATE.json",
         "ERROR_HISTORY.json", "HANDOVER.md", "VERIFICATION_LOG.md")
STATUSES = {"pending", "running", "verified", "failed", "blocked"}

def read(root):
    data = {name: (Path(root) / name).read_text(encoding="utf-8") for name in FILES}
    for name in FILES:
        if name.endswith(".json"):
            data[name] = json.loads(data[name])
    validate(data["TASK_REGISTRY.json"])
    return data

def validate(registry):
    tasks = registry["tasks"]
    index = {t["id"]: t for t in tasks}
    if len(index) != len(tasks):
        raise ValueError("duplicate task")
    for t in tasks:
        if t["status"] not in STATUSES or not set(t["dependencies"]) <= index.keys():
            raise ValueError("invalid task")
        if (t["status"] == "running") != bool(t["lock"]):
            raise ValueError("invalid lock")
        if t["status"] == "verified" and not t["evidence"]:
            raise ValueError("missing evidence")
    def visit(key, trail):
        if key in trail:
            raise ValueError("dependency cycle")
        for dep in index[key]["dependencies"]:
            visit(dep, trail | {key})
    for key in index:
        visit(key, set())
    return index

def eligible(registry):
    index = validate(registry)
    return [t["id"] for t in index.values() if t["status"] == "pending"
            and all(index[d]["status"] == "verified" for d in t["dependencies"])]

def claim(registry, ids, owner, solution):
    index = validate(registry)
    if not owner or not solution or not ids or len(set(ids)) != len(ids):
        raise ValueError("invalid claim")
    if not set(ids) <= set(eligible(registry)):
        raise ValueError("not eligible")
    # Conservative global writer lock; one batch may contain parallel disjoint workers.
    if any(t["lock"] for t in index.values()):
        raise ValueError("another execution owns the ledger")
    if any(solution in index[i]["failed_solutions"] for i in ids):
        raise ValueError("previously failed solution")
    for i in ids:
        index[i].update(status="running", lock={"owner": owner, "solution": solution})

def finish(registry, key, owner, status, evidence=None):
    task = validate(registry)[key]
    if not task["lock"] or task["lock"]["owner"] != owner or status not in {"verified", "failed", "blocked"}:
        raise ValueError("invalid completion")
    if status == "verified":
        if not evidence or evidence.get("result") != "success" or not re.fullmatch(r"[0-9a-f]{40}", evidence.get("commit", "")) or not evidence.get("url", "").startswith("https://github.com/mnrgaming110-hub/Ruvo/actions/runs/"):
            raise ValueError("independent workflow evidence required")
        task["evidence"].append(evidence)
    elif status == "failed":
        task["failed_solutions"].append(task["lock"]["solution"])
    task.update(status=status, lock=None)

def reopen(registry, key, evidence):
    index = validate(registry)
    task = index[key]
    if task["status"] != "verified" or evidence.get("result") != "failure" or not re.fullmatch(r"[0-9a-f]{40}", evidence.get("commit", "")) or not evidence.get("url", "").startswith("https://github.com/mnrgaming110-hub/Ruvo/actions/runs/"):
        raise ValueError("new regression evidence required")
    if evidence in task["evidence"]:
        raise ValueError("duplicate regression")
    if any(t["lock"] for t in index.values()):
        raise ValueError("active execution")
    task["evidence"].append(evidence)
    task["status"] = "pending"
    # Downstream certifications no longer stand when their dependency regresses.
    changed = {key}
    while True:
        downstream = {k for k,t in index.items() if set(t["dependencies"]) & changed} - changed
        if not downstream:
            break
        for k in downstream:
            if index[k]["status"] == "verified":
                index[k]["status"] = "pending"
        changed |= downstream

if __name__ == "__main__":
    data = read(Path(__file__).resolve().parents[1])
    print(json.dumps({"eligible": eligible(data["TASK_REGISTRY.json"])}, indent=2))
