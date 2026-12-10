"""Explicit ledger transaction entry point for engineering runners."""
import argparse
import json
import subprocess
from pathlib import Path
from ruvo_execution_control import read, continuation, update_ledger, publish

def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    sub = parser.add_subparsers(dest="action", required=True)
    sub.add_parser("next")
    for action in ("claim", "finish", "reopen"):
        p = sub.add_parser(action)
        p.add_argument("--owner", required=True)
        p.add_argument("--expected-head", required=True)
        if action == "claim":
            p.add_argument("--ids", nargs="+", required=True)
            p.add_argument("--solution", required=True)
        else:
            p.add_argument("--key", required=True)
            p.add_argument("--evidence", type=Path)
            if action == "finish":
                p.add_argument("--status", choices=("verified","failed","blocked"), required=True)
    args = parser.parse_args(argv)
    data = read(args.root)
    if args.action == "next":
        print(json.dumps(continuation(data["TASK_REGISTRY.json"]), indent=2))
        return 0
    options = {}
    if args.action == "claim":
        options.update(ids=args.ids, solution=args.solution)
    else:
        options["key"] = args.key
        if args.evidence:
            options["evidence"] = json.loads(args.evidence.read_text(encoding="utf-8"))
        if args.action == "finish":
            options["status"] = args.status
    changed = update_ledger(data, args.action, args.owner, **options)
    print(publish(args.root, changed, args.expected_head))
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
