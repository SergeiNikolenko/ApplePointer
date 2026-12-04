#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
version="$(cat "$root/VERSION")"
destination="${1:-$root/build}"
mkdir -p "$destination"
destination="$(cd "$destination" && pwd)"
stage="$(mktemp -d)"
trap 'rm -r -- "$stage"' EXIT

mkdir -p "$stage/content/schemas"
cp "$root/Platforms/Linux/"*.js "$root/Platforms/Linux/metadata.json" \
    "$root/Platforms/Linux/applepointer-symbolic.svg" "$stage/content/"
cp "$root/Platforms/Linux/schemas/"*.gschema.xml "$stage/content/schemas/"
python3 - "$stage/content/metadata.json" "$version" <<'PY'
import json
import sys
from pathlib import Path

path = Path(sys.argv[1])
metadata = json.loads(path.read_text())
metadata["version-name"] = sys.argv[2]
path.write_text(json.dumps(metadata, indent=2) + "\n")
PY
cp "$root/LICENSE" "$stage/content/"
glib-compile-schemas --strict "$stage/content/schemas"
archive="ApplePointer-$version-gnome-shell.zip"
(cd "$stage/content" && zip -q -r "../$archive" .)
mv "$stage/$archive" "$destination/$archive"
(cd "$destination" && sha256sum "$archive" > "$archive.sha256")
