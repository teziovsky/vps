#!/usr/bin/env bash
# Run the test suite in Docker: tests/run.sh [debian|ubuntu|bash32|all]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

run_image() {
  local name="$1" base="$2"
  docker build -q --build-arg "BASE=$base" -t "vps-test-$name" -f "$ROOT/tests/Dockerfile" "$ROOT/tests" >/dev/null
  docker run --rm -v "$ROOT":/code:ro "vps-test-$name" bats /code/tests
}

run_bash32() {
  docker run --rm -v "$ROOT":/code:ro bash:3.2 bash -c 'bash -n /code/vps && bash -n /code/lib/remote.sh && bash /code/tests/bash32-remote.sh'
}

case "${1:-all}" in
  debian) run_image debian debian:trixie-slim ;;
  ubuntu) run_image ubuntu ubuntu:24.04 ;;
  bash32) run_bash32 ;;
  all) run_image debian debian:trixie-slim; run_image ubuntu ubuntu:24.04; run_bash32 ;;
  *) echo "usage: $0 [debian|ubuntu|bash32|all]" >&2; exit 2 ;;
esac
