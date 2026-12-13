#!/bin/sh
# Apply one in-place byte patch to a file inside the image being built.
#
# Invoked from the Dockerfile as `busybox sh patch-in-place.sh`: a redroid image
# is a bare Android rootfs with no /bin/sh, so it cannot run this directly, and
# this script must not assume anything else is present either (no /tmp, no
# TMPDIR, no python, no coreutils beyond what busybox provides).
#
# Environment (injected from Dockerfile ARGs):
#   PATCH_TARGET  absolute path of the file to patch
#   PATCH_OFFSET  0x-prefixed byte offset
#   PATCH_FROM    expected bytes at that offset, hex
#   PATCH_TO      replacement bytes, hex
#
# The build fails unless the bytes found at PATCH_OFFSET are exactly PATCH_FROM
# (patch needed) or PATCH_TO (already patched), so an upstream image bump can
# never silently ship an unpatched library.
#
# Portable on purpose: no bash-isms, no python, no compiler. Runs under
# dash/bash/toybox, which is all the base image is guaranteed to have.

set -eu

: "${PATCH_TARGET:?}" "${PATCH_OFFSET:?}" "${PATCH_FROM:?}" "${PATCH_TO:?}"

[ -f "$PATCH_TARGET" ] || {
    echo "ERROR: $PATCH_TARGET not found in image" >&2
    exit 1
}

[ "${#PATCH_FROM}" -eq "${#PATCH_TO}" ] || {
    echo "ERROR: PATCH_FROM and PATCH_TO differ in length" >&2
    exit 1
}

offset=$(( PATCH_OFFSET ))
len=$(( ${#PATCH_FROM} / 2 ))

read_target() {
    dd if="$PATCH_TARGET" bs=1 skip="$offset" count="$len" 2>/dev/null \
        | od -An -tx1 | tr -d ' \n'
}

current=$(read_target)

if [ "$current" = "$PATCH_TO" ]; then
    echo "already patched: $PATCH_TARGET @ $PATCH_OFFSET = $current"
    exit 0
fi

if [ "$current" != "$PATCH_FROM" ]; then
    echo "ERROR: $PATCH_TARGET has '$current' at $PATCH_OFFSET, expected '$PATCH_FROM'" >&2
    echo "The upstream library changed. Re-verify the offset before rebuilding." >&2
    exit 1
fi

patch_bytes="$PATCH_TARGET.patchbytes"
for pair in $(printf '%s' "$PATCH_TO" | fold -w2); do
    printf "\\$(printf '%03o' $((0x$pair)))" >> "$patch_bytes"
done

# dd writes in place: inode, mode and SELinux label are preserved.
dd if="$patch_bytes" of="$PATCH_TARGET" bs=1 seek="$offset" conv=notrunc 2>/dev/null
rm -f "$patch_bytes"

patched=$(read_target)
[ "$patched" = "$PATCH_TO" ] || {
    echo "ERROR: verification failed, found '$patched' at $PATCH_OFFSET" >&2
    exit 1
}

echo "patched: $PATCH_TARGET @ $PATCH_OFFSET $PATCH_FROM -> $patched"
