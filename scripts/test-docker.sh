#!/usr/bin/env bash
# Docker image acceptance tests. Needs docker with compose and buildx.
#
#   scripts/test-docker.sh            run every test
#   scripts/test-docker.sh size       run tests whose name contains "size"
#
# Builds the image from the working tree, so it also serves as the check for
# "rebuild Docker image and verify scan works". Uses its own compose project,
# volumes and port (TEST_PORT, default 38081), so it does not touch a running
# Tempo install.
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
IMG="${IMG:-tempo-test:new}"
OLD_IMG="${OLD_IMG:-tempo-test:old}"
OLD_REF="${OLD_REF:-72b9958}"   # last commit with the single-stage root image
TEST_PORT="${TEST_PORT:-38081}"
PROJECT="tempotest$$"
WORK="$(mktemp -d)"
FILTER="${1:-}"
FAILED=0
PASSED=0

cleanup() {
  docker compose -p "$PROJECT" down -v --remove-orphans >/dev/null 2>&1
  docker rm -f "${PROJECT}-old" "${PROJECT}-run" >/dev/null 2>&1
  docker volume rm -f "${PROJECT}_tempo-data" "${PROJECT}-rootvol" "${PROJECT}-music" >/dev/null 2>&1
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
  docker build -q -f "$ROOT/backend/Dockerfile" -t "$IMG" "$ROOT" >/dev/null
}

build_old() {
  docker image inspect "$OLD_IMG" >/dev/null 2>&1 && return 0
  local src="$WORK/old-src"
  mkdir -p "$src"
  git -C "$ROOT" archive "$OLD_REF:backend" | tar -x -C "$src"
  docker build -q -t "$OLD_IMG" "$src" >/dev/null
}

# ---- tests ---------------------------------------------------------------

t_build() { build_new; }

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
  # command -v exits non-zero when nothing is found
  if docker run --rm --entrypoint sh "$IMG" -c 'command -v go gcc cc g++ make' >/dev/null 2>&1; then
    return 1
  fi
  docker run --rm --entrypoint sh "$IMG" -c '[ ! -e /usr/local/go ] && [ ! -e /go ]'
}

t_taglib_ffmpeg_present() {
  docker run --rm --entrypoint ffmpeg "$IMG" -version >/dev/null &&
    docker run --rm --entrypoint ffprobe "$IMG" -version >/dev/null &&
    docker run --rm --entrypoint sh "$IMG" -c 'ls /usr/lib/libtag_c.so* >/dev/null'
}

t_base_images_pinned() {
  local df="$ROOT/backend/Dockerfile" bad
  [ -f "$df" ] || return 1
  bad="$(grep -E '^FROM ' "$df" | grep -v -E '@sha256:[0-9a-f]{64}' | grep -v -E '^FROM scratch' || true)"
  [ -z "$bad" ] || { echo "unpinned: $bad"; return 1; }
  grep -q -E '^FROM .*go.*1\.26\.4' "$df" || { echo "builder is not pinned to go.mod's Go version"; return 1; }
}

t_healthcheck_declared() {
  local hc
  hc="$(docker image inspect "$IMG" --format '{{json .Config.Healthcheck}}')"
  echo "$hc"
  [ "$hc" != null ] && [ -n "$hc" ] && ! echo "$hc" | grep -q curl
}

t_dockerignore() {
  [ -f "$ROOT/.dockerignore" ] || return 1
  local ctx="$WORK/ctx"
  mkdir -p "$ctx"
  printf 'FROM scratch\nCOPY . /\n' | docker build -q -f - --output "type=local,dest=$ctx" "$ROOT" >/dev/null || return 1
  [ -d "$ctx/backend/cmd" ] || { echo "backend missing from context"; return 1; }
  [ ! -e "$ctx/frontend" ] && [ ! -e "$ctx/.git" ] && [ ! -e "$ctx/.github" ] && [ ! -e "$ctx/README.md" ]
}

t_compose_no_personal_paths() {
  [ -f "$ROOT/docker-compose.yml" ] && [ -f "$ROOT/.env.example" ] || return 1
  ! grep -n -E '/mnt/|/Users/|/home/' "$ROOT/docker-compose.yml" "$ROOT/.env.example"
}

t_env_example() {
  [ -f "$ROOT/.env.example" ] && grep -q '^TEMPO_MUSIC_DIR=' "$ROOT/.env.example" &&
    ! git -C "$ROOT" check-ignore -q .env.example
}

t_compose_requires_music_dir() {
  # without TEMPO_MUSIC_DIR compose must refuse, not silently mount something else
  ! (cd "$ROOT" && env -u TEMPO_MUSIC_DIR docker compose --env-file /dev/null config >/dev/null 2>&1)
}

t_compose_maps_music_dir() {
  local out
  out="$(cd "$ROOT" && TEMPO_MUSIC_DIR=/srv/my-music docker compose --env-file /dev/null config)"
  echo "$out" | grep -q '/srv/my-music' && echo "$out" | grep -q 'read_only: true'
}

# helper: bring the compose stack up on the fixture
compose_up() {
  (cd "$ROOT" && TEMPO_MUSIC_DIR="$1" TEMPO_PORT="$TEST_PORT" \
    docker compose -p "$PROJECT" up -d --build) >/dev/null 2>&1
}

t_compose_scan_and_stream() {
  local music="$WORK/music"
  fixture || return 1
  compose_up "$music" || { echo "compose up failed"; return 1; }
  wait_for "http://127.0.0.1:$TEST_PORT/playlists" || { echo "server did not start"; return 1; }
  local i n=0
  for i in $(seq 1 60); do
    n="$(curl -s "http://127.0.0.1:$TEST_PORT/tracks" | grep -o '"id"' | wc -l | tr -d ' ')"
    [ "$n" = 3 ] && break
    sleep 0.5
  done
  echo "tracks=$n"
  [ "$n" = 3 ] || return 1
  # duration comes from taglib or ffprobe, must be non-zero
  curl -s "http://127.0.0.1:$TEST_PORT/tracks" | grep -q -E '"duration": ?[1-9]' || { echo "no durations"; return 1; }
  # Range request on a stream
  local id headers len
  id="$(curl -s "http://127.0.0.1:$TEST_PORT/tracks" | grep -o '"id": *[0-9]*' | head -1 | grep -o '[0-9]*$')"
  headers="$(curl -s -D - -o "$WORK/range.bin" -H 'Range: bytes=0-99' "http://127.0.0.1:$TEST_PORT/tracks/$id/stream")"
  echo "$headers" | head -1
  echo "$headers" | head -1 | grep -q 206 || return 1
  len="$(wc -c < "$WORK/range.bin" | tr -d ' ')"
  [ "$len" = 100 ]
}

t_compose_runs_nonroot_and_healthy() {
  local cid i status
  cid="$(cd "$ROOT" && docker compose -p "$PROJECT" ps -q tempo)"
  [ -n "$cid" ] || { echo "tempo container not running (run the scan test first)"; return 1; }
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
  docker rm -f "${PROJECT}-run" >/dev/null 2>&1
  docker run -d --name "${PROJECT}-run" -p "$((TEST_PORT + 1)):8081" -v "${PROJECT}-music:/music:ro" "$IMG" >/dev/null || return 1
  wait_for "http://127.0.0.1:$((TEST_PORT + 1))/playlists" || return 1
  local i n=0
  for i in $(seq 1 60); do
    n="$(curl -s "http://127.0.0.1:$((TEST_PORT + 1))/tracks" | grep -o '"id"' | wc -l | tr -d ' ')"
    [ "$n" = 3 ] && break
    sleep 0.5
  done
  docker rm -f "${PROJECT}-run" >/dev/null 2>&1
  [ "$n" = 3 ]
}

t_upgrade_from_root_volume() {
  build_old || { echo "old image build failed"; return 1; }
  local music="$WORK/music-up" vol="${PROJECT}_tempo-data" i n=0 code
  make_fixture "$music" || return 1
  docker compose -p "$PROJECT" down -v >/dev/null 2>&1   # drop the volume earlier tests filled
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
  docker stop "${PROJECT}-old" >/dev/null && docker rm "${PROJECT}-old" >/dev/null
  [ "$(docker run --rm -v "$vol:/data" --entrypoint stat "$OLD_IMG" -c %u /data/tempo.db)" = 0 ] ||
    { echo "old volume is not root owned"; return 1; }
  # 2) new stack on the same volume, pointed at an empty music dir so only old rows can show up
  mkdir -p "$WORK/empty"
  docker compose -p "$PROJECT" down >/dev/null 2>&1
  (cd "$ROOT" && TEMPO_MUSIC_DIR="$WORK/empty" TEMPO_PORT="$TEST_PORT" docker compose -p "$PROJECT" up -d >/dev/null 2>&1) ||
    { echo "compose up failed"; return 1; }
  wait_for "http://127.0.0.1:$TEST_PORT/playlists" || { echo "new image did not start on the old volume"; return 1; }
  n="$(curl -s "http://127.0.0.1:$TEST_PORT/tracks" | grep -o '"id"' | wc -l | tr -d ' ')"
  echo "tracks after upgrade=$n"
  [ "$n" = 3 ] || return 1
  code="$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' -d '{"name":"upgrade-check"}' "http://127.0.0.1:$TEST_PORT/playlists")"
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
run build t_build
run base_images_pinned t_base_images_pinned
run size t_size
run nonroot_user t_nonroot_user
run no_toolchain t_no_toolchain
run taglib_ffmpeg_present t_taglib_ffmpeg_present
run healthcheck_declared t_healthcheck_declared
run dockerignore t_dockerignore
run compose_no_personal_paths t_compose_no_personal_paths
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
