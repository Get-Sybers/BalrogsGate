# The stand-in images

BalrogsGate's own CI runs `reusable-container.yml` and
`reusable-image-version.yml` on these two images, so a change to either is run
by the pull request that makes it. `tests/integration/release-image-registry.rb` publishes
them to a registry on the runner itself, with the steps of
`reusable-release-image.yml`. Nothing here reaches GHCR.

| What | Where |
| --- | --- |
| A group of several images, and an image built from another | `docker-bake.hcl` |
| A version of its own for each image | `IMAGE_VERSION` in each `Dockerfile` |
| A heredoc, which hadolint has to be able to read | `greeting/Dockerfile` |
| A test for each image, which the gate runs on what it built | `test.sh` in each folder |
