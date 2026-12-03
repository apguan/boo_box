#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

CHECK_ONLY=0
ALLOW_MAJOR=0
DO_BUNDLE=0

for arg in "$@"; do
  case "$arg" in
    --check) CHECK_ONLY=1 ;;
    --allow-major) ALLOW_MAJOR=1 ;;
    --bundle) DO_BUNDLE=1 ;;
    -h|--help)
      cat <<'EOF'
Usage:
  ./scripts/update-ghostty.sh                 Update within current major version (e.g. 1.x) if build succeeds
  ./scripts/update-ghostty.sh --check         Dry-run check only (exit 0 up-to-date, exit 10 update available)
  ./scripts/update-ghostty.sh --allow-major   Allow major version upgrades (e.g. 1.x -> 2.x)
  ./scripts/update-ghostty.sh --bundle        Also rebuild & strict-codesign build/boo_box.app
EOF
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 2
      ;;
  esac
done

CURRENT_VER="$(sed -nE 's/.*GhosttyKit", exact: "([0-9]+\.[0-9]+\.[0-9]+)".*/\1/p' Package.swift | head -n 1)"
if [[ -z "$CURRENT_VER" ]]; then
  echo "ERROR: Could not parse pinned GhosttyKit exact version in Package.swift" >&2
  exit 1
fi
CURRENT_MAJOR="${CURRENT_VER%%.*}"

API_HEADERS=(-H "Accept: application/vnd.github+json" -H "User-Agent: boo_box-ghostty-updater")
if [[ -n "${GH_TOKEN:-${GITHUB_TOKEN:-}}" ]]; then
  API_HEADERS+=(-H "Authorization: Bearer ${GH_TOKEN:-${GITHUB_TOKEN:-}}")
fi

RELEASES_JSON="$(curl -fsSL "${API_HEADERS[@]}" "https://api.github.com/repos/loeschg/GhosttyKit/releases?per_page=30")"

TARGET_VER="$(
  RELEASES_JSON="$RELEASES_JSON" CURRENT_MAJOR="$CURRENT_MAJOR" ALLOW_MAJOR="$ALLOW_MAJOR" python3 - <<'PY'
import json, os, re

releases = json.loads(os.environ["RELEASES_JSON"])
current_major = int(os.environ["CURRENT_MAJOR"])
allow_major = os.environ["ALLOW_MAJOR"] == "1"

candidates = []
for rel in releases:
    if rel.get("draft") or rel.get("prerelease"):
        continue
    tag = (rel.get("tag_name") or "").lstrip("v")
    m = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)", tag)
    if not m:
        continue
    ver = tuple(int(x) for x in m.groups())
    if not allow_major and ver[0] != current_major:
        continue
    candidates.append((ver, tag))

if candidates:
    candidates.sort(key=lambda x: x[0], reverse=True)
    print(candidates[0][1])
PY
)"

if [[ -z "$TARGET_VER" ]]; then
  echo "ERROR: No matching stable GhosttyKit release found." >&2
  exit 1
fi

COMPARE="$(python3 -c '
a = tuple(int(x) for x in "'"$CURRENT_VER"'".split("."))
b = tuple(int(x) for x in "'"$TARGET_VER"'".split("."))
print("newer" if b > a else "same_or_older")
')"

echo "GhosttyKit current=$CURRENT_VER latest=$TARGET_VER (allow_major=$ALLOW_MAJOR)"

if [[ "$COMPARE" != "newer" ]]; then
  echo "GhosttyKit is already up to date."
  exit 0
fi

if [[ "$CHECK_ONLY" == "1" ]]; then
  echo "Update available: $CURRENT_VER -> $TARGET_VER"
  exit 10
fi

BACKUP_DIR="$(mktemp -d /tmp/boobox-ghostty-backup.XXXXXX)"
cp Package.swift "$BACKUP_DIR/Package.swift"
if [[ -f Package.resolved ]]; then
  cp Package.resolved "$BACKUP_DIR/Package.resolved"
fi

RESTORE_NEEDED=1
cleanup() {
  if [[ "$RESTORE_NEEDED" == "1" ]]; then
    echo "Build verification failed — rolling back GhosttyKit to $CURRENT_VER" >&2
    cp "$BACKUP_DIR/Package.swift" Package.swift
    if [[ -f "$BACKUP_DIR/Package.resolved" ]]; then
      cp "$BACKUP_DIR/Package.resolved" Package.resolved
    fi
  fi
  rm -rf "$BACKUP_DIR"
}
trap cleanup EXIT

python3 - "$CURRENT_VER" "$TARGET_VER" <<'PY'
import pathlib, sys
cur, nxt = sys.argv[1], sys.argv[2]
p = pathlib.Path("Package.swift")
src = p.read_text()
old = f'GhosttyKit", exact: "{cur}"'
new = f'GhosttyKit", exact: "{nxt}"'
assert old in src, f"Expected {old!r} in Package.swift"
p.write_text(src.replace(old, new, 1))
PY

echo "Resolving SwiftPM dependencies for GhosttyKit $TARGET_VER..."
swift package resolve

echo "Verifying full release build against GhosttyKit $TARGET_VER..."
swift build -c release --product boo_box

if [[ "$DO_BUNDLE" == "1" ]]; then
  echo "Re-bundling and strict-codesigning boo_box.app..."
  ./scripts/bundle-app.sh release
  codesign --verify --deep --strict build/boo_box.app
fi

RESTORE_NEEDED=0
echo "SUCCESS: GhosttyKit updated cleanly ($CURRENT_VER -> $TARGET_VER) and verified."
