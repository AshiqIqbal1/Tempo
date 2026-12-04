#!/usr/bin/env bash
# Docker image acceptance tests. Needs docker with compose and buildx, and jq.
#
#   scripts/test-docker.sh            run every test
#   scripts/test-docker.sh size       run tests whose name contains "size"
#
# Builds the image from the working tree; CONTRIBUTING.md asks for a run on every
# backend or Docker change. Uses its own compose project,
# volumes, image tag (IMG, default unique per run) and host ports (TEST_PORT to
# TEST_PORT+2, default derived from the PID) through a generated compose override
# file, and ignores any .env, so it does not touch a running Tempo install or
# another run of this script.
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
PROJECT="tempotest$$"
IMG="${IMG:-tempo-test:$PROJECT}"
OLD_IMG="${OLD_IMG:-tempo-test:old}"
OLD_REF="${OLD_REF:-72b9958}"   # last commit with the single-stage root image
TEST_PORT="${TEST_PORT:-$((20000 + ($$ % 10000) * 3))}"
WORK="$(mktemp -d)"
OVERRIDE="$WORK/compose.test.yml"
FILTER="${1:-}"
FAILED=0
PASSED=0

cat > "$OVERRIDE" <<EOF
services:
  tempo-init:
    image: $IMG
    build:
      labels:
        tempo-test: $PROJECT
  tempo:
    image: $IMG
    build:
      labels:
        tempo-test: $PROJECT
    ports: !override
      - "$TEST_PORT:8081"
EOF

# dc ARGS: docker compose on the test stack
dc() {
  env -u TEMPO_UID -u TEMPO_GID TEMPO_MUSIC_DIR="${TEMPO_MUSIC_DIR:-$WORK}" \
    docker compose -p "$PROJECT" --env-file /dev/null -f "$ROOT/docker-compose.yml" -f "$OVERRIDE" "$@"
}

cleanup() {
  dc down -v --remove-orphans >/dev/null 2>&1
  docker rm -f -v "${PROJECT}-old" "${PROJECT}-run" >/dev/null 2>&1
  docker volume rm -f "${PROJECT}_tempo-data" "${PROJECT}-rootvol" "${PROJECT}-music" >/dev/null 2>&1
  [ "$IMG" = "tempo-test:$PROJECT" ] && docker image rm "$IMG" >/dev/null 2>&1
  docker image prune -f --filter "label=tempo-test=$PROJECT" >/dev/null 2>&1
  rm -rf "$WORK"
}
trap cleanup EXIT

pass() { PASSED=$((PASSED + 1)); echo "PASS  $1"; }
fail() { FAILED=$((FAILED + 1)); echo "FAIL  $1: $2"; }

# run NAME FUNCTION: runs FUNCTION in a subshell; a non-zero return is a failure
run() {
  local name="$1" fn="$2" out
  if [ -n "$FILTER" ] && [[ "$name" != *"$FILTER"* ]]; then return; fi
  if out="$("$fn" 2>&1)"; then pass "$name"; else fail "$name" "$(echo "$out" | tail -5 | tr '\n' ' ')"; fi
}

# wait_for URL: wait until the URL answers 200 (30 s)
wait_for() {
  local i
  for i in $(seq 1 60); do
    [ "$(curl -s -o /dev/null -w '%{http_code}' "$1")" = 200 ] && return 0
    sleep 0.5
  done
  return 1
}

# admin_token URL LOGS_COMMAND...: create the first admin with the setup code the
# server logged (LOGS_COMMAND prints the server log) and print a session token
admin_token() {
  local url="$1" code="" i
  shift
  for i in $(seq 1 40); do
    code="$("$@" 2>&1 | grep -o 'Setup code: [0-9A-Z-]*' | tail -1 | cut -d' ' -f3)"
    [ -n "$code" ] && break
    sleep 0.5
  done
  [ -n "$code" ] || { echo "no setup code in the server log" >&2; return 1; }
  curl -s -X POST -H 'Content-Type: application/json' \
    -d "{\"code\":\"$code\",\"username\":\"owner\",\"password\":\"correct horse battery\"}" "$url/setup" |
    jq -er .token
}

# ffmpeg is in the image, so use it to make a small tagged fixture library
make_fixture() {
  local dir="$1" n
  mkdir -p "$dir/Artist One/Album A" "$dir/Artist Two/Album B"
  for n in 1 2 3; do
    local sub="Artist One/Album A"
    [ "$n" = 3 ] && sub="Artist Two/Album B"
    docker run --rm --user "$(id -u):$(id -g)" -v "$dir:/out" --entrypoint ffmpeg "$IMG" \
      -loglevel error -f lavfi -i "sine=frequency=$((300 + n * 100)):duration=3" \
      -metadata title="Song $n" -metadata artist="${sub%%/*}" -metadata album="${sub##*/}" \
      -b:a 64k "/out/$sub/song$n.mp3" || return 1
  done
}

fixture() {
  [ -d "$WORK/music/Artist One" ] || make_fixture "$WORK/music"
}

build_new() {
  docker build -q --label "tempo-test=$PROJECT" -t "$IMG" "$ROOT/backend" >/dev/null
}

build_old() {
  docker image inspect "$OLD_IMG" >/dev/null 2>&1 && return 0
  local src="$WORK/old-src"
  mkdir -p "$src"
  git -C "$ROOT" archive "$OLD_REF:backend" | tar -x -C "$src"
  docker build -q -t "$OLD_IMG" "$src" >/dev/null
}

# ---- tests ---------------------------------------------------------------

t_size() {
  local bytes
  bytes="$(docker image inspect "$IMG" --format '{{.Size}}')"
  echo "image size: $((bytes / 1000000)) MB"
  [ "$bytes" -le 150000000 ]
}

t_nonroot_user() {
  local cfg uid
  cfg="$(docker image inspect "$IMG" --format '{{.Config.User}}')"
  [ -n "$cfg" ] && [ "$cfg" != root ] && [ "$cfg" != 0 ] || { echo "Config.User=$cfg"; return 1; }
  uid="$(docker run --rm --entrypoint id "$IMG" -u)"
  echo "uid=$uid"
  [ "$uid" -ne 0 ]
}

t_no_toolchain() {
  docker run --rm --entrypoint sh "$IMG" -c '
    for c in go gcc cc g++ make; do
      command -v "$c" && exit 1
    done
    [ ! -e /usr/local/go ] && [ ! -e /go ]'
}

t_taglib_ffmpeg_present() {
  docker run --rm --entrypoint ffmpeg "$IMG" -version >/dev/null &&
    docker run --rm --entrypoint ffprobe "$IMG" -version >/dev/null &&
    docker run --rm --entrypoint sh "$IMG" -c 'ls /usr/lib/libtag_c.so* >/dev/null'
}

t_builder_go_matches_gomod() {
  local want got id
  want="go$(awk '$1 == "go" { print $2; exit }' "$ROOT/backend/go.mod")"
  id="$(docker build -q --label "tempo-test=$PROJECT" --target build "$ROOT/backend")" || return 1
  got="$(docker run --rm "$id" go env GOVERSION)" || return 1
  echo "go.mod: $want, builder: $got"
  [ "$got" = "$want" ]
}

t_healthcheck_declared() {
  local hc
  hc="$(docker image inspect "$IMG" --format '{{json .Config.Healthcheck}}')"
  echo "$hc"
  [ "$hc" != null ] && [ -n "$hc" ] && ! echo "$hc" | grep -q curl
}

t_dockerignore() {
  # the backend/ context, plus a local database and a test file, as docker build sees it
  local src="$WORK/ctx-src" ctx="$WORK/ctx" leaked
  mkdir -p "$src" "$ctx"
  cp -R "$ROOT/backend/." "$src/" || return 1
  touch "$src/tempo.db" "$src/tempo.db-wal" "$src/cmd/server/extra_test.go" || return 1
  printf 'FROM scratch\nCOPY . /\n' | docker build -q -f - --output "type=local,dest=$ctx" "$src" >/dev/null || return 1
  [ -f "$ctx/go.mod" ] && [ -f "$ctx/go.sum" ] && [ -d "$ctx/cmd/server" ] && [ -d "$ctx/internal" ] ||
    { echo "sources missing from context"; return 1; }
  leaked="$(cd "$ctx" && find . -name '*_test.go' -o -name 'tempo.db*' -o -name Dockerfile)"
  echo "leaked: ${leaked:-none}"
  [ -z "$leaked" ]
}

t_env_example() {
  # compose accepts .env.example as is, and it ships a placeholder rather than a real path
  local src
  ! git -C "$ROOT" check-ignore -q .env.example || { echo ".env.example is git-ignored"; return 1; }
  src="$(cd "$ROOT" && env -u TEMPO_MUSIC_DIR -u TEMPO_UID -u TEMPO_GID \
    docker compose --env-file .env.example config --format json |
    jq -r '.services.tempo.volumes[] | select(.target == "/music") | .source')"
  echo "music source: $src"
  [ "$src" = /path/to/your/music ]
}

t_compose_requires_music_dir() {
  # without TEMPO_MUSIC_DIR compose must refuse, not silently mount something else
  ! (cd "$ROOT" && env -u TEMPO_MUSIC_DIR docker compose --env-file /dev/null config >/dev/null 2>&1)
}

t_compose_maps_music_dir() {
  # the only host path the stack mounts is TEMPO_MUSIC_DIR, read-only at /music
  local binds
  binds="$(cd "$ROOT" && env -u TEMPO_UID -u TEMPO_GID TEMPO_MUSIC_DIR=/srv/my-music \
    docker compose --env-file /dev/null config --format json |
    jq -c '[.services[].volumes[]? | select(.type == "bind") | {source, target, read_only}]')"
  echo "binds: $binds"
  [ "$binds" = '[{"source":"/srv/my-music","target":"/music","read_only":true}]' ]
}

# helper: build the working tree and bring the test stack up on a music dir
compose_up() {
  TEMPO_MUSIC_DIR="$1" dc up -d --build >/dev/null 2>&1
}

t_compose_scan_and_stream() {
  local music="$WORK/music"
  fixture || return 1
  compose_up "$music" || { echo "compose up failed"; return 1; }
  wait_for "http://127.0.0.1:$TEST_PORT/health" || { echo "server did not start"; return 1; }
  local base="http://127.0.0.1:$TEST_PORT" token
  # the library is closed until someone signs in; /health is the only open route
  [ "$(curl -s -o /dev/null -w '%{http_code}' "$base/tracks")" = 401 ] || { echo "/tracks is open without a token"; return 1; }
  token="$(admin_token "$base" dc logs --no-color tempo)" || return 1
  local auth=(-H "Authorization: Bearer $token")
  [ "$(curl -s -o /dev/null -w '%{http_code}' -H 'Authorization: Bearer wrong' "$base/tracks")" = 401 ] || { echo "a wrong token was accepted"; return 1; }
  local i n=0
  for i in $(seq 1 60); do
    n="$(curl -s "${auth[@]}" "$base/tracks" | grep -o '"id"' | wc -l | tr -d ' ')"
    [ "$n" = 3 ] && break
    sleep 0.5
  done
  echo "tracks=$n"
  [ "$n" = 3 ] || return 1
  # duration comes from taglib or ffprobe, must be non-zero
  curl -s "${auth[@]}" "$base/tracks" | grep -q -E '"duration": ?[1-9]' || { echo "no durations"; return 1; }
  # Range request on a stream
  local id headers len
  id="$(curl -s "${auth[@]}" "$base/tracks" | grep -o '"id": *[0-9]*' | head -1 | grep -o '[0-9]*$')"
  [ "$(curl -s -o /dev/null -w '%{http_code}' "$base/tracks/$id/stream")" = 401 ] || { echo "stream is open without a token"; return 1; }
  headers="$(curl -s -D - -o "$WORK/range.bin" "${auth[@]}" -H 'Range: bytes=0-99' "$base/tracks/$id/stream")"
  echo "$headers" | head -1
  echo "$headers" | head -1 | grep -q 206 || return 1
  len="$(wc -c < "$WORK/range.bin" | tr -d ' ')"
  [ "$len" = 100 ]
}

t_compose_runs_nonroot_and_healthy() {
  local cid i status
  fixture && compose_up "$WORK/music" || { echo "compose up failed"; return 1; }
  cid="$(dc ps -q tempo)"
  [ -n "$cid" ] || { echo "tempo container not running"; return 1; }
  [ "$(docker exec "$cid" id -u)" != 0 ] || return 1
  for i in $(seq 1 40); do
    status="$(docker inspect "$cid" --format '{{.State.Health.Status}}')"
    [ "$status" = healthy ] && return 0
    sleep 2
  done
  echo "health=$status"
  return 1
}

t_readonly_music_any_uid() {
  # music owned by an arbitrary UID, mounted read-only, world-readable
  fixture || return 1
  docker volume create "${PROJECT}-music" >/dev/null
  docker run --rm --user 0 -v "${PROJECT}-music:/m" -v "$WORK/music:/src:ro" --entrypoint sh "$IMG" \
    -c 'cp -r /src/. /m/ && chown -R 4242:4242 /m && find /m -type d -exec chmod 755 {} + && find /m -type f -exec chmod 644 {} +' || return 1
  docker rm -f -v "${PROJECT}-run" >/dev/null 2>&1
  docker run -d --name "${PROJECT}-run" -p "$((TEST_PORT + 1)):8081" -v "${PROJECT}-music:/music:ro" "$IMG" >/dev/null || return 1
  local base="http://127.0.0.1:$((TEST_PORT + 1))" token
  wait_for "$base/health" || return 1
  token="$(admin_token "$base" docker logs "${PROJECT}-run")" || { docker rm -f -v "${PROJECT}-run" >/dev/null 2>&1; return 1; }
  local i n=0
  for i in $(seq 1 60); do
    n="$(curl -s -H "Authorization: Bearer $token" "$base/tracks" | grep -o '"id"' | wc -l | tr -d ' ')"
    [ "$n" = 3 ] && break
    sleep 0.5
  done
  docker rm -f -v "${PROJECT}-run" >/dev/null 2>&1
  [ "$n" = 3 ]
}

t_upgrade_from_root_volume() {
  build_old || { echo "old image build failed"; return 1; }
  local music="$WORK/music-up" vol="${PROJECT}_tempo-data" i n=0 code
  make_fixture "$music" || return 1
  dc down -v >/dev/null 2>&1   # drop the volume earlier tests filled
  docker volume create "$vol" >/dev/null
  # 1) scan with the old root-running image on the volume compose will use
  docker run -d --name "${PROJECT}-old" -p "$((TEST_PORT + 2)):8081" -v "$music:/music:ro" -v "$vol:/data" \
    -e MUSIC_DIR=/music -e DB_PATH=/data/tempo.db "$OLD_IMG" >/dev/null || return 1
  wait_for "http://127.0.0.1:$((TEST_PORT + 2))/playlists" || return 1
  for i in $(seq 1 60); do
    n="$(curl -s "http://127.0.0.1:$((TEST_PORT + 2))/tracks" | grep -o '"id"' | wc -l | tr -d ' ')"
    [ "$n" = 3 ] && break
    sleep 0.5
  done
  [ "$n" = 3 ] || { echo "old image scanned $n tracks"; return 1; }
  # a playlist made before accounts existed, to find again after the upgrade
  curl -s -o /dev/null -X POST -H 'Content-Type: application/json' -d '{"name":"legacy-list"}' "http://127.0.0.1:$((TEST_PORT + 2))/playlists" || return 1
  docker stop "${PROJECT}-old" >/dev/null && docker rm "${PROJECT}-old" >/dev/null
  [ "$(docker run --rm -v "$vol:/data" --entrypoint stat "$OLD_IMG" -c %u /data/tempo.db)" = 0 ] ||
    { echo "old volume is not root owned"; return 1; }
  # 2) new stack on the same volume, pointed at an empty music dir so only old rows can show up
  mkdir -p "$WORK/empty"
  dc down >/dev/null 2>&1
  compose_up "$WORK/empty" || { echo "compose up failed"; return 1; }
  wait_for "http://127.0.0.1:$TEST_PORT/health" || { echo "new image did not start on the old volume"; return 1; }
  local base="http://127.0.0.1:$TEST_PORT" token
  token="$(admin_token "$base" dc logs --no-color tempo)" || return 1
  n="$(curl -s -H "Authorization: Bearer $token" "$base/tracks" | grep -o '"id"' | wc -l | tr -d ' ')"
  echo "tracks after upgrade=$n"
  [ "$n" = 3 ] || return 1
  curl -s -H "Authorization: Bearer $token" "$base/playlists" | grep -q '"legacy-list"' || { echo "the old playlist is gone after the upgrade"; return 1; }
  code="$(curl -s -o /dev/null -w '%{http_code}' -X POST -H "Authorization: Bearer $token" -H 'Content-Type: application/json' -d '{"name":"upgrade-check"}' "$base/playlists")"
  echo "POST /playlists -> $code"
  [ "$code" = 200 ] || [ "$code" = 201 ] || return 1
  [ "$(docker run --rm -v "$vol:/data" --entrypoint stat "$IMG" -c %u /data/tempo.db)" = 10001 ]
}

t_upgrade_needs_init_step() {
  # documents why the init step exists: the new image alone cannot write a root-owned volume
  local vol="${PROJECT}-rootvol" out
  docker volume create "$vol" >/dev/null
  docker run --rm --user 0 -v "$vol:/data" --entrypoint sh "$IMG" -c 'touch /data/tempo.db && chown 0:0 /data /data/tempo.db' || return 1
  out="$(docker run --rm -v "$vol:/data" --entrypoint sh "$IMG" -c 'echo x >> /data/tempo.db' 2>&1 || true)"
  docker volume rm -f "$vol" >/dev/null 2>&1
  echo "$out"
  echo "$out" | grep -qi 'denied'
}

# ---- run -----------------------------------------------------------------

cd "$ROOT" || exit 1
if build_new; then pass build; else fail build "image build failed"; exit 1; fi
run builder_go_matches_gomod t_builder_go_matches_gomod
run size t_size
run nonroot_user t_nonroot_user
run no_toolchain t_no_toolchain
run taglib_ffmpeg_present t_taglib_ffmpeg_present
run healthcheck_declared t_healthcheck_declared
run dockerignore t_dockerignore
run env_example t_env_example
run compose_requires_music_dir t_compose_requires_music_dir
run compose_maps_music_dir t_compose_maps_music_dir
run compose_scan_and_stream t_compose_scan_and_stream
run compose_runs_nonroot_and_healthy t_compose_runs_nonroot_and_healthy
run readonly_music_any_uid t_readonly_music_any_uid
run upgrade_from_root_volume t_upgrade_from_root_volume
run upgrade_needs_init_step t_upgrade_needs_init_step

echo "passed=$PASSED failed=$FAILED"
[ "$FAILED" -eq 0 ]
