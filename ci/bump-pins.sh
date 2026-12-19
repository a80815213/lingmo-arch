#!/usr/bin/env bash
# Follow upstream: when an upstream default branch moves, or an upstream
# GitHub release publishes a newer asset, update the corresponding PKGBUILD
# so the build workflow rebuilds and republishes the package.
#
# Two kinds of pins are handled:
#
# 1. Git commit pins:
#      pkgver=1.0.r84076e5f
#      source=("git+https://github.com/OWNER/REPO.git#commit=84076e5fcbadda...")
#    Both the full commit pin and the short hash embedded in pkgver change
#    together: the build workflow reuses a cached package when pkgver/pkgrel
#    are unchanged, so bumping only #commit= would silently keep publishing
#    the old build. pkgrel is reset to 1 when pkgver changes.
#
# 2. GitHub release assets (e.g. arke, repackaged from the upstream Arch
#    package):
#      pkgver=0.14.1rc.1
#      source=("arke-...::https://github.com/OWNER/REPO/releases/download/v0.14.1-rc.1/arke-...")
#      sha256sums=('<64 hex>')
#    The newest non-draft release that actually carries a matching asset is
#    picked (upstream may publish stable releases without Linux files while
#    Linux is in preview). The asset name, download URL, pkgver (the release
#    version with '-' removed, the way nFPM names it for Arch) and the
#    sha256 (from the asset's API digest) are all updated together, and
#    pkgrel is reset to 1.
#
# Only files under packaging/*/PKGBUILD are touched. Packages without a git
# or release-asset source are skipped. Runs are safe to repeat.
set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DRY_RUN="${DRY_RUN:-0}"
CHANGED=false

api_get() {
  local url="$1"
  local args=(-sS --max-time 30 -H 'Accept: application/vnd.github+json')
  if [ -n "${GH_TOKEN:-}" ]; then
    args+=(-H "Authorization: Bearer ${GH_TOKEN}")
  fi
  curl "${args[@]}" "$url" 2>/dev/null || true
}

# Get the latest commit SHA of a GitHub repo's default branch. /commits/HEAD
# always resolves to the default branch, so a renamed default branch does not
# break this check.
latest_sha() {
  local owner_repo="$1"
  api_get "https://api.github.com/repos/${owner_repo}/commits/HEAD" \
    | python3 -c 'import json,sys
try:
    d=json.load(sys.stdin)
    print(d.get("sha",""))
except Exception:
    print("")' 2>/dev/null || true
}

# Find the newest non-draft GitHub release that has an asset matching the
# current asset's name pattern (with the version tag replaced by {ver}).
# Prints "tag|asset|sha256|pkgver" or nothing. Releases without a matching
# asset are skipped, so a stable release that ships Windows only does not
# hide an RC that does ship Linux files.
latest_release() {
  local owner_repo="$1" pattern="$2"
  api_get "https://api.github.com/repos/${owner_repo}/releases?per_page=30" \
    | python3 -c 'import json,sys,re
owner_repo, pattern = sys.argv[1], sys.argv[2]
rx = re.compile("^" + re.escape(pattern).replace(re.escape("{ver}"), "(.+)") + "$")
try:
    rels = json.load(sys.stdin)
except Exception:
    sys.exit(0)
if not isinstance(rels, list):
    sys.exit(0)
for rel in rels:
    if rel.get("draft"):
        continue
    tag = (rel.get("tag_name") or "").lstrip("v")
    if not tag:
        continue
    for a in rel.get("assets") or []:
        m = rx.match(a.get("name",""))
        if not m:
            continue
        digest = (a.get("digest") or "")
        if not digest.startswith("sha256:"):
            continue
        ver = m.group(1).replace("-", "")
        print("|".join([tag, a["name"], digest[7:], ver]))
        sys.exit(0)
' "$owner_repo" "$pattern" 2>/dev/null || true
}

for pkgfile in "$ROOT"/packaging/*/PKGBUILD; do
  [ -f "$pkgfile" ] || continue
  pkgname="$(basename "$(dirname "$pkgfile")")"

  # ---- 1. git commit pin -------------------------------------------------
  parsed=$(python3 - "$pkgfile" <<'PY' 2>/dev/null
import re, sys
text = open(sys.argv[1], encoding="utf-8", errors="replace").read()
m = re.search(r'git\+https://github\.com/([^\s"\']+\.git)#commit=([0-9a-f]{40})', text)
if m:
    print(m.group(1) + "|" + m.group(2))
PY
  )

  if [ -n "$parsed" ]; then
    owner_repo="${parsed%%|*}"
    pin="${parsed##*|}"
    owner_repo="${owner_repo%.git}"

    printf '%-34s %s @ %.8s\n' "$pkgname" "$owner_repo" "$pin"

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
    continue
  fi

  # ---- 2. GitHub release asset pin --------------------------------------
  rel=$(python3 - "$pkgfile" <<'PY' 2>/dev/null
import re, sys
text = open(sys.argv[1], encoding="utf-8", errors="replace").read()
m = re.search(r'source=\("[^"]*::https://github\.com/([^/]+/[^/]+)/releases/download/v([^/]+)/([^"]+)"', text)
if m:
    print("|".join(m.groups()))
PY
  )
  [ -n "$rel" ] || continue

  owner_repo="${rel%%|*}"
  rest="${rel#*|}"
  old_tag="${rest%%|*}"
  old_asset="${rest#*|}"
  if [[ "$old_asset" != *"$old_tag"* ]]; then
    echo "$pkgname: asset name does not embed its tag, skipping"
    continue
  fi
  pattern="${old_asset/"$old_tag"/"{ver}"}"

  printf '%-34s %s %s @ %s\n' "$pkgname" "$owner_repo" "$old_asset" "$old_tag"

  latest=$(latest_release "$owner_repo" "$pattern")
  if [ -z "$latest" ]; then
    echo "  could not resolve latest release asset, skipping"
    continue
  fi
  new_tag="${latest%%|*}"
  rest="${latest#*|}"
  new_asset="${rest%%|*}"
  rest="${rest#*|}"
  new_sha="${rest%%|*}"
  new_pkgver="${rest#*|}"

  if [ "$new_tag" = "$old_tag" ] && [ "${#new_sha}" -eq 64 ]; then
    echo "  up to date"
    continue
  fi

  echo "  NEW: ${new_tag} (was ${old_tag})"
  [ "$DRY_RUN" = "1" ] && continue

  # Update the release tag in the download URL, the asset file name (both
  # sides of the :: rename), pkgver, the checksum and pkgrel.
  python3 - "$pkgfile" "$old_tag" "$new_tag" "$old_asset" "$new_asset" "$new_pkgver" "$new_sha" <<'PY'
import re, sys
path, old_tag, new_tag, old_asset, new_asset, new_ver, new_sha = sys.argv[1:8]
text = open(path, encoding="utf-8", errors="replace").read()
text = text.replace("/releases/download/v" + old_tag + "/", "/releases/download/v" + new_tag + "/")
text = text.replace(old_asset, new_asset)
text = re.sub(r'^pkgver=[^\n]+', 'pkgver=' + new_ver, text, count=1, flags=re.M)
text, n = re.subn(r"(sha256sums=\(')[0-9a-f]{64}('\))",
                  lambda m: m.group(1) + new_sha + m.group(2), text, count=1)
if n == 0:
    sys.exit("sha256sums line not found")
text = re.sub(r'^pkgrel=[0-9]+', 'pkgrel=1', text, count=1, flags=re.M)
open(path, "wb").write(text.replace("\r\n", "\n").encode("utf-8"))
PY
  CHANGED=true
done

echo "changed=${CHANGED}"
if [ -n "${GITHUB_OUTPUT:-}" ]; then
  echo "changed=${CHANGED}" >> "$GITHUB_OUTPUT"
fi
