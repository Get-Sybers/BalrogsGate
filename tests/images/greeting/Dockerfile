# syntax=docker/dockerfile:1
# A stand-in image built from the other one. The heredoc is here because an
# earlier hadolint could not read a Dockerfile that has one.
ARG IMAGE_VERSION=v0.2.0
FROM base:local
COPY <<TEXT /greeting.txt
hello
TEXT
LABEL org.opencontainers.image.title="greeting"
LABEL changed="yes"
