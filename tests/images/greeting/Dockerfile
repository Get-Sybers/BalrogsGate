# syntax=docker/dockerfile:1
# A stand-in image built from the other one. The heredoc is here because an
# earlier hadolint could not read a Dockerfile that has one.
ARG IMAGE_VERSION=v0.3.0
FROM scratch
# hadolint ignore=DL3022
COPY --from=base:local /base.txt /base.txt
COPY <<TEXT /greeting.txt
hello
TEXT
LABEL org.opencontainers.image.title="greeting"
