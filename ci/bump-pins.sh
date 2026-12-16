#!/usr/bin/env bash
# Follow upstream git repositories: when an upstream default branch moves,
# update the corresponding PKGBUILD's source pin and pkgver so the build
# workflow rebuilds and republishes the package.
#
# Each pinned PKGBUILD looks like:
#   pkgver=1.0.r84076e5f
#   source=("git+https://github.com/OWNER/REPO.git#commit=84076e5fcbadda...")
#
# Both the full commit pin and the short hash embedded in pkgver must change
# together: the build workflow reuses a cached package when pkgver/pkgrel are
# unchanged, so bumping only #commit= would silently keep publishing the old
# build. pkgrel is reset to 1 when pkgver changes (standard Arch practice).
#
# Only files under packaging/*/PKGBUILD are touched. Packages without a git
# source (tarballs, local data packages) are skipped. Runs are safe to repeat.
set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DRY_RUN="${DRY_RUN:-0}"
CHANGED=false

# Get the latest commit SHA of a GitHub repo's default branch. /commits/HEAD
# always resolves to the default branch, so a renamed default branch does not
# break this check.
latest_sha() {
  local owner_repo="$1"
  local url="https://api.github.com/repos/${owner_repo}/commits/HEAD"
  local args=(-sS --max-time 30 -H 'Accept: application/vnd.github+json')
  if [ -n "${GH_TOKEN:-}" ]; then
    args+=(-H "Authorization: Bearer ${GH_TOKEN}")
  fi
  curl "${args[@]}" "$url" 2>/dev/null \
    | python3 -c 'import json,sys
try:
    d=json.load(sys.stdin)
    print(d.get("sha",""))
except Exception:
    print("")' 2>/dev/null || true
}

for pkgfile in "$ROOT"/packaging/*/PKGBUILD; do
  [ -f "$pkgfile" ] || continue

  # Locate the git+https source line and pull out URL + current pin.
  parsed=$(python3 - "$pkgfile" <<'PY' 2>/dev/null
import re, sys
text = open(sys.argv[1], encoding="utf-8", errors="replace").read()
m = re.search(r'git\+https://github\.com/([^\s"\']+\.git)#commit=([0-9a-f]{40})', text)
if m:
    print(m.group(1) + "|" + m.group(2))
PY
  )
  [ -n "$parsed" ] || continue

  owner_repo="${parsed%%|*}"
  pin="${parsed##*|}"
  owner_repo="${owner_repo%.git}"

  printf '%-34s %s @ %.8s\n' "$(basename "$(dirname "$pkgfile")")" "$owner_repo" "$pin"

  latest=$(latest_sha "$owner_repo")
  if [ "${#latest}" -ne 40 ]; then
    echo "  could not resolve upstream HEAD, skipping"
    continue
  fi

  if [ "$latest" = "$pin" ]; then
    echo "  up to date"
    continue
  fi

  echo "  NEW: ${latest:0:8} (was ${pin:0:8})"
  [ "$DRY_RUN" = "1" ] && continue

  # Update #commit=<old> -> <new> everywhere in the file, and the short hash
  # in pkgver (1.0.r<8 hex> -> 1.0.r<new 8 hex>). Reset pkgrel to 1 so the
  # cache key changes and the new source is actually compiled.
  python3 - "$pkgfile" "$pin" "$latest" <<'PY'
import re, sys
path, old, new = sys.argv[1], sys.argv[2], sys.argv[3]
text = open(path, encoding="utf-8", errors="replace").read()
text = text.replace("#commit=" + old, "#commit=" + new)

# Most pkgvers embed the short commit after "r": 1.0.r84076e5f (or a 7-hex
# variant like 1.0.re863c4f). Replace that hash segment with the new one.
pat = re.compile(r'^(pkgver=[^ \t]*?\.r)[0-9a-f]{7,8}\b', re.M)
text, n = pat.subn(lambda m: m.group(1) + new[:8], text, count=1)

# A few pinned packages have a plain version (e.g. 1.0.0) with no r<hash>
# segment. Appending .r<hash> there makes the cache key track the commit too;
# otherwise pkgver would not change and the old package would be reused.
if n == 0:
    text = re.sub(r'^(pkgver=[^\n]+)$',
                  lambda m: m.group(1) + '.r' + new[:8], text, count=1, flags=re.M)

# Reset pkgrel to 1 for the new upstream version (standard Arch practice).
text = re.sub(r'^pkgrel=[0-9]+', 'pkgrel=1', text, count=1, flags=re.M)
# Preserve LF endings (CRLF in PKGBUILD makes makepkg refuse to source it).
open(path, "wb").write(text.replace("\r\n", "\n").encode("utf-8"))
PY
  CHANGED=true
done

echo "changed=${CHANGED}"
if [ -n "${GITHUB_OUTPUT:-}" ]; then
  echo "changed=${CHANGED}" >> "$GITHUB_OUTPUT"
fi
