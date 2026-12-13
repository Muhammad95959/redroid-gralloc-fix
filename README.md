# redroid-gralloc-fix

Republished [redroid](https://github.com/remote-android/redroid-doc) images for
Android 15 and 16 that fix two crashes in the stock images. Base image,
entrypoint and Android version stay the same; only two native libraries differ.

- [Overview](#overview)
- [Quick start](#quick-start)
- [Configuration](#configuration)
- [Troubleshooting](#troubleshooting)
- [Verify the patch](#verify-the-patch)
- [Background](#background)
- [Build](#build)
- [Hot-patch a running container](#hot-patch-a-running-container)
- [Caveats](#caveats)
- [License](#license)

## Overview

| Image | Fixes |
|---|---|
| `muhammad95959/redroid:15.0.0-gralloc` | gralloc crash |
| `muhammad95959/redroid:16.0.0-gralloc` | gralloc crash, and the ashmem boot failure on mainline kernels |
| `redroid/redroid:15.0.0-latest`, `16.0.0-latest` | stock, have neither fix |

## Quick start

You need Docker, kernel binder, and a render node from `ls /dev/dri`. Where
binder is a module, load it with
`sudo modprobe binder_linux devices="binder,hwbinder,vndbinder"`. Mainline
kernels have it built in.

Android 15:

```bash
docker run -itd --privileged --name redroid15 \
  -v redroid15-data:/data -p 127.0.0.1:5555:5555 \
  muhammad95959/redroid:15.0.0-gralloc \
  androidboot.redroid_gpu_mode=host \
  androidboot.redroid_gpu_node=/dev/dri/renderD128

adb connect localhost:5555
adb -s localhost:5555 wait-for-device shell \
  'while [ "$(getprop sys.boot_completed)" != 1 ]; do sleep 1; done'

# The emulator Bluetooth app crashes without hardware. 15 only.
adb -s localhost:5555 shell pm disable-user --user 0 com.android.bluetooth

scrcpy -s localhost:5555
```

Android 16 takes the same steps with `--name redroid16`,
`-p 127.0.0.1:5556:5555` and `16.0.0-gralloc`. Skip the Bluetooth line; 16 boots
without it.

```bash
docker stop redroid15                                       # data stays in the volume
docker start redroid15                                      # boot it again
docker rm -f redroid15 && docker volume rm redroid15-data   # remove everything
docker logs -f redroid15                                    # if it never boots
```

Never publish ADB on `0.0.0.0`. redroid's adb accepts any client, so a reachable
port is a reachable host. Without a render node, use
`androidboot.redroid_gpu_mode=guest` and drop `gpu_node`.

## Configuration

Boot args follow the image name. All of them are optional.

| Arg | What it does | Default |
|---|---|---|
| `androidboot.redroid_width`, `_height` | display size | 720, 1280 |
| `androidboot.redroid_dpi` | density | 320 |
| `androidboot.redroid_fps` | frame rate | 30 with GPU, 15 without |
| `androidboot.redroid_gpu_mode` | `host` for GPU rendering, `guest` for software | `guest` |
| `androidboot.redroid_gpu_node` | render node used by `host` | detected |
| `androidboot.use_memfd` | memfd instead of ashmem. `16.0.0-gralloc` ignores it and always uses memfd | false |
| `ro.*` | property overrides, for example `ro.secure=0` for a root shell | not set |

## Troubleshooting

- Restart loop, `SIGFPE` or `FPE_INTDIV` in `adb logcat -b crash`: stock image,
  use one of the patched ones.
- `Failed to create ashmem: No such file or directory` in `docker logs`: stock
  Android 16 on a mainline kernel (5.18 or later, no `/dev/ashmem`).
- Container runs, `adb` says offline: Android is still booting.
- Black screen or GL errors: try another node from `ls /dev/dri`, or
  `gpu_mode=guest`.
- Container exits immediately: binder is missing. Check `dmesg -T`.

## Verify the patch

```bash
cid=$(docker create muhammad95959/redroid:16.0.0-gralloc)
docker cp "$cid:/vendor/lib64/hw/gralloc.gbm.so" /tmp/gralloc.gbm.so
docker cp "$cid:/system/lib64/libcutils.so" /tmp/libcutils.so
docker rm "$cid"

od -An -tx1 -j 0x57d2 -N2 /tmp/gralloc.gbm.so    # b1 04
od -An -tx1 -j 0xd5b0 -N3 /tmp/libcutils.so      # b0 01 c3, 16 only
```

The `redroid.patch` label records the same specs, and `docker run --entrypoint sh`
does not work here: the image is a bare Android rootfs with no `/bin/sh`, and
`/system/bin/sh` is not on `PATH`.

## Background

### The gralloc crash

Upstream issue: [remote-android/redroid-doc#930](https://github.com/remote-android/redroid-doc/issues/930).

`gralloc_gbm_bo_create` looks up bytes per pixel for a buffer format. For formats
of `0x2B` and above, such as `RGBA_1010102`, the lookup returns 0 and that value
becomes a divisor. The allocating process dies with SIGFPE, which looks like a
crash or a restart loop.

The patch replaces `mov ecx, 0` with `mov cl, 4` at `0x57d2` in
`/vendor/lib64/hw/gralloc.gbm.so`, turning `31 c9` into `b1 04`. The library is
byte-identical in `15.0.0-250627` and `16.0.0-250627` (same sha256), so one
offset covers both.

### Android 16 and ashmem

Android 16 uses memfd for ashmem only when the kernel answers ashmem's ioctls on
a memfd, which needs an Android Common Kernel patch. Otherwise `libcutils` falls
back to `/dev/ashmem`, and mainline kernels removed that in 5.18. Stock 16 then
dies during boot:

```
*** FATAL EXCEPTION IN SYSTEM PROCESS: main
java.lang.RuntimeException: Failed to create ashmem: No such file or directory
```

`0xd5b0` in `/system/lib64/libcutils.so` is the static initializer behind
`has_memfd_support()`. Returning 1 early, `55 48 89` becoming `b0 01 c3`, makes
every inlined copy of the check cache that memfd works.

memfd has existed since 3.17 and Android 15 already uses it, so this changes
nothing on kernels where 16 did boot. It is a userspace change to the same
pinned base, not a kernel patch.

## Build

```bash
scripts/build.sh redroid-15          # build into the local docker
scripts/build.sh redroid-15 --push   # build and push every tag in TAGS
```

`docker/Dockerfile` is version-agnostic and only takes build args. The version
file supplies them:

| Variable | Meaning |
|---|---|
| `BASE_REF`, `BASE_DIGEST` | upstream tag, and the single-platform digest it is pinned to |
| `PLATFORMS` | build platform, `linux/amd64` today |
| `PATCHES` | space-separated `TARGET@OFFSET:FROM>TO` specs |
| `TAGS` | tags to publish for this version |

`docker/patch-in-place.sh` reads the bytes at each offset:

- equal to `TO`: already patched, nothing to do
- equal to `FROM`: writes `TO` with `dd` in place, keeping inode, mode and the
  SELinux label, then re-reads to verify
- anything else: the build fails and prints the bytes it found

A redroid image is a bare Android rootfs, one squashed layer with no `Env` and no
`/bin/sh`, so a plain `RUN` cannot execute anything. The build bind-mounts a
statically linked busybox (`busybox:1.38.0-musl`; the default flavour is
dynamic), installs its applets into a throwaway `PATH` directory, patches and
removes everything again. `TMPDIR` is not assumed either, so the temp file is
written next to the target instead of with `mktemp`.

CI runs two jobs. The smoke job builds a synthetic shell-less base with the
`FROM` bytes planted at each offset, applies every version file to it and asserts
the bytes changed, so a wrong offset fails in seconds. A weekly run rebuilds
against the pinned bases and fails on drift. Neither job bumps a tag.

### Add a new version

1. Copy `docker/versions/redroid-16.env` to `redroid-17.env` and set
   `ANDROID_VERSION`, `BASE_REF`, `BASE_DIGEST` (from
   `docker buildx imagetools inspect redroid/redroid:<tag>`), `PATCHES` and `TAGS`.
2. Verify the offsets, they do not carry across builds:
   ```bash
   docker create --name probe "redroid/redroid:17.0.0-<date>"
   docker cp probe:/vendor/lib64/hw/gralloc.gbm.so . && docker rm probe
   objdump -d gralloc.gbm.so | less    # the bpp divide in gralloc_gbm_bo_create
   ```
   `scripts/build.sh redroid-17` also fails fast on a wrong offset and prints the
   bytes it found. If the version no longer crashes, drop the spec instead of
   patching blindly.
3. Add `"redroid-17"` to `DEFAULT_VERSIONS` in `.github/workflows/build.yml`.
   The smoke job already covers every file in `docker/versions/`. Then build,
   boot it, confirm `logcat -b crash` stays empty, push.

## Hot-patch a running container

`scripts/patch-redroid-gralloc.sh` patches the library in place in a running
container, no rebuild needed. Handy while iterating; the image build is the
reproducible path.

```bash
scripts/patch-redroid-gralloc.sh -c redroid15   # patch, apply, restart
```

## Caveats

- amd64 only. The offsets come from the amd64 builds. arm64 needs its own version
  file with verified offsets, `PLATFORMS=linux/arm64` and `-arm64` tags.
- memfd is forced on 16. The image ignores `androidboot.use_memfd=0`. Android 15
  already uses memfd, but a vendor blob that needs ashmem ioctls on those fds
  will break. The LD_PRELOAD shims in the holtdroid project exist for that case.
- Any upstream rebuild can move the bytes. The digest pin and the failing build
  guard against publishing an unpatched image.
