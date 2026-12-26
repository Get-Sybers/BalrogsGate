#!/usr/bin/env bash
# The test of the base image: it holds the one file it is made for. It has no program
# to run, so the file is copied out of a container that is never started.
set -euo pipefail
: "${IMAGE:?the reference of the image that is tested}"
container="$(docker create "$IMAGE" none)"
trap 'docker rm "$container" > /dev/null' EXIT
found="$(docker cp "$container:/base.txt" - | tar -xO)"
[[ "$found" == "the base image" ]] || {
  echo "::error::$IMAGE holds in /base.txt: $found"
  exit 1
}
echo "$IMAGE holds what it should."
