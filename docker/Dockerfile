# syntax=docker/dockerfile:1

# Rebuilds a stock redroid image with a single in-place byte patch applied to a
# native library. Everything version-specific comes from docker/versions/<name>.env
# via scripts/build.sh, so this file never needs editing for a new Android version.
ARG BASE_IMAGE=redroid/redroid:15.0.0-250627
FROM ${BASE_IMAGE}

ARG ANDROID_VERSION=15
ARG BASE_REF=redroid/redroid:15.0.0-250627
ARG PATCH_TARGET=/vendor/lib64/hw/gralloc.gbm.so
ARG PATCH_OFFSET=0x57d2
ARG PATCH_FROM=31c9
ARG PATCH_TO=b104

LABEL org.opencontainers.image.title="redroid-${ANDROID_VERSION}-gralloc" \
      org.opencontainers.image.description="redroid ${ANDROID_VERSION} with the gralloc.gbm SIGFPE fix (remote-android/redroid-doc#930)" \
      org.opencontainers.image.base.name="${BASE_REF}" \
      org.opencontainers.image.source="https://github.com/Muhammad95959/redroid-gralloc-fix" \
      redroid.patch="${PATCH_TARGET}@${PATCH_OFFSET}:${PATCH_FROM}>${PATCH_TO}"

# redroid is a bare Android rootfs: no /bin/sh, no coreutils, no python, nothing
# to run a script with. A *statically* linked busybox (the -musl flavour is
# static, plain busybox:1.38 is not) is bind-mounted for this one step: it must
# land as ".../busybox" because busybox picks its applet from argv[0]. It gets
# installed into a throwaway PATH dir and removed again, so nothing is added to
# the image (in-place dd keeps inode, mode and SELinux label).
COPY --chmod=0755 patch-in-place.sh /patch-in-place.sh
RUN --mount=type=bind,from=busybox:1.38.0-musl,source=/bin/busybox,target=/bb/busybox \
    ["/bb/busybox", "sh", "-c", "/bb/busybox mkdir -p /bbin && /bb/busybox --install -s /bbin && export PATH=/bbin:$PATH && /bb/busybox sh /patch-in-place.sh && rm -rf /bbin /patch-in-place.sh"]
