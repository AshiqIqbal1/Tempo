# Build context is the repository root (see docker-compose.yml):
#   docker build -f backend/Dockerfile -t tempo .
#
# Base images are pinned by digest. To update, resolve the new digest for the tag
# (docker buildx imagetools inspect golang:<tag>) and replace it below. The Go
# version must match the "go" line in backend/go.mod.

FROM golang:1.26.4-alpine3.22@sha256:727cfc3c40be55cd1bc9a4a059406b28a059857e3be752aa9d09531e12c20c56 AS build
# Never fetch a different toolchain than the pinned image provides
ENV GOTOOLCHAIN=local CGO_ENABLED=1
RUN apk add --no-cache gcc musl-dev taglib-dev zlib-dev
WORKDIR /src
COPY backend/go.mod backend/go.sum ./
RUN go mod download
COPY backend/ ./
RUN go build -trimpath -ldflags="-s -w" -o /out/tempo ./cmd/server

FROM alpine:3.22@sha256:49340b346798875b5592e5d420241f2f9cfba5f47e62ebb1446a1b34734e898f
# taglib reads tags, ffmpeg (ffprobe) reads durations and is kept for planned transcoding
RUN apk add --no-cache taglib ffmpeg ca-certificates \
    && adduser -D -H -u 10001 tempo \
    && mkdir /data /music \
    && chown tempo:tempo /data
COPY --from=build /out/tempo /usr/local/bin/tempo

ENV MUSIC_DIR=/music DB_PATH=/data/tempo.db
USER 10001:10001
VOLUME /data
EXPOSE 8081

# busybox wget, so no curl is needed. /playlists is a cheap existing endpoint;
# switch to /health once the server has one.
HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
    CMD wget -q -O /dev/null http://127.0.0.1:8081/playlists || exit 1

ENTRYPOINT ["tempo"]
