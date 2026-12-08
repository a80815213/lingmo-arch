#!/usr/bin/env bash
# Checks that the packages, once installed, actually form a desktop: the
# session entry exists, the compositor binary is there, the SDK library is
# registered, and the applications show up in the menu. Run inside the build
# container after a full build.
set -uo pipefail

fail=0
ok()   { printf '  \033[32mok\033[0m    %s\n' "$*"; }
bad()  { printf '  \033[31mFAIL\033[0m  %s\n' "$*"; fail=1; }

echo "packages"
for p in lingmo-sdk lingmo-framework lingmo-core lingmo-aurora lingmo-dm \
         lingmo-filemanager lingmo-terminal lingmo-settings lingmo-desktop; do
    if pacman -Q "$p" >/dev/null 2>&1; then
        ok "$p $(pacman -Q "$p" | cut -d' ' -f2)"
    else
        bad "$p is not installed"
    fi
done

echo "session"
if ls /usr/share/wayland-sessions/*lingmo*.desktop >/dev/null 2>&1; then
    ok "wayland session: $(basename "$(ls /usr/share/wayland-sessions/*lingmo*.desktop | head -1)")"
else
    bad "no lingmo wayland-sessions entry"
fi

echo "compositor"
comp=$(command -v lingmo-aurora || command -v aurora || true)
if [ -n "$comp" ]; then
    ok "compositor at $comp"
else
    bad "no lingmo-aurora binary on PATH"
fi

echo "display manager"
if [ -f /usr/lib/systemd/system/lingmo-dm.service ]; then
    ok "lingmo-dm.service present"
else
    bad "lingmo-dm.service missing"
fi

echo "libraries"
# Packages installed by this same run are not in the loader cache yet: the
# build container disables every pacman hook (they cannot run there), and
# the hook that normally refreshes ldconfig after an install is one of
# them. Without this the cache is stale and every library reads as missing.
ldconfig >/dev/null 2>&1 || true
# DEBUG: show what ldconfig actually did, so a failure here is diagnosable
# instead of a silent cache miss.
echo "  debug: ldconfig exit: $(ldconfig >/dev/null 2>&1; echo $?)"
echo "  debug: liblingmo files on disk:"
ls -la /usr/lib/liblingmo-sdk* /usr/lib/liblingmo-graphics* 2>&1 | sed 's/^/    /'
echo "  debug: cache entries:"
ldconfig -p 2>/dev/null | grep -i lingmo | sed 's/^/    /'
missing_lib=0
# The libraries are liblingmo-sdk.so and liblingmo-graphics.so: the grep is
# case-insensitive because the check used to be written libLingmoSDK, which
# never matched the lowercase file the packages actually install.
for lib in liblingmo-sdk liblingmo-graphics; do
    if ldconfig -p 2>/dev/null | grep -qi "$lib"; then
        ok "$lib registered"
    else
        bad "$lib not in the loader cache"
        missing_lib=1
    fi
done

echo "applications"
count=$(ls /usr/share/applications/*lingmo*.desktop 2>/dev/null | wc -l)
if [ "$count" -ge 5 ]; then
    ok "$count lingmo .desktop entries"
else
    bad "only $count lingmo .desktop entries (expected at least 5)"
fi

echo "unresolved libraries"
# Only files owned by the lingmo packages are checked: scanning all of
# /usr/bin also flags system packages whose optional libraries are not
# installed in the minimal container (arpd, calamares, ghostscript...),
# which says nothing about this repository.
broken=$(pacman -Qq | while read -r p; do
      case "$p" in
        lingmo-*|cadence|libical3|lzfse|xdg-desktop-portal-lingmo) ;;
        *) continue ;;
      esac
      pacman -Ql "$p" 2>/dev/null | awk 'NF>1 {print $2}'
    done | while read -r f; do
        [ -f "$f" ] || continue
        case "$f" in
          *.so*|*.desktop|*.cache|*.mo|*.png|*.svg|*.xml|*.json|*.hook|*.conf|*.service|*.socket|*.directory|*.locale|*.md|*.txt|*.html|*.py|*.sh) continue ;;
        esac
        ldd "$f" 2>/dev/null | grep "not found" | sed "s|^|      $f: |"
      done | sort -u | head -30)
if [ -z "$broken" ]; then
    ok "no unresolved shared libraries"
else
    bad "unresolved libraries:"
    printf '%s\n' "$broken" | sed 's/^/        /'
fi

if [ "$fail" -ne 0 ]; then
    echo
    echo "VERIFY_FAILED"
    exit 1
fi
echo
echo "VERIFY_OK"
