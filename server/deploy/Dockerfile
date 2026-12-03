#
#  Dockerfile
#  SecretSantaServer
#
#  Created by Abilash S on 02/12/26.
#
# The runtime image only. The server is cross-compiled to static Linux binaries, one per
# architecture, on a Mac with the Swift Static Linux SDK (scripts/build-image.sh), so nothing is
# compiled here. One build makes the image for both; each copies its own binary.
FROM docker.io/library/alpine:3.22
ARG TARGETARCH
# The release, from the git tag (scripts/build-image.sh), and the commit.
ARG VERSION=dev
ARG REVISION=unknown
LABEL org.opencontainers.image.title="santa-server" \
      org.opencontainers.image.version="${VERSION}" \
      org.opencontainers.image.revision="${REVISION}" \
      org.opencontainers.image.source="https://github.com/zeyrie/code-christmas"

# CA certificates for HTTPS to Apple and Google; nothing else is needed by a static binary.
RUN apk add --no-cache ca-certificates \
    && addgroup -S santa && adduser -S -G santa -H -s /sbin/nologin santa

COPY santa-server-${TARGETARCH} /usr/local/bin/santa-server

USER santa
ENV HTTP_HOST=0.0.0.0 HTTP_PORT=8080 SANTA_VERSION=${VERSION} SANTA_REVISION=${REVISION}
EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/santa-server"]
