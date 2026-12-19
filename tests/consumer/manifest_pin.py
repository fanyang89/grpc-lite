"""Read one remote dependency from a consumer fixture's flat Zig manifest."""

from pathlib import Path
import re
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
from prepare_dependencies import dependencies


def pin(manifest, name):
    records = [dep for dep in dependencies(manifest) if dep["name"] == name]
    if len(records) != 1:
        raise SystemExit(f"{manifest}: expected one dependency named {name}")
    fields = records[0]
    if not fields.get("url"):
        raise SystemExit(f"{manifest}: expected a remote package for {name}")
    if not re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.-]+", fields["hash"]):
        raise SystemExit(f"{manifest}: invalid hash for {name}")
    return fields


if __name__ == "__main__":
    manifest, name, field = sys.argv[1:]
    print(pin(Path(manifest), name)[field])
