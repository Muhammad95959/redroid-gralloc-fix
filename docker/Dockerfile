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

COPY --chmod=0755 patch-in-place.sh /tmp/patch-in-place.sh
RUN /tmp/patch-in-place.sh && rm -f /tmp/patch-in-place.sh
