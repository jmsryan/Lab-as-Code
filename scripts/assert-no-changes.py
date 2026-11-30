#!/usr/bin/env python3
"""Run an ansible-playbook and fail if any host reports a change.

The zero-change gate from ADR-0001 (docs/adr/0001-staged-deployment.md):
every stage must report zero changes on its second run. Ansible has no
fail-on-change switch, so the gate cannot live inside a playbook. This checker
is the one place it lives; scripts/deploy.sh and CI both call it.

Usage (from ansible/):
    ../scripts/assert-no-changes.py stage-base.yml [ansible-playbook args...]

Runs the playbook with the ansible.posix.json stdout callback and reads its
`stats` (per-host counters) and `plays[].tasks[].hosts` (per-task results).
Exits non-zero if the run failed, any host was unreachable or failed, or any
host reported changed > 0. Standard library only.
"""

import json
import os
import subprocess
import sys


def main() -> int:
    if len(sys.argv) < 2:
        print(__doc__.strip(), file=sys.stderr)
        return 2

    cmd = ["ansible-playbook", *sys.argv[1:]]
    env = dict(os.environ, ANSIBLE_STDOUT_CALLBACK="ansible.posix.json")
    print(f"==> zero-change check: {' '.join(cmd)}", flush=True)
    # stderr (warnings, deprecations) passes straight through; stdout is the
    # JSON document.
    proc = subprocess.run(cmd, env=env, stdout=subprocess.PIPE, text=True)

    try:
        result = json.loads(proc.stdout)
    except json.JSONDecodeError:
        print(proc.stdout, file=sys.stderr)
        print(f"FAIL: no JSON result (ansible-playbook exited {proc.returncode})",
              file=sys.stderr)
        return proc.returncode or 1

    stats = result.get("stats", {})
    if not stats:
        print("FAIL: no hosts were run; check the inventory and --limit",
              file=sys.stderr)
        return 1

    changed_tasks = [
        (host, task["task"]["name"])
        for play in result.get("plays", [])
        for task in play.get("tasks", [])
        for host, res in task.get("hosts", {}).items()
        if res.get("changed")
    ]

    ok = proc.returncode == 0
    for host, s in sorted(stats.items()):
        line = (f"    {host}: ok={s.get('ok', 0)} changed={s.get('changed', 0)} "
                f"failed={s.get('failures', 0)} unreachable={s.get('unreachable', 0)}")
        print(line)
        if s.get("changed", 0) or s.get("failures", 0) or s.get("unreachable", 0):
            ok = False

    for host, name in changed_tasks:
        print(f"    changed on {host}: {name}")

    if ok:
        print("PASS: zero changes")
        return 0
    print("FAIL: the second run was not a no-op", file=sys.stderr)
    return proc.returncode or 1


if __name__ == "__main__":
    sys.exit(main())
