#!/usr/bin/env bash
# The test of the image that is built from the base: it holds the one file it is made for. It has no program
# to run, so the file is copied out of a container that is never started.
set -euo pipefail
: "${IMAGE:?the reference of the image that is tested}"
container="$(docker create "$IMAGE" none)"
trap 'docker rm "$container" > /dev/null' EXIT
found="$(docker cp "$container:/greeting.txt" - | tar -xO)"
[[ "$found" == "hello" ]] || {
  echo "::error::$IMAGE holds in /greeting.txt: $found"
  exit 1
}
echo "$IMAGE holds what it should."
