#!/usr/bin/env python3
"""Set a KEY="value" in config.sh (idempotent). Usage: setconf.py KEY value"""
import sys

CONFIG = __import__("os").path.join(__import__("os").path.dirname(__import__("os").path.abspath(__file__)), "config.sh")


def main():
    if len(sys.argv) < 3:
        print("usage: setconf.py KEY value", file=sys.stderr)
        sys.exit(1)
    key, value = sys.argv[1], sys.argv[2]
    esc = value.replace("\\", "\\\\").replace('"', '\\"')
    try:
        with open(CONFIG) as f:
            lines = f.readlines()
    except OSError:
        lines = []
    found = False
    for i, ln in enumerate(lines):
        if ln.startswith(key + "="):
            lines[i] = '{}="{}"\n'.format(key, esc)
            found = True
            break
    if not found:
        lines.append('{}="{}"\n'.format(key, esc))
    with open(CONFIG, "w") as f:
        f.writelines(lines)
    print("{}={}".format(key, esc))


if __name__ == "__main__":
    main()
