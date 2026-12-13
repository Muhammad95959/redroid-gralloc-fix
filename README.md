# redroid-gralloc-fix

Republished [redroid](https://github.com/remote-android/redroid-doc) images with a
two-byte patch that fixes the `gralloc.gbm.so` SIGFPE (integer divide-by-zero)
crash on Android 15 and Android 16.

- Upstream issue: [remote-android/redroid-doc#930](https://github.com/remote-android/redroid-doc/issues/930)
- Symptom: a hard crash / restart loop as soon as anything allocates a graphic
  buffer in a pixel format `>= 0x2B` (e.g. `RGBA_1010102`).
- Cause: the bpp lookup in `gralloc_gbm_bo_create` returns `0` for those formats,
  which then gets used as a divisor.
- Fix: patch the bpp value inline — `0x57d2: 31 c9` (`mov ecx, 0`) becomes
  `b1 04` (`mov cl, 4`) on the amd64 builds of `15.0.0-250627` and
  `16.0.0-250627` (those two libraries are byte-identical, same sha256).

The Android 15 image changes nothing else: same base, same entrypoint, same
Android version. The Android 16 image carries one extra three-byte patch,
because stock 16 does not boot on mainline kernels at all — see
[Android 16 also needs the ashmem fix](#android-16-also-needs-the-ashmem-fix).

## Usage

```bash
docker run -itd --privileged --name redroid15 \
  -v ~/redroid-data:/data -p 5555:5555 \
  muhammad95959/redroid:15.0.0-gralloc \
  androidboot.redroid_gpu_node=/dev/dri/renderD128 \
  androidboot.redroid_gpu_mode=guest
```

Boot args stay a runtime concern, not baked into the image: the GPU node is
host-specific. Disabling the emulator Bluetooth app (`pm disable-user --user 0
com.android.bluetooth`) needs a booted Android, so it belongs in your compose
file or provisioning script too.

## Building

```bash
scripts/build.sh redroid-15          # build, load into local docker
scripts/build.sh redroid-15 --push   # build and push all tags in TAGS
```

The script reads `docker/versions/<name>.env` and does nothing else, so CI runs
the exact same path. It is wired to `muhammad95959/redroid` and to this repo's
URL; `scripts/build.sh` refuses to `--push` while `IMAGE` still starts with
`YOUR`. Forking to your own account means editing `IMAGE` in every
`docker/versions/*.env` and the `org.opencontainers.image.source` label in
`docker/Dockerfile`. Check with:

```bash
grep -rnE 'YOURDOCKERHUBUSER|YOURGITHUBUSER' . --exclude-dir=.git
```

Docker Hub setup: create the repo (public, so anonymous pulls work), then
`docker login` locally. CI needs repo secrets `DOCKERHUB_USERNAME` and
`DOCKERHUB_TOKEN` (an access token with read/write).

## How it works

`docker/Dockerfile` is version-agnostic — it only takes build args. The version
env file supplies them:

| Variable | Meaning |
|---|---|
| `BASE_REF` / `BASE_DIGEST` | upstream tag and the single-platform digest it is pinned to |
| `PLATFORMS` | build platform (`linux/amd64` today) |
| `PATCHES` | space-separated `TARGET@OFFSET:FROM>TO` patch specs |
| `TAGS` | every image tag to publish for this version |

`docker/patch-in-place.sh` does the work in the build: for every spec it reads
the bytes at `OFFSET`, and

- equal to `TO` → already patched, no-op;
- equal to `FROM` → writes `TO` with `dd` in place (inode, mode and SELinux
  label preserved) and re-reads to verify;
- anything else → **build fails** and prints the bytes it actually found.

Getting there took one non-obvious step: a redroid image is a *bare Android
rootfs* — one squashed layer, no `Env`, and crucially no `/bin/sh`, so a plain
`RUN` cannot execute anything. The build therefore bind-mounts a statically
linked busybox (`busybox:1.38.0-musl`; the default `busybox` flavour is dynamic)
for that one step, installs its applets into a throwaway `PATH` dir, patches,
and deletes everything again. Nothing is added to the image and nothing is
assumed about what upstream ships — including `TMPDIR`, which is why the temp
bytes file is written next to the target instead of via `mktemp`.

That last branch is the point of the whole design: when upstream ships a new
build, CI goes red instead of publishing an image with a stale offset.

## Verifying an image

```bash
cid=$(docker create muhammad95959/redroid:16.0.0-gralloc)
docker cp "$cid:/vendor/lib64/hw/gralloc.gbm.so" /tmp/gralloc.gbm.so
docker cp "$cid:/system/lib64/libcutils.so" /tmp/libcutils.so
docker rm "$cid"
od -An -tx1 -j 0x57d2 -N2 /tmp/gralloc.gbm.so     # expect: b1 04
od -An -tx1 -j 0xd5b0 -N3 /tmp/libcutils.so       # expect: b0 01 c3 (16 only)

docker inspect --format '{{index .Config.Labels "redroid.patch"}}' \
  muhammad95959/redroid:16.0.0-gralloc
```

There is deliberately no `docker run --entrypoint sh` trick here: the image is a
bare Android rootfs with no `/bin/sh`, and `/system/bin/sh` is not on the default
`PATH` either.

## Hot-patching a running container

`scripts/patch-redroid-gralloc.sh` patches the library in place inside an
already-running container, no rebuild needed:

```bash
scripts/patch-redroid-gralloc.sh -c redroid15   # patch + apply, then restart it
```

Useful while iterating; the image build above is the reproducible path. This repo's
copy is the only one — the old `~/Scripts` duplicate was retired once the published
images made hot-patching a fallback rather than the way you run redroid.

## Android 16 also needs the ashmem fix

Android 16 changed how `libcutils` picks its shared-memory backend: it uses
memfd for ashmem only if the kernel answers ashmem's ioctls on a memfd (an
Android Common Kernel patch), and otherwise falls back to `/dev/ashmem`, which
mainline kernels dropped in 5.18. On a mainline kernel (Arch, Fedora, Ubuntu
generic, …) stock redroid 16 therefore never reaches a usable UI:

```
*** FATAL EXCEPTION IN SYSTEM PROCESS: main
java.lang.RuntimeException: Failed to create ashmem: No such file or directory
```

Android 15 has no such gate, which is why `15.0.0-gralloc` boots on the same
host unchanged.

Forcing the memfd branch on fixes it: `0xd5b0` is the static initializer behind
`has_memfd_support()`, and every inlined copy of the check calls it and caches
its return value in `.bss`. Returning `1` early —

```
0xd5b0: 55 48 89   push %rbp; mov %rsp,%rbp   (prologue)
     -> b0 01 c3   mov $1,%al; ret
```

— makes libcutils use memfd unconditionally. memfd itself is available on every
kernel since 3.17 and is the backend Android 15 already uses, so this changes
nothing on kernels where 16 did boot, and it is *not* a kernel patch: the
published image is still a userspace-only change to the same pinned base.

Verified on a 7.3 mainline kernel: stock 16 dies with SIGFPE
(`FPE_INTDIV`, `rcx=0`) in
`/vendor/bin/hw/android.hardware.graphics.allocator@2.0-service` even with the
ashmem fix applied; the published 16 image boots in ~12 s, composes at
1080x2400, and logs zero `SIGFPE` / `Fatal signal` entries.

## Adding a new version

1. Copy a version file: `cp docker/versions/redroid-16.env docker/versions/redroid-17.env`
   and fill in `ANDROID_VERSION`, `BASE_REF`, `BASE_DIGEST` (get the per-arch digest
   from `docker buildx imagetools inspect redroid/redroid:<tag>`), `PATCHES`, `TAGS`.
2. Re-verify every offset — they do *not* carry across builds:
   ```bash
   docker create --name probe redroid/redroid:17.0.0-<date>
   docker cp probe:/vendor/lib64/hw/gralloc.gbm.so ./gralloc.gbm.so
   docker rm probe
   objdump -d gralloc.gbm.so | less    # locate the bpp divide in gralloc_gbm_bo_create
   ```
   Or just run `scripts/build.sh redroid-17 --load`: a wrong offset fails fast and
   prints the bytes at that location, which is often enough to find the real one.
   If the new version no longer crashes at all, drop that spec from `PATCHES` —
   don't patch blindly.
3. Only once it builds and boots: add `"redroid-17"` to `DEFAULT_VERSIONS` in
   `.github/workflows/build.yml` — the `smoke` job already covers every file in
   `docker/versions/`.
4. `scripts/build.sh redroid-17`, boot it, confirm no SIGFPE under `logcat`, push.

## Caveats

- **Architecture.** Both offsets are from the amd64 builds. Publishing one tag
  for both amd64 and arm64 would ship the wrong thing on arm64. For arm64, add a
  separate `redroid-16-arm64.env` with its own verified offsets,
  `PLATFORMS=linux/arm64` and `-arm64` tags, then join the two into a manifest
  list if you want one tag.
- **memfd is forced on 16.** The image ignores `androidboot.use_memfd=0`: on a
  kernel that still has `/dev/ashmem`, 16 uses memfd too. That is the backend
  Android 15 already uses, but if a vendor blob insists on ashmem *ioctls* on
  those fds it will break; the LD_PRELOAD shims in the holtdroid project exist
  for exactly that case.
- **Offset drift.** Any upstream rebuild can move the bytes. The digest pin plus
  the failing build guard against silently unpatched output.
- **Weekly CI run** rebuilds against the pinned base to catch drift and report it
  as a failed run; it does not bump anything automatically.
- **Provenance.** These are republished AOSP/redroid images, not independent
  builds. The `redroid.patch` and `org.opencontainers.image.source` labels record
  what was changed and where. Add a `LICENSE` before making the repo public if
  you care about that.
