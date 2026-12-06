#!/usr/bin/env bash
set -euo pipefail

# Semantic Versioning (MAJOR.MINOR.PATCH) helper for AR Remote Desktop.
# Keeps Cargo.toml, apps/client/pubspec.yaml, and packaging/linux/PKGBUILD in sync.
#
# Usage:
#   ./scripts/bump-version.sh patch   # 0.2.0 -> 0.2.1
#   ./scripts/bump-version.sh minor   # 0.2.0 -> 0.3.0
#   ./scripts/bump-version.sh major   # 0.2.0 -> 1.0.0
#   ./scripts/bump-version.sh 0.3.1   # explicit MAJOR.MINOR.PATCH

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ARG="${1:-}"
if [ -z "$ARG" ]; then
  echo "Usage: $0 <major|minor|patch|X.Y.Z>" >&2
  exit 1
fi

CURRENT="$(sed -n 's/^version = "\([^"]*\)"/\1/p' "$ROOT/Cargo.toml" | head -n 1)"
IFS='.' read -r MAJ MIN PAT <<< "$CURRENT"

case "$ARG" in
  major) NEXT="$((MAJ + 1)).0.0" ;;
  minor) NEXT="${MAJ}.$((MIN + 1)).0" ;;
  patch) NEXT="${MAJ}.${MIN}.$((PAT + 1))" ;;
  *)
    if [[ ! "$ARG" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
      echo "Invalid SemVer '$ARG' (expected MAJOR.MINOR.PATCH)" >&2
      exit 1
    fi
    NEXT="$ARG"
    ;;
esac

# Increment Flutter +build number monotonically
CUR_BUILD="$(sed -n 's/^version: [0-9.]*+\([0-9]*\)/\1/p' "$ROOT/apps/client/pubspec.yaml" | head -n 1)"
NEXT_BUILD="$(( ${CUR_BUILD:-1} + 1 ))"

python3 - "$ROOT" "$NEXT" "$NEXT_BUILD" <<'PY'
import pathlib, re, sys
root = pathlib.Path(sys.argv[1])
ver = sys.argv[2]
build = sys.argv[3]

def replace_once(path: pathlib.Path, pattern: str, repl: str):
    text = path.read_text()
    updated, count = re.subn(pattern, repl, text, count=1, flags=re.MULTILINE)
    if count != 1:
        raise SystemExit(f"Failed to update version in {path}")
    path.write_text(updated)

replace_once(root / "Cargo.toml", r'^version = "[^"]+"', f'version = "{ver}"')
replace_once(root / "apps/client/pubspec.yaml", r'^version: [^\s]+', f'version: {ver}+{build}')
replace_once(root / "packaging/linux/PKGBUILD", r'^pkgver=[^\s]+', f'pkgver={ver}')
PY

echo "Bumped AR Remote Desktop: v${CURRENT} -> v${NEXT} (build +${NEXT_BUILD})"
echo "Next steps: git add -A && git commit -m 'chore(release): bump to v${NEXT}' && git tag v${NEXT} && git push origin main --tags"
