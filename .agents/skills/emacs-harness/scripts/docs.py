"""List and read checkout documentation, or search documentation and Lisp."""
import argparse
from pathlib import Path

root = Path(__file__).resolve().parents[4]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("action", choices=("list", "read", "search"))
parser.add_argument("value", nargs="?")
args = parser.parse_args()
if args.action != "list" and not args.value:
    parser.error("Provide a relative document path or search text")

files = {}
for path in root.rglob("*"):
    name = path.relative_to(root)
    if any(part.startswith(".") for part in name.parts):
        continue
    if path.suffix not in (".md", ".el") or not path.is_file():
        continue
    if path.resolve() == path:
        files[name.as_posix()] = path

docs = sorted(key for key in files if key.endswith(".md"))
if args.action == "list":
    print(*docs, sep="\n")
elif args.action == "read":
    if args.value not in docs:
        parser.error("Choose a Markdown path from list")
    print(files[args.value].read_text(encoding="utf-8"), end="")
else:
    for key in sorted(files):
        for number, line in enumerate(files[key].read_text(encoding="utf-8").splitlines(), 1):
            if args.value.casefold() in line.casefold():
                print(f"{key}:{number}: {line}")
