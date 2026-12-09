"""RUVO Android version guard. No installation, signing or deployment."""
import argparse
import re
from pathlib import Path

MAX_ANDROID_CODE = 2_100_000_000


def next_code(baseline: int, highest: int) -> int:
    if not (1 <= baseline <= MAX_ANDROID_CODE and 0 <= highest <= MAX_ANDROID_CODE):
        raise ValueError("Invalid version code")
    result = max(baseline, highest) + 1
    if result > MAX_ANDROID_CODE:
        raise ValueError("Android version code limit reached")
    return result


def validate(candidate: int, baseline: int, highest: int) -> int:
    if not next_code(baseline, highest) <= candidate <= MAX_ANDROID_CODE:
        raise ValueError("Candidate must exceed pubspec and highest issued code")
    return candidate


def self_test():
    assert next_code(2084, 2085) == 2086
    assert next_code(2084, 2082) == 2085
    assert validate(2086, 2084, 2085) == 2086
    for args in [(2085, 2084, 2085), (2084, 2084, 2082), (MAX_ANDROID_CODE + 1, 2084, 2085)]:
        try:
            validate(*args)
        except ValueError:
            continue
        raise AssertionError("Invalid candidate accepted")
    print("Version guard self-tests passed")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--self-test", action="store_true")
    parser.add_argument("--flavor", choices=("customer", "driver"))
    parser.add_argument("--highest-issued", type=int,
                        help="Verified highest issued code for this flavor, including store and device builds")
    parser.add_argument("--candidate", type=int)
    parser.add_argument("--pubspec", type=Path, default=Path(__file__).resolve().parents[1] / "mobile/black_delivery_app/pubspec.yaml")
    args = parser.parse_args()
    if args.self_test:
        self_test()
        return
    if args.flavor is None or args.highest_issued is None:
        parser.error("--flavor and --highest-issued are required; never guess the release ledger")
    match = re.search(r"(?m)^version:\s*[^\s+]+\+(\d+)\s*$", args.pubspec.read_text(encoding="utf-8"))
    if not match:
        parser.error("Unable to read pubspec build number")
    try:
        baseline = int(match.group(1))
        print(next_code(baseline, args.highest_issued) if args.candidate is None
              else validate(args.candidate, baseline, args.highest_issued))
    except ValueError as exc:
        parser.error(str(exc))


if __name__ == "__main__":
    main()
