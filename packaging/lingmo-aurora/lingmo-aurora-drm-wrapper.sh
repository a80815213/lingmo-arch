#!/bin/sh
# LINGMO_AURORA_DRM_WRAPPER
# Inject --drm-device when aurora's own device enumeration finds nothing.
#
# aurora enumerates DRM cards through libdrm, which describes nothing for a
# driver that is not on the PCI bus when built without udev support. Hyper-V
# guests hit this: hyperv_drm lives on VMBus, so /sys/bus/pci/devices is empty
# and aurora aborts with "No DRM devices found" -> the compositor never
# confirms startup and the user is left staring at a black screen.
#
# The real compositor is moved to /usr/lib/lingmo-aurora/lingmo-aurora.real
# at packaging time; lingmo-session's hard-coded /usr/bin/lingmo-aurora call
# lands here instead. This wrapper picks the first card with a connected
# connector (and falls back to the first card node) and passes it explicitly.
REAL=/usr/lib/lingmo-aurora/lingmo-aurora.real

# The caller already chose a display mode: pass through untouched.
for a in "$@"; do
    case "$a" in
        --drm-device|--drm-device=*|--no-drm) exec "$REAL" "$@" ;;
    esac
done

# Prefer a card with a connected connector.
DEV=""
for c in /sys/class/drm/card[0-9]*; do
    [ -d "$c" ] || continue
    card=$(basename "$c")
    for st in "$c"/*/status; do
        [ -f "$st" ] || continue
        if [ "$(cat "$st" 2>/dev/null)" = "connected" ]; then
            DEV="/dev/dri/$card"
            break 2
        fi
    done
done

# Fallback: the first card node the kernel exported.
if [ -z "$DEV" ]; then
    for d in /dev/dri/card[0-9]*; do
        [ -e "$d" ] && { DEV="$d"; break; }
    done
fi

# No card at all: let the real binary produce its usual diagnostic.
[ -z "$DEV" ] && exec "$REAL" "$@"

exec "$REAL" --drm-device "$DEV" "$@"
