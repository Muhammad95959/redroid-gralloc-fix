# redroid-gralloc-fix

Republished [redroid](https://github.com/remote-android/redroid-doc) images with a
two-byte patch that fixes the `gralloc.gbm.so` SIGFPE (integer divide-by-zero)
crash on Android 15.

- Upstream issue: [remote-android/redroid-doc#930](https://github.com/remote-android/redroid-doc/issues/930)
- Symptom: a hard crash / restart loop as soon as anything allocates a graphic
  buffer in a pixel format `>= 0x2B` (e.g. `RGBA_1010102`).
- Cause: the bpp lookup in `gralloc_gbm_bo_create` returns `0` for those formats,
  which then gets used as a divisor.
- Fix: patch the bpp value inline — `0x57d2: 31 c9` (`mov ecx, 0`) becomes
  `b1 04` (`mov cl, 4`) on the amd64 build of `15.0.0-250627`.

Nothing else about the image is changed: same base, same entrypoint, same
Android version. The patch is the only difference.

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
| `PATCH_TARGET` | file inside the image to patch |
| `PATCH_OFFSET` / `PATCH_FROM` / `PATCH_TO` | byte offset, expected bytes, replacement bytes |
| `TAGS` | every image tag to publish for this version |

`docker/patch-in-place.sh` does the work in the build: it reads the bytes at
`PATCH_OFFSET`, and

- equal to `PATCH_TO` → already patched, no-op;
- equal to `PATCH_FROM` → writes `PATCH_TO` with `dd` in place (inode, mode and
  SELinux label preserved) and re-reads to verify;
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
cid=$(docker create muhammad95959/redroid:15.0.0-gralloc)
docker cp "$cid:/vendor/lib64/hw/gralloc.gbm.so" /tmp/gralloc.gbm.so
docker rm "$cid"
od -An -tx1 -j 0x57d2 -N2 /tmp/gralloc.gbm.so    # expect: b1 04

docker inspect --format '{{index .Config.Labels "redroid.patch"}}' \
  muhammad95959/redroid:15.0.0-gralloc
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

Useful while iterating; the image build above is the reproducible path. This is a
copy of the script kept in `~/Scripts` — symlink one to the other if you want a
single source of truth.

## Adding Android 16 (or any new version)

1. Copy the version file: `cp docker/versions/redroid-15.env docker/versions/redroid-16.env`.
   `redroid-16.env` already exists as a filled-in starting point.
2. Update `ANDROID_VERSION`, `BASE_REF`, `BASE_DIGEST` (get the per-arch digest from
   `docker buildx imagetools inspect redroid/redroid:16.0.0-250627`), `TAGS`.
3. Re-verify the offset/bytes — the same offset will *not* hold across builds:
   ```bash
   docker create --name probe redroid/redroid:16.0.0-250627
   docker cp probe:/vendor/lib64/hw/gralloc.gbm.so ./gralloc.gbm.so
   docker rm probe
   objdump -d gralloc.gbm.so | less    # locate the bpp divide in gralloc_gbm_bo_create
   ```
   Or just run `scripts/build.sh redroid-16 --load`: a wrong offset fails fast and
   prints the bytes at that location, which is often enough to find the real one.
   If 16 no longer crashes at all, delete the file instead — don't patch blindly.
4. Only once it builds and boots: add `"redroid-16"` to `DEFAULT_VERSIONS` in
   `.github/workflows/build.yml`.
5. `scripts/build.sh redroid-16`, boot it, confirm no SIGFPE under `logcat`, push.

## Caveats

- **Architecture.** `0x57d2` is from the amd64 build. Publishing one tag for both
  amd64 and arm64 would ship the wrong thing on arm64. For arm64, add a separate
  `redroid-15-arm64.env` with its own verified offset, `PLATFORMS=linux/arm64`
  and `-arm64` tags, then join the two into a manifest list if you want one tag.
- **Offset drift.** Any upstream rebuild can move the bytes. The digest pin plus
  the failing build guard against silently unpatched output.
- **Weekly CI run** rebuilds against the pinned base to catch drift and report it
  as a failed run; it does not bump anything automatically.
- **Provenance.** These are republished AOSP/redroid images, not independent
  builds. The `redroid.patch` and `org.opencontainers.image.source` labels record
  what was changed and where. Add a `LICENSE` before making the repo public if
  you care about that.
