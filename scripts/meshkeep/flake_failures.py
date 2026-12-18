#!/usr/bin/env python3
"""Print failing tests from a `flutter test -r json` log, one per line as
`path :: test name`. Non-JSON lines are ignored."""
import json
import sys


def main(log_path):
    suites = {}
    tests = {}
    failed = set()
    with open(log_path, encoding="utf-8", errors="replace") as log:
        for line in log:
            line = line.strip()
            if not line.startswith("{"):
                continue
            try:
                event = json.loads(line)
            except ValueError:
                continue
            kind = event.get("type")
            if kind == "suite":
                suite = event.get("suite", {})
                suites[suite.get("id")] = suite.get("path", "")
            elif kind == "testStart":
                test = event.get("test", {})
                tests[test.get("id")] = (test.get("suiteID"), test.get("name", ""))
            elif kind == "testDone":
                if event.get("skipped") or event.get("result") == "success":
                    continue
                suite_id, name = tests.get(event.get("testID"), (None, ""))
                path = suites.get(suite_id, "")
                marker = "/test/"
                if marker in path:
                    path = "test/" + path.split(marker, 1)[1]
                failed.add((path, name))
    for path, name in sorted(failed):
        print(f"{path} :: {name}")


if __name__ == "__main__":
    main(sys.argv[1])
