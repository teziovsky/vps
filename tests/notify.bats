#!/usr/bin/env bats

setup() {
  load helpers
  vps_test_env
  export VPS_STATE_DIR="$HOME/.config/vps"
  mkdir -p "$VPS_STATE_DIR" "$HOME/.local/bin"
  TOKEN=faketoken123
  PUSHUSER=fakeuser456
  CURL_ARGV="$BATS_TEST_TMPDIR/curl.argv" CURL_STDIN="$BATS_TEST_TMPDIR/curl.stdin"
  export CURL_ARGV CURL_STDIN
  stub_script bin curl <<'SC'
printf '%s\n' "$@" >>"$CURL_ARGV"
cat >>"$CURL_STDIN"
echo '{"status":1,"echo":"faketoken123"}'
exit "${CURL_RC:-0}"
SC
}

@test "notify uses --form-string, keeps credentials out of argv and output" {
  load_lib
  # shellcheck disable=SC1091
  source /code/lib/notify.sh
  NOTIFY_PUSHOVER_TOKEN=$TOKEN NOTIFY_PUSHOVER_USER=$PUSHUSER run notify "vps: box" "2 failed: a b"
  [ "$status" -eq 0 ]
  [[ "$output" != *"$TOKEN"* && "$output" != *"$PUSHUSER"* ]]
  grep -qx -- '--form-string' "$CURL_ARGV"
  grep -qx 'title=vps: box' "$CURL_ARGV"
  grep -qx 'message=2 failed: a b' "$CURL_ARGV"
  grep -qx 'https://api.pushover.net/1/messages.json' "$CURL_ARGV"
  grep -qx -- '--max-time' "$CURL_ARGV"
  ! grep -q "$TOKEN" "$CURL_ARGV"
  ! grep -q "$PUSHUSER" "$CURL_ARGV"
  grep -qx 'form-string = "token=faketoken123"' "$CURL_STDIN"
  grep -qx 'form-string = "user=fakeuser456"' "$CURL_STDIN"
}

@test "notify escapes quotes and backslashes in curl config values" {
  load_lib
  source /code/lib/notify.sh
  NOTIFY_PUSHOVER_TOKEN='a"b\c' NOTIFY_PUSHOVER_USER=u run notify t m
  [ "$status" -eq 0 ]
  grep -qxF 'form-string = "token=a\"b\\c"' "$CURL_STDIN"
}

@test "notify no-op without credentials" {
  load_lib
  source /code/lib/notify.sh
  NOTIFY_PUSHOVER_TOKEN="" NOTIFY_PUSHOVER_USER=$PUSHUSER run notify t m
  [ "$status" -eq 0 ]
  NOTIFY_PUSHOVER_TOKEN=$TOKEN NOTIFY_PUSHOVER_USER="" run notify t m
  [ "$status" -eq 0 ]
  [ ! -e "$CURL_ARGV" ]
}

@test "notify reports curl failure without leaking credentials" {
  load_lib
  source /code/lib/notify.sh
  CURL_RC=22 NOTIFY_PUSHOVER_TOKEN=$TOKEN NOTIFY_PUSHOVER_USER=$PUSHUSER run notify t m
  [ "$status" -ne 0 ]
  [[ "$output" != *"$TOKEN"* ]]
}

audit_stubs() {
  stub sbin sshd 0 "$(printf 'passwordauthentication no\npermitrootlogin no')"
  stub sbin ufw 0 "Status: active"
  stub_script bin systemctl <<'SC'
case "$*" in
  *"-p Result"*) echo success ;;
  *"-p LastTriggerUSec"*) date -d '-1 hour' '+%a %Y-%m-%d %H:%M:%S %Z' ;;
esac
exit 0
SC
  export VPS_REBOOT_FILE="$BATS_TEST_TMPDIR/reboot-required"
  stub bin timedatectl 0 yes
  stub bin apt-get 0
  stub bin df 0 "Use%
 42%"
  stub bin ss 0
  stub bin hostname 0 testhost
  export NOTIFY_PUSHOVER_TOKEN=$TOKEN NOTIFY_PUSHOVER_USER=$PUSHUSER
}

@test "--notify only fires on change" {
  audit_stubs
  stub bin df 0 "Use%
 95%"            # disk.root fails
  run /code/vps audit --notify
  [ "$status" -eq 1 ]
  [ "$(grep -c '^title=' "$CURL_ARGV")" -eq 1 ]
  grep -qx 'title=vps: testhost' "$CURL_ARGV"
  grep -qx 'message=1 failed: disk.root' "$CURL_ARGV"
  [ "$(cat "$VPS_STATE_DIR/last-audit-fails")" = disk.root ]
  [[ "$output" != *"$TOKEN"* ]]
  # same failures again: silent
  run /code/vps audit --notify
  [ "$status" -eq 1 ]
  [ "$(grep -c '^title=' "$CURL_ARGV")" -eq 1 ]
  # recovery: one notification, then silent
  stub bin df 0 "Use%
 42%"
  run /code/vps audit --notify
  [ "$status" -eq 0 ]
  [ "$(grep -c '^title=' "$CURL_ARGV")" -eq 2 ]
  grep -qx 'message=all checks pass again' "$CURL_ARGV"
  run /code/vps audit --notify
  [ "$(grep -c '^title=' "$CURL_ARGV")" -eq 2 ]
}

@test "--notify stays quiet when nothing ever failed, and combines with --json" {
  audit_stubs
  run /code/vps audit --notify --json
  [ "$status" -eq 0 ]
  jq -e .counts <<<"$output" >/dev/null
  [ ! -e "$CURL_ARGV" ]
}

@test "--notify does not count warnings and retries after a failed send" {
  audit_stubs
  stub bin df 0 "Use%
 85%"            # warn only
  run /code/vps audit --notify
  [ "$status" -eq 0 ]
  [ ! -e "$CURL_ARGV" ]
  stub bin df 0 "Use%
 95%"
  CURL_RC=22 run /code/vps audit --notify
  [ "$status" -eq 1 ]
  [ ! -e "$VPS_STATE_DIR/last-audit-fails" ]
}

@test "audit-timer module writes units and enables the timer" {
  stub_script bin systemctl <<'SC'
echo "$*" >>"$BATS_TEST_TMPDIR/sc.log"
SC
  stub_script bin loginctl <<'SC'
case "$1" in
  show-user) echo no ;;
  enable-linger) echo "$*" >>"$BATS_TEST_TMPDIR/linger.log" ;;
esac
SC
  run bash /code/modules/96-audit-timer.sh
  [ "$status" -eq 0 ]
  d="$HOME/.config/systemd/user"
  grep -q 'ExecStart=%h/.local/bin/vps audit --notify' "$d/vps-audit.service"
  grep -q 'Type=oneshot' "$d/vps-audit.service"
  grep -qx 'TimeoutStartSec=10min' "$d/vps-audit.service"
  grep -q 'OnCalendar=\*-\*-\* 07:00' "$d/vps-audit.timer"
  grep -q 'Persistent=true' "$d/vps-audit.timer"
  grep -q 'WantedBy=timers.target' "$d/vps-audit.timer"
  grep -q 'enable --now vps-audit.timer' "$BATS_TEST_TMPDIR/sc.log"
  grep -q 'enable-linger' "$BATS_TEST_TMPDIR/linger.log"
}

@test "audit-timer is off by default and described" {
  ! (source /code/hosts/default.env; [[ " $MODULES " == *" audit-timer "* ]])
  grep -q '\[audit-timer\]=' /code/vps
  grep -q 'Read(~/.config/vps/local.env)' /code/dotfiles/claude/managed-settings.json
}
