#!/usr/bin/env bats

setup() {
  load helpers
  vps_test_env
  export VPS_REBOOT_FILE="$BATS_TEST_TMPDIR/reboot-required"
  export APT_LOG="$BATS_TEST_TMPDIR/apt.log"
  : >"$APT_LOG"
  stub sbin sshd 0 "$(printf 'passwordauthentication no\npermitrootlogin no')"
  stub sbin ufw 0 "Status: active"
  stub bin timedatectl 0 yes
  stub bin df 0 "Use%
 42%"
  stub bin ss 0
  stub bin hostname 0 testhost
  mkdir -p "$HOME/.local/bin"
  sc_ok
  stub bin apt-get 0
}

sc_ok() {
  stub_script bin systemctl <<'SC'
case "$*" in
  *"-p Result"*) echo success ;;
  *"-p LastTriggerUSec"*) date -d '-1 hour' '+%a %Y-%m-%d %H:%M:%S %Z' ;;
esac
exit 0
SC
}

audit_json() { run /code/vps audit --json; }
status_of() { jq -r --arg id "$1" '.results[] | select(.id==$id).status' <<<"$output"; }

@test "security update detected from full-upgrade simulation" {
  stub_script bin apt-get <<'EOF2'
echo "$*" >>"$APT_LOG"
if [[ "$*" == *"-s full-upgrade"* ]]; then
  echo "Inst openssl [3.0.1] (3.0.2 Ubuntu:24.04/noble-security [amd64])"
fi
exit 0
EOF2
  audit_json
  [ "$(status_of updates.security)" = fail ]
}

@test "debian security origin is recognised" {
  stub_script bin apt-get <<'EOF2'
[[ "$*" == *"-s full-upgrade"* ]] && echo "Inst libc6 [1] (2 Debian-Security:12/stable-security [amd64])"
exit 0
EOF2
  audit_json
  [ "$(status_of updates.security)" = fail ]
}

@test "plain update is only a warning" {
  stub_script bin apt-get <<'EOF2'
[[ "$*" == *"-s full-upgrade"* ]] && echo "Inst vim [1] (2 Ubuntu:24.04/noble-updates [amd64])"
exit 0
EOF2
  audit_json
  [ "$(status_of updates.security)" = pass ]
  [ "$(status_of updates.pending)" = warn ]
}

@test "apt.daily fails on failed unit" {
  stub_script bin systemctl <<'SC'
case "$*" in
  *"-p Result"*apt-daily.service*) echo exit-code ;;
  *"-p Result"*) echo success ;;
  *"-p LastTriggerUSec"*) date -d '-1 hour' '+%a %Y-%m-%d %H:%M:%S %Z' ;;
esac
exit 0
SC
  audit_json
  [ "$(status_of apt.daily)" = fail ]
}

@test "apt.daily and apt.last-run pass when healthy" {
  audit_json
  [ "$(status_of apt.daily)" = pass ]
  [ "$(status_of apt.last-run)" = pass ]
}

@test "apt.last-run warns when stale or n/a" {
  stub_script bin systemctl <<'SC'
case "$*" in
  *"-p Result"*) echo success ;;
  *"-p LastTriggerUSec"*) date -d '-5 days' '+%a %Y-%m-%d %H:%M:%S %Z' ;;
esac
exit 0
SC
  audit_json
  [ "$(status_of apt.last-run)" = warn ]
  stub_script bin systemctl <<'SC'
case "$*" in
  *"-p Result"*) echo success ;;
  *"-p LastTriggerUSec"*) echo "n/a" ;;
esac
exit 0
SC
  audit_json
  [ "$(status_of apt.last-run)" = warn ]
}

@test "reboot age reported in days" {
  touch "$VPS_REBOOT_FILE"
  echo "linux-image-generic" >"$VPS_REBOOT_FILE.pkgs"
  touch -d '-10 days' "$VPS_REBOOT_FILE"
  audit_json
  echo "$output"
  [ "$(status_of reboot.pending)" = warn ]
  jq -e '.results[] | select(.id=="reboot.pending").message | contains("10 days") and contains("linux-image-generic")' <<<"$output"
}

@test "reboot pending fails past twice the warn threshold" {
  touch -d '-20 days' "$VPS_REBOOT_FILE"
  audit_json
  [ "$(status_of reboot.pending)" = fail ]
}

@test "reboot without --yes and no tty aborts" {
  stub_script bin shutdown <<'EOF2'
echo called >>"$APT_LOG"
EOF2
  run /code/vps reboot </dev/null
  [ "$status" -ne 0 ]
  ! grep -q called "$APT_LOG"
}

@test "reboot --yes runs shutdown -r now; --at validates and passes time" {
  stub_script bin shutdown <<'EOF2'
echo "shutdown $*" >>"$APT_LOG"
EOF2
  run /code/vps reboot --yes
  [ "$status" -eq 0 ]
  grep -q "shutdown -r now" "$APT_LOG"
  run /code/vps reboot --at 25:99 --yes
  [ "$status" -ne 0 ]
  run /code/vps reboot --at 03:30 --yes
  [ "$status" -eq 0 ]
  grep -q "shutdown -r 03:30" "$APT_LOG"
}

@test "reboot says it restarts the container in lxc" {
  stub_script bin shutdown <<'EOF2'
exit 0
EOF2
  VPS_VIRT=lxc run /code/vps reboot --yes
  [[ "$output" == *"this restarts the container"* ]]
}

@test "update aborts on package removals without tty" {
  stub_script bin apt-get <<'EOF2'
echo "$*" >>"$APT_LOG"
if [[ "$*" == *"-s full-upgrade"* ]]; then echo "Remv foo [1.0]"; fi
exit 0
EOF2
  run /code/vps update </dev/null
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *foo* ]]
  ! grep -E 'full-upgrade' "$APT_LOG" | grep -vq -- '-s '
}

@test "update --yes proceeds despite removals and uses full-upgrade" {
  stub_script bin apt-get <<'EOF2'
echo "$*" >>"$APT_LOG"
if [[ "$*" == *"-s full-upgrade"* ]]; then echo "Remv foo [1.0]"; fi
exit 0
EOF2
  run /code/vps update --yes </dev/null
  grep -E 'force-confold.*full-upgrade' "$APT_LOG"
}
