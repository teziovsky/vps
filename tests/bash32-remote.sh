#!/usr/bin/env bash
# Runs under bash 3.2 (no bats): exercises the real `vps -H all status` pre-dispatch path.
set -u
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/cfg/vps"
cat >"$T/bin/ssh" <<'SSH'
#!/bin/sh
cat >/dev/null
for a in "$@"; do printf '%s\n' "$a" >>"$SSH_LOG"; done
echo -- >>"$SSH_LOG"
for a in "$@"; do h="$a"; done
case "$1" in -t) h="$3" ;; *) h="$2" ;; esac
case "$h" in h1) exit 0 ;; h2) exit 4 ;; *) exit 1 ;; esac
SSH
chmod +x "$T/bin/ssh"
printf '# servers\nh1\n\nh2\nh3\n' >"$T/cfg/vps/remotes"
export SSH_LOG="$T/ssh.log" XDG_CONFIG_HOME="$T/cfg" PATH="$T/bin:$PATH"

fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$3', got '$2'"; fail=1; fi; }

out="$(bash /code/vps -H all status 2>&1)"; rc=$?
check "max exit status" "$rc" 4
check "three hosts contacted" "$(grep -c '^~/.local/bin/vps status$' "$SSH_LOG")" 3
check "h1 header" "$(printf '%s\n' "$out" | grep -c '^==> h1$')" 1
check "h3 header (continues after failure)" "$(printf '%s\n' "$out" | grep -c '^==> h3$')" 1
check "no -t without tty" "$(grep -c '^-t$' "$SSH_LOG")" 0

: >"$SSH_LOG"
bash /code/vps -H h1 apply "a b" >/dev/null 2>&1
check "quoted arg" "$(grep -c '^~/.local/bin/vps apply a\\ b$' "$SSH_LOG")" 1

bash /code/vps -H h1 >/dev/null 2>&1; check "missing command exits 2" "$?" 2
rm "$T/cfg/vps/remotes"
bash /code/vps -H all status >/dev/null 2>&1; check "missing remotes file exits 2" "$?" 2

: >"$SSH_LOG"
bash /code/vps -H "h1, h1," status >/dev/null 2>&1
check "trailing comma and spaces, both hosts run" "$(grep -c '^~/.local/bin/vps status$' "$SSH_LOG")" 2
bash /code/vps -H -oProxyCommand=x status >/dev/null 2>&1; check "dash alias exits 2" "$?" 2
bash /code/vps -H "" status >/dev/null 2>&1; check "empty list exits 2" "$?" 2

out="$(bash /code/vps 2>&1)"; check "bare vps exits 0" "$?" 0
check "bare vps shows workstation usage" "$(printf '%s\n' "$out" | grep -c 'vps -H <host> help')" 1
out="$(bash /code/vps help 2>/dev/null)"; check "vps help exits 0" "$?" 0
check "vps help mentions -H and push" "$(printf '%s\n' "$out" | grep -cE '^  vps (-H|push)')" 2
out="$(bash /code/vps status 2>&1 >/dev/null)"; check "server command exits 2" "$?" 2
check "server command prints usage on stderr" "$(printf '%s\n' "$out" | grep -c 'Other commands run on the servers')" 1

exit "$fail"
