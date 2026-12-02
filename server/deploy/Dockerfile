#
#  Dockerfile
#  SecretSantaServer
#
#  Created by Abilash S on 02/12/26.
#
# The runtime image only. The server is cross-compiled to a static x86-64 Linux binary on a
# Mac with the Swift Static Linux SDK (scripts/build-image.sh), so nothing is compiled here.
FROM docker.io/library/alpine:3.22

# CA certificates for HTTPS to Apple and Google; nothing else is needed by a static binary.
RUN apk add --no-cache ca-certificates \
    && addgroup -S santa && adduser -S -G santa -H -s /sbin/nologin santa

COPY santa-server /usr/local/bin/santa-server

USER santa
ENV HTTP_HOST=0.0.0.0 HTTP_PORT=8080
EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/santa-server"]
