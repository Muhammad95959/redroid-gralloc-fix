#!/bin/sh
# Apply in-place byte patches to files inside the image being built.
#
# Invoked from the Dockerfile as `busybox sh patch-in-place.sh`: a redroid image
# is a bare Android rootfs with no /bin/sh, so it cannot run this directly, and
# this script must not assume anything else is present either (no /tmp, no
# TMPDIR, no python, no coreutils beyond what busybox provides).
#
# Environment (injected from the Dockerfile ARG):
#   PATCHES  space-separated patch specs, each `TARGET@OFFSET:FROM>TO`
#            e.g. /vendor/lib64/hw/gralloc.gbm.so@0x57d2:31c9>b104
#                 /system/lib64/libcutils.so@0xd5b0:554889>b001c3
#
# The build fails unless the bytes found at OFFSET are exactly FROM (patch
# needed) or TO (already patched), so an upstream image bump can never silently
# ship an unpatched library.
#
# Portable on purpose: no bash-isms, no python, no compiler. Runs under
# dash/bash/toybox, which is all the base image is guaranteed to have.

set -eu

: "${PATCHES:?}"

apply_one() {
    spec=$1
    target=${spec%@*}
    rest=${spec#*@}
    offset_spec=${rest%%:*}
    bytes=${rest#*:}
    from=${bytes%%>*}
    to=${bytes#*>}

    if [ -z "$target" ] || [ "$offset_spec" = "$rest" ] || [ "$from" = "$bytes" ] || [ -z "$to" ]; then
        echo "ERROR: malformed patch spec: $spec" >&2
        exit 1
    fi

    [ -f "$target" ] || {
        echo "ERROR: $target not found in image" >&2
        exit 1
    }

    [ "${#from}" -eq "${#to}" ] || {
        echo "ERROR: $target: FROM and TO differ in length" >&2
        exit 1
    }

    offset=$(( offset_spec ))
    len=$(( ${#from} / 2 ))

    read_target() {
        dd if="$target" bs=1 skip="$offset" count="$len" 2>/dev/null \
            | od -An -tx1 | tr -d ' \n'
    }

    current=$(read_target)

    if [ "$current" = "$to" ]; then
        echo "already patched: $target @ $offset_spec = $current"
        return 0
    fi

    if [ "$current" != "$from" ]; then
        echo "ERROR: $target has '$current' at $offset_spec, expected '$from'" >&2
        echo "The upstream library changed. Re-verify the offset before rebuilding." >&2
        exit 1
    fi

    patch_bytes="$target.patchbytes"
    for pair in $(printf '%s' "$to" | fold -w2); do
        printf "\\$(printf '%03o' $((0x$pair)))" >> "$patch_bytes"
    done

    # dd writes in place: inode, mode and SELinux label are preserved.
    dd if="$patch_bytes" of="$target" bs=1 seek="$offset" conv=notrunc 2>/dev/null
    rm -f "$patch_bytes"

    patched=$(read_target)
    [ "$patched" = "$to" ] || {
        echo "ERROR: verification failed, found '$patched' at $offset_spec" >&2
        exit 1
    }

    echo "patched: $target @ $offset_spec $from -> $patched"
}

# Unquoted on purpose: the specs are space-separated and paths contain no spaces.
for spec in $PATCHES; do
    apply_one "$spec"
done
