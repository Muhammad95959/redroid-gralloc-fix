#!/usr/bin/env bash
# Build (and optionally push) a patched redroid image from a version env file.
#
#   scripts/build.sh redroid-15          # build, load into the local docker
#   scripts/build.sh redroid-15 --push   # build, push every tag in TAGS
#
# BASE_IMAGE in the environment overrides the pinned base (used by the CI smoke
# test against a synthetic image).

set -euo pipefail

repo_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)

version=${1:-}
[ -n "$version" ] || { echo "usage: $0 <version-env> [--push]" >&2; exit 2; }
shift

push=0
for arg in "$@"; do
    case $arg in
        --push) push=1 ;;
        --load) push=0 ;;
        *) echo "unknown flag: $arg" >&2; exit 2 ;;
    esac
done

env_file="$repo_dir/docker/versions/$version.env"
[ -f "$env_file" ] || {
    echo "ERROR: no such version file: $env_file" >&2
    echo "available: $(cd "$repo_dir/docker/versions" && printf '%s ' *.env | sed 's/\.env//g')" >&2
    exit 2
}

# shellcheck source=/dev/null
. "$env_file"

for required in ANDROID_VERSION BASE_IMAGE BASE_REF PLATFORMS PATCHES IMAGE TAGS; do
    [ -n "${!required:-}" ] || { echo "ERROR: $required unset in $env_file" >&2; exit 2; }
done

if [ "$push" -eq 1 ]; then
    case $IMAGE in
        YOUR*)
            echo "ERROR: set IMAGE in $env_file to your registry repo" >&2
            exit 2
            ;;
    esac
fi

# Use sudo for docker if the socket isn't accessible as the current user.
if docker info >/dev/null 2>&1; then
    DOCKER=(docker)
elif sudo -n docker info >/dev/null 2>&1; then
    DOCKER=(sudo docker)
else
    DOCKER=(docker)
fi

# Let a login stored in the user's config be used when docker needs sudo, without
# copying credentials into /root/.docker.
if [ -n "${DOCKER_CONFIG:-}" ] && [ "${DOCKER[0]}" = sudo ]; then
    DOCKER+=(--config "$DOCKER_CONFIG")
fi

tag_args=()
tag_list=""
for tag in $TAGS; do
    tag_args+=(-t "$IMAGE:$tag")
    tag_list+="  $IMAGE:$tag"$'\n'
done

output=(--load)
[ "$push" -eq 1 ] && output=(--push)

echo "version:   $version"
echo "base:      $BASE_IMAGE"
echo "platform:  $PLATFORMS"
for spec in $PATCHES; do
    echo "patch:     $spec"
done
printf 'tags:\n%s' "$tag_list"
echo "output:    ${output[*]}"

"${DOCKER[@]}" buildx build \
    --file "$repo_dir/docker/Dockerfile" \
    --platform "$PLATFORMS" \
    --build-arg "BASE_IMAGE=$BASE_IMAGE" \
    --build-arg "ANDROID_VERSION=$ANDROID_VERSION" \
    --build-arg "BASE_REF=$BASE_REF" \
    --build-arg "PATCHES=$PATCHES" \
    --label "org.opencontainers.image.version=$ANDROID_VERSION" \
    --label "org.opencontainers.image.revision=$(git -C "$repo_dir" rev-parse HEAD 2>/dev/null || echo unknown)" \
    "${tag_args[@]}" \
    "${output[@]}" \
    "$repo_dir/docker"
