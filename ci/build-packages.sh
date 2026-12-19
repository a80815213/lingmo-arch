#!/usr/bin/env bash
# Builds the Lingmo desktop packages, in dependency order, inside an Arch
# Linux container. Run as root; makepkg itself runs as the unprivileged
# `builder`.
#
#   ci/build-packages.sh                      # every package
#   ci/build-packages.sh lingmo-core          # just this one, and its own
#                                             # deps must already be in out/repo
#
# Each package is installed into the container before the next one is built,
# and added to out/repo, so a package built here satisfies the ones that need
# it without waiting for a published repository.
set -Eeuo pipefail

SRC="${SRC:-/src}"
OUT="${OUT:-/out}"
REPO="$OUT/repo"
BUILDER=builder
WORK="/home/$BUILDER"

# Dependency order: a package appears after everything it links or needs.
#   cadence            header-only timing library
#   lingmo-graphics    theming engine, used by the SDK when present
#   lingmo-sdk         draws with Skia; this is the long build
#   lingmo-framework   session services on top of the SDK
#   lingmo-qt-plugins  Qt platform theme, independent of the SDK
#   lingmo-core        session backend, needs SDK + framework
#   lingmo-aurora      the compositor, needs SDK + framework
ORDER=(
  lzfse
  # libical 3. Arch's libical 4 turned icalrecurrencetype into an opaque
  # reference-counted object, which lingmo-calendar has not been ported to
  # yet. It installs into its own prefix, so it costs nothing to keep here.
  libical3
  cadence
  lingmo-graphics
  lingmo-sdk
  lingmo-framework
  lingmo-qt-plugins
  lingmo-core
  lingmo-aurora
  lingmo-dm
  lingmo-cursor-themes
  lingmo-systemicons
  lingmo-icon-theme
  lingmo-wallpapers
  lingmo-plymouth
  lingmo-grub-config
  lingmo-filemanager
  lingmo-terminal
  lingmo-settings
  lingmo-system-monitor
  lingmo-text-editor
  lingmo-video-player
  lingmo-calendar
  lingmo-calculator
  lingmo-clock
  lingmo-photos
  lingmo-search
  lingmo-archive-manager
  lingmo-reminders
  lingmo-image-viewer
  lingmo-image-writer
  lingmo-disk-manager
  lingmo-font-viewer
  lingmo-music-player
  lingmo-package-installer
  # lingmo-wine depends on xdg-desktop-portal-lingmo, so the portal has to
  # be built first. Nothing after it depends on wine.
  xdg-desktop-portal-lingmo
  lingmo-wine
  lingmo-appstore
  lingmo-initial-setup
  lingmo-installer
  lingmo-computer-use
  # Arke is a standalone third-party app; the metapackage pulls it in.
  arke
  lingmo-desktop
)

say() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }

say "toolchain"

# A transaction that installs or upgrades the linux package ends with the
# mkinitcpio hook (Exec = /usr/bin/mkinitcpio -p linux, AbortOnFailure).
# In a container that hook cannot work: kmod cannot query a kernel that
# is not running, so mkinitcpio dies with "Cannot acquire used modules"
# and pacman aborts the whole transaction. lingmo-wine pulls ntsync-autoload,
# which pulls linux, which used to fail the build here. Hand mkinitcpio a
# configuration with no autodetect modules so the hook still exits 0 and
# the transaction completes; only files on disk are needed to build.
cat > /etc/mkinitcpio.conf <<'EOF'
MODULES=()
BINDS=(/etc/mkinitcpio.d/*)
FILES=()
HOOKS=(base)
COMPRESSION=zstd
EOF

pacman -Syu --noconfirm --needed base-devel sudo git >/dev/null

# Pacman hooks are written for real machines: they load kernel modules,
# restart daemons, rebuild the initramfs and refresh caches. In a container
# none of that works -- the system was not booted with systemd, there is no
# PackageKit daemon -- and a hook that fails marks the whole transaction as
# failed. makepkg then aborts on "command failed to execute correctly" even
# though every package installed fine. The build only needs files on disk, so
# every hook is removed once and the count is printed to prove it happened.
HOOK_DIRS="/usr/share/libalpm/hooks /usr/share/alpm/hooks /etc/pacman.d/hooks"
removed=0
for d in $HOOK_DIRS; do
  [ -d "$d" ] || continue
  for f in "$d"/*.hook; do
    [ -e "$f" ] || continue
    rm -f "$f" && removed=$((removed + 1))
  done
done
say "disabled $removed pacman hooks (they cannot run in a container)"

if ! id "$BUILDER" >/dev/null 2>&1; then
  useradd -m -G wheel -s /bin/bash "$BUILDER"
  printf '%s ALL=(ALL) NOPASSWD: ALL\n' "$BUILDER" > /etc/sudoers.d/10-builder
  chmod 440 /etc/sudoers.d/10-builder
fi

# GPG signing: set up the builder's keyring if a signing key was provided.
if [ -n "${GPG_KEYID:-}" ] && [ -f "${GPG_KEY_FILE:-/src/.gpg-key}" ]; then
  say "setting up GPG signing for $BUILDER"
  KEY_HOME="$WORK/.gnupg"
  install -d -o "$BUILDER" -g "$BUILDER" -m 700 "$KEY_HOME"
  cp "${GPG_KEY_FILE:-/src/.gpg-key}" "$WORK/gpg-key.asc"
  chown "$BUILDER:$BUILDER" "$WORK/gpg-key.asc"
  sudo -u "$BUILDER" gpg --batch --homedir "$KEY_HOME" --import "$WORK/gpg-key.asc"
  KEY_FP=$(sudo -u "$BUILDER" gpg --homedir "$KEY_HOME" \
    --list-secret-keys --with-colons 2>/dev/null \
    | awk -F: '/^fpr:/{print $10; exit}')
  if [ -n "$KEY_FP" ]; then
    printf "%s:6:\n" "$KEY_FP" | sudo -u "$BUILDER" \
      gpg --homedir "$KEY_HOME" --import-ownertrust 2>/dev/null
  fi
  cat /etc/makepkg.conf > "$WORK/.makepkg.conf.sign"
  printf '\nPkgSign = yes\nPGPKey = %s\n' "$GPG_KEYID" >> "$WORK/.makepkg.conf.sign"
  chown "$BUILDER:$BUILDER" "$WORK/.makepkg.conf.sign"
fi

install -d -o "$BUILDER" -g "$BUILDER" "$REPO" "$WORK/pkgs"

# The repository of what this run has built so far. Without it, building
# lingmo-core would need lingmo-sdk from somewhere else. It is only added to
# pacman.conf once it holds a database: a section pointing at a missing
# database makes every transaction fail, not just this one.
SIGLEVEL="Never"
REPO_ADD_ARGS="-q -R"

add_local_repo() {
  grep -q '^\[lingmo-local\]' /etc/pacman.conf && return 0
  printf '\n[lingmo-local]\nSigLevel = %s\nServer = file://%s\n' "$SIGLEVEL" "$REPO" \
    >> /etc/pacman.conf
}

# A repository restored from a previous run: register it up front so its
# packages can be installed by name, and let the loop below reuse them
# instead of compiling Skia again.
if [ -f "$REPO/lingmo-local.db.tar.zst" ]; then
  add_local_repo
  pacman -Syy --noconfirm >/dev/null
fi

rm -rf "$WORK/packaging"
cp -a "$SRC/packaging" "$WORK/packaging"
chown -R "$BUILDER:$BUILDER" "$WORK"

WANT=("$@")
wanted() {
  (( ${#WANT[@]} == 0 )) && return 0
  local p
  for p in "${WANT[@]}"; do
    [[ "$p" == "$1" ]] && return 0
  done
  return 1
}

built=()
failed=()
verify_failed=0
for pkg in "${ORDER[@]}"; do
  wanted "$pkg" || continue

  # A package an earlier run already built is reused as it is: rebuilding it
  # would mean compiling Skia again for nothing. The cached file must match
  # the current PKGBUILD's pkgver/pkgrel, otherwise the PKGBUILD was changed
  # (a dependency fixed, a patch added) and the cached build is stale —
  # reusing it would publish the old package forever.
  pkgver=$(sed -n 's/^pkgver=//p' "$WORK/packaging/$pkg/PKGBUILD" | tr -d "'")
  pkgrel=$(sed -n 's/^pkgrel=//p' "$WORK/packaging/$pkg/PKGBUILD" | tr -d "'")
  if (( ${#WANT[@]} == 0 )) &&
     ls "$REPO"/"${pkg}-${pkgver}-${pkgrel}-"*.pkg.tar.zst >/dev/null 2>&1; then
    say "reusing $pkg ($pkgver-$pkgrel)"
    pacman -S --noconfirm --needed "$pkg" >/dev/null
    built+=("$pkg")
    continue
  fi

  say "building $pkg"
  if ! ( cd "$WORK/packaging/$pkg" &&
         sudo -u "$BUILDER" env PKGDEST="$WORK/pkgs" \
           makepkg -f --syncdeps --noconfirm --nocheck ); then
    printf '\033[31m==> %s FAILED\033[0m\n' "$pkg"
    failed+=("$pkg")
    break
  fi

  # Publish into the local repository, then install, so the next package can
  # resolve this one by name. Only this package's file is copied: the previous
  # ones are already in the repository, and copying them again makes repo-add
  # re-register entries it already holds. Debug packages stay out of the
  # repository; they are only built because makepkg makes them by default.
  copied=()
  for f in "$WORK"/pkgs/*.pkg.tar.zst; do
    case "$(basename "$f")" in
      *-debug-*) continue ;;
      "${pkg}-"*)
        # A signature left over from an earlier build of the same file name
        # would make pacman -U verify against a key this container does not
        # have. The package is signed again after the loop.
        rm -f "$REPO/$(basename "$f").sig"
        cp "$f" "$REPO"/; copied+=("$REPO/$(basename "$f")")
        ;;
    esac
  done
  (( ${#copied[@]} )) || { printf '\033[31m==> %s produced no package\033[0m\n' "$pkg"; failed+=("$pkg"); break; }
  chown "$BUILDER:$BUILDER" "${copied[@]}"
  sudo -u "$BUILDER" repo-add $REPO_ADD_ARGS "$REPO/lingmo-local.db.tar.zst" \
    "${copied[@]}"
  add_local_repo
  pacman -Syy --noconfirm >/dev/null
  pacman -U --noconfirm "${copied[@]}" >/dev/null

  built+=("$pkg")
done

# Debug packages are not part of the repository: nothing installs them and
# they double the published size.
if ls "$REPO"/*-debug-*.pkg.tar.zst >/dev/null 2>&1; then
  say "dropping debug packages"
  rm -f "$REPO"/*-debug-*.pkg.tar.zst "$REPO"/*-debug-*.pkg.tar.zst.sig
  rm -f "$REPO"/lingmo-local.db "$REPO"/lingmo-local.db.tar.zst \
        "$REPO"/lingmo-local.db.tar.zst.old \
        "$REPO"/lingmo-local.files "$REPO"/lingmo-local.files.tar.zst \
        "$REPO"/lingmo-local.files.tar.zst.old
  sudo -u "$BUILDER" repo-add -q "$REPO/lingmo-local.db.tar.zst" \
    "$REPO"/*.pkg.tar.zst
fi

# Sign packages with GPG (inside the container, where gpg and the key are).
if [ -n "${GPG_KEYID:-}" ] && [ -f "${GPG_KEY_FILE:-/src/.gpg-key}" ]; then
  say "signing packages"
  KEY_HOME="$WORK/.gnupg"
  if sudo -u "$BUILDER" gpg --batch --homedir "$KEY_HOME" \
       --list-secret-keys --with-colons 2>/dev/null | grep -q '^sec:'; then
    SIG_COUNT=0
    for f in "$REPO"/*.pkg.tar.zst; do
      # --yes: packages restored from the cache already carry a .sig from the
      # run that built them, and gpg refuses to overwrite an existing output
      # file in batch mode. Without it every reused package fails to sign and
      # the published repository ends up with unsigned packages, which pacman
      # then rejects because SigLevel is Required.
      # The key ring was created as $BUILDER, but the package files come from
      # makepkg runs, cache restores and repo-add, so ownership is not a given.
      # A root-owned package is readable by gpg but gpg then cannot drop the
      # signature next to it, and every sign attempt fails with EACCES.
      rm -f "$f.sig"
      chown "$BUILDER:$BUILDER" "$f"
      if sudo -u "$BUILDER" gpg --batch --yes --homedir "$KEY_HOME" \
           --detach-sign --output "$f.sig" "$f"; then
        chown "$BUILDER:$BUILDER" "$f.sig"
        SIG_COUNT=$((SIG_COUNT + 1))
      else
        say "failed to sign $(basename "$f")"
      fi
    done
    say "signing done: $SIG_COUNT signatures"
    if (( SIG_COUNT != $(ls "$REPO"/*.pkg.tar.zst | wc -l) )); then
      say "not every package could be signed, refusing to publish"
      exit 1
    fi
  else
    say "GPG key not found in the container keyring, skipping signing"
  fi
fi

say "packages"
if (( ${#built[@]} )); then
  for f in "$REPO"/*.pkg.tar.zst; do
    printf '  %-46s %8s\n' "$(basename "$f")" "$(du -h "$f" | cut -f1)"
  done
  ( cd "$REPO" && sha256sum ./*.pkg.tar.zst > SHA256SUMS )
fi

# Compiling is not integrating: check the session entry, the display manager
# and the libraries before calling this a success. Only a full build can be
# checked this way.
if (( ${#WANT[@]} == 0 )); then
  say "verifying the install"
  bash "$SRC/ci/verify-install.sh" || verify_failed=1
else
  say "partial build (${WANT[*]}): skipping the whole-install verification"
fi

if (( ${#failed[@]} )) || (( verify_failed )); then
  printf '\n\033[31mBUILD_FAILED%s\033[0m\n' \
    "$( (( ${#failed[@]} )) && printf ': %s' "${failed[*]}" )"
  exit 1
fi
printf '\nBUILD_OK: %s\n' "${built[*]}"
