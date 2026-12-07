#!/usr/bin/env python3
"""Which feature names of the hub's owner API have no line in PARITY.md (windows-app-plan.md, section 7).

    python3 app/windows/parity.py                 # the hub of this checkout, two folders up
    python3 app/windows/parity.py --hub PATH      # another hub: its package folder hub/, or an older hub.py
    python3 app/windows/parity.py --strict        # the same, and exit 1 for a line of a name gone or of no state

It reads the names from the hub's code without running it: the list UI_FEATURES (with the names of a `*[...]` in it,
which the hub lists while a switch is on), the names that ui_features() adds while a switch is on, and the Teams parts
(the keys of TEAMS_CALLS, which teams_features() adds while a hub serves them). It prints each name that PARITY.md
does not have, then each line of PARITY.md whose name the hub no longer serves, and the count of each state. By
itself it is a report, not a gate: it ends with 0 whatever it finds, and with 2 only when it cannot read one of the
two files. With --strict it ends with 1 when a line of PARITY.md names a feature that the hub no longer has, or has
a state that is none of STATES; a name with no line yet stays a report (the plan's own work).
"""

import argparse
import ast
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
LINE = re.compile(r"^\|\s*`([a-z0-9_]+)`\s*\|\s*([^|]+?)\s*\|")
STATES = ("built", "waits", "not planned")


def hub_text(path):
    """The code of a hub: the files of its package folder hub/ (R16) as one text, or one file (an older hub.py). A
    path named hub or hub.py is the package beside it when that has its __init__.py (a hub.py there is the small start
    by the path: the hub is the package, which Python's import finds first), else the hub.py beside it, the one file
    of a hub from before the package."""
    folder = os.path.dirname(os.path.abspath(path))
    if os.path.basename(os.path.abspath(path)) in ("hub", "hub.py"):
        package = os.path.join(folder, "hub")
        path = package if os.path.isfile(os.path.join(package, "__init__.py")) else os.path.join(folder, "hub.py")
    if not os.path.isdir(path):
        return open(path, encoding="utf-8").read()
    return "\n".join(open(os.path.join(path, name), encoding="utf-8").read()
                     for name in sorted(os.listdir(path)) if name.endswith(".py"))


def hub_features(path):
    """The feature names of one hub (hub_text): UI_FEATURES in its order, then the ones that ui_features() adds."""
    text = hub_text(path)
    names, teams = None, []
    for node in ast.parse(text).body:
        if isinstance(node, ast.Assign) and any(isinstance(t, ast.Name) and t.id == "UI_FEATURES" for t in node.targets):
            # A `*([] if HELD else ["name"])` of the list is a name while its switch is on: each text of a list in
            # it, and never the node itself, which until 4 December 2026 left its name out and showed its line gone.
            names = [one.value for item in node.value.elts for one in
                     ([item] if not isinstance(item, ast.Starred) else
                      [elt for seq in ast.walk(item) if isinstance(seq, (ast.List, ast.Tuple)) for elt in seq.elts])
                     if isinstance(one, ast.Constant) and isinstance(one.value, str)]
        elif isinstance(node, ast.Assign) and any(isinstance(t, ast.Name) and t.id == "TEAMS_CALLS"
                                                  for t in node.targets) and isinstance(node.value, ast.Dict):
            teams = [key.value for key in node.value.keys if isinstance(key, ast.Constant) and isinstance(key.value, str)]
    if names is None:
        raise ValueError(f"{path} has no UI_FEATURES list")
    function = re.search(r"\ndef ui_features\(\):.*?\n(?=\S)", text, re.S)
    added = re.findall(r'\(\["([a-z0-9_]+)"\] if', function.group(0)) if function else []
    names = list(dict.fromkeys(names))
    return names + [name for name in dict.fromkeys(added + teams) if name not in names]


def parity_lines(path):
    """{feature name: its state} of PARITY.md's table, and the lines whose state is none of the three."""
    found, strange = {}, []
    with open(path, encoding="utf-8") as f:
        lines = f.read().splitlines()
    for line in lines:
        match = LINE.match(line)
        if not match:
            continue
        name, state = match.group(1), match.group(2).strip()
        found[name] = state
        if not any(state.startswith(s) for s in STATES):
            strange.append(name)
    return found, strange


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--hub", default=os.path.join(HERE, "..", "..", "hub"), help="the hub to compare with: its "
                    "package folder, or a hub.py")
    ap.add_argument("--parity", default=os.path.join(HERE, "PARITY.md"), help="the PARITY.md to read")
    ap.add_argument("--strict", action="store_true", help="exit 1 when a line names a feature that the hub no longer "
                                                          "has, or has no known state")
    args = ap.parse_args(argv)
    try:
        features = hub_features(args.hub)
        lines, strange = parity_lines(args.parity)
    except (OSError, ValueError, SyntaxError) as e:
        print(f"cannot compare: {e}", file=sys.stderr)
        return 2
    missing = [name for name in features if name not in lines]
    gone = [name for name in lines if name not in features]
    print(f"{len(features)} feature names in the hub, {len(lines)} lines in PARITY.md")
    for name in missing:
        print(f"no line:            {name}")
    for name in gone:
        print(f"not in the hub:     {name}")
    for name in strange:
        print(f"no known state:     {name} ({lines[name]})")
    counts = {state: sum(1 for name in features if lines.get(name, "").startswith(state)) for state in STATES}
    print("  ".join(f"{state}: {count}" for state, count in counts.items()) + f"  no line: {len(missing)}")
    if args.strict and (gone or strange):
        print(f"--strict: {len(gone)} line(s) of a name that the hub no longer has, {len(strange)} of no known state: "
              f"take each such line out of PARITY.md, or give it one of {', '.join(STATES)}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
