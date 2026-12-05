#!/usr/bin/env bash
# Workstation side: `vps -H <hosts> <cmd>` and `vps push`. Runs on macOS /bin/bash 3.2:
# no associative arrays, mapfile, ${var,,} or readlink -f. Run it; never source common.sh here.
set -euo pipefail

VPS_ROOT="${VPS_ROOT:?VPS_ROOT must be set}"
REMOTE_STATE_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/vps"   # same default as lib/common.sh

rdie() { echo "vps: $*" >&2; exit "${RDIE_CODE:-1}"; }

# remote_cmd <args...>: one string for the remote shell. ~ stays unquoted so the remote shell expands it.
remote_cmd() {
  # shellcheck disable=SC2088  # the remote shell must expand the tilde
  local out='~/.local/bin/vps' a
  for a in "$@"; do out="$out $(printf '%q' "$a")"; done
  printf '%s\n' "$out"
}

# remote_hosts <all|a,b>: one alias per line. Exit 2 on no hosts or an alias starting with "-".
remote_hosts() {
  local spec="$1" f="$REMOTE_STATE_DIR/remotes" n=0 line out=""
  local list
  if [ "$spec" = all ]; then
    if [ -f "$f" ]; then list="$(cat "$f")"; else list=""; fi
    list="$(printf '%s\n' "$list" | sed 's/#.*//')"
  else
    list="$(printf '%s\n' "$spec" | tr ',' '\n')"
  fi
  while IFS= read -r line || [ -n "$line" ]; do
    line="$(printf '%s' "$line" | tr -d '[:space:]')"
    if [ -z "$line" ]; then continue; fi
    case "$line" in -*) echo "vps: invalid host '$line' (must not start with -)" >&2; exit 2 ;; esac
    out="$out$line
"
    n=$((n + 1))
  done <<EOF3
$list
EOF3
  if [ "$n" -eq 0 ]; then
    if [ "$spec" = all ]; then echo "vps: no remotes: list ssh aliases in $f (one per line)" >&2
    else echo "vps: no hosts in '$spec'" >&2; fi
    exit 2
  fi
  printf '%s' "$out"
}

# remote_run <all|a,b> <cmd> [args...]: sequential ssh; max exit status. Hosts are read on fd 3 so
# ssh keeps the terminal as stdin.
remote_run() {
  local spec="$1"; shift
  local hosts h rc max=0 cmd tty=""
  hosts="$(remote_hosts "$spec")" || exit $?
  cmd="$(remote_cmd "$@")"
  [ -t 1 ] && tty="-t"
  while IFS= read -r -u 3 h; do
    echo "==> $h"
    # shellcheck disable=SC2086  # $tty is empty or a single flag
    ssh $tty -- "$h" "$cmd" && rc=0 || rc=$?
    [ "$rc" -gt "$max" ] && max=$rc
  done 3<<EOF2
$hosts
EOF2
  return "$max"
}

# repo_check <dir> <label>: fetch; exit 1 when dirty, without upstream, or behind it.
repo_check() {
  local dir="$1" label="$2" behind
  git -C "$dir" fetch -q || { echo "vps: $label: git fetch failed" >&2; exit 1; }
  [ -z "$(git -C "$dir" status --porcelain)" ] || { echo "vps: $label has uncommitted changes; commit first" >&2; exit 1; }
  git -C "$dir" rev-parse --abbrev-ref '@{u}' >/dev/null 2>&1 || { echo "vps: $label has no upstream branch" >&2; exit 1; }
  behind="$(git -C "$dir" rev-list --count 'HEAD..@{u}')"
  [ "$behind" -eq 0 ] || { echo "vps: $label is behind its upstream by $behind commit(s); pull first" >&2; exit 1; }
}
repo_ahead() { [ "$(git -C "$1" rev-list --count '@{u}..HEAD')" -gt 0 ]; }

cmd_push() {
  local notest=0 a hosts="$REMOTE_STATE_DIR/hosts" push_hosts=0
  for a in "$@"; do
    case "$a" in
      --no-test) notest=1 ;;
      *) echo "vps: push: unknown option $a" >&2; exit 2 ;;
    esac
  done
  repo_check "$VPS_ROOT" "vps repo"
  if [ -d "$hosts/.git" ] || git -C "$hosts" rev-parse --git-dir >/dev/null 2>&1; then
    repo_check "$hosts" "hosts repo"; push_hosts=1
  fi
  if [ "$notest" -eq 0 ] && command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
    echo "==> tests"
    "$VPS_ROOT/tests/run.sh" all || { echo "vps: tests failed; not pushing" >&2; exit 1; }
  fi
  if repo_ahead "$VPS_ROOT"; then
    git -C "$VPS_ROOT" push || exit 1
  else
    echo "vps repo: nothing to push"
  fi
  if [ "$push_hosts" -eq 1 ] && repo_ahead "$hosts"; then
    git -C "$hosts" push || exit 1
  fi
  remote_run all pull
  exit $?
}

main() {
  case "${1:-}" in
    -H)
      [ "$#" -ge 2 ] || { echo "vps: -H needs a host list (alias[,alias...] or all)" >&2; exit 2; }
      [ "$#" -ge 3 ] || { echo "vps: -H $2: missing command" >&2; exit 2; }
      local spec="$2"; shift 2
      remote_run "$spec" "$@"
      exit $?
      ;;
    push) shift; cmd_push "$@" ;;
    *) echo "vps: remote.sh: bad invocation" >&2; exit 2 ;;
  esac
}

# Allow tests to source the helpers without running main.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then main "$@"; fi
