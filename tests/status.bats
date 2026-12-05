#!/usr/bin/env bats

setup() {
  load helpers
  vps_test_env
  export VPS_REBOOT_FILE="$BATS_TEST_TMPDIR/reboot-required"
  stub bin hostname 0 testhost
  stub bin df 0 "Use%
 42%"
  stub bin apt-get 0
}

@test "status prints every field label" {
  run /code/vps status
  echo "$output"
  [ "$status" -eq 0 ]
  for l in host profile virt distro uptime load mem disk containers updates reboot backup repo; do
    grep -Eq "^$l  +" <<<"$output" || { echo "missing $l"; return 1; }
  done
  grep -Eq '^disk +42%' <<<"$output"
  grep -Eq '^backup +not configured' <<<"$output"
}

@test "status --json is valid with the same keys" {
  run /code/vps status --json
  echo "$output"
  [ "$status" -eq 0 ]
  jq -e 'has("host") and has("profile") and has("virt") and has("distro") and has("uptime")
    and has("load") and has("mem") and has("disk") and has("containers") and has("updates")
    and has("reboot") and has("backup") and has("repo")' <<<"$output"
  [ "$(jq -r .host <<<"$output")" = testhost ]
  [ "$(jq -r .disk <<<"$output")" = 42% ]
  [ "$(jq -c .backup <<<"$output")" = "[]" ]
}

@test "status reports pending updates and security count from apt simulation" {
  stub_script bin apt-get <<'X'
printf 'Inst a [1] (2 Debian-Security:12/stable-security)\nInst b [1] (2 stable)\nInst c [1] (2 stable)\n'
X
  run /code/vps status
  echo "$output"
  grep -Eq '^updates +3 \(1 security\)' <<<"$output"
  run /code/vps status --json
  [ "$(jq -r .updates.total <<<"$output")" = 3 ]
  [ "$(jq -r .updates.security <<<"$output")" = 1 ]
}

@test "status reports reboot pending days" {
  : >"$VPS_REBOOT_FILE"
  touch -d '3 days ago' "$VPS_REBOOT_FILE"
  run /code/vps status
  grep -Eq '^reboot +pending 3 days' <<<"$output"
  run /code/vps status --json
  [ "$(jq -r .reboot.days <<<"$output")" = 3 ]
}

@test "status reports backup age per path" {
  mkdir -p "$BATS_TEST_TMPDIR/bk"
  touch -d '5 hours ago' "$BATS_TEST_TMPDIR/bk/f"
  mkdir -p "$XDG_CONFIG_HOME/vps"
  echo "BACKUP_PATH=\"$BATS_TEST_TMPDIR/bk\"" >"$XDG_CONFIG_HOME/vps/local.env"
  run /code/vps status
  echo "$output"
  grep -Eq "^backup +$BATS_TEST_TMPDIR/bk +5h" <<<"$output"
  run /code/vps status --json
  [ "$(jq -r '.backup[0].age_hours' <<<"$output")" = 5 ]
  [ "$(jq -r '.backup[0].path' <<<"$output")" = "$BATS_TEST_TMPDIR/bk" ]
}

@test "status counts containers with a docker stub" {
  stub_script bin docker <<'X'
case "$1" in
  info) exit 0 ;;
  ps) case "$*" in *unhealthy*) echo web ;; *) printf 'web\ndb\n' ;; esac ;;
esac
X
  run /code/vps status
  echo "$output"
  grep -Eq '^containers +2 running, 1 unhealthy' <<<"$output"
  run /code/vps status --json
  [ "$(jq -r .containers.running <<<"$output")" = 2 ]
  [ "$(jq -r .containers.unhealthy <<<"$output")" = 1 ]
}

@test "status without docker exits 0 and prints containers -" {
  run /code/vps status
  [ "$status" -eq 0 ]
  grep -Eq '^containers +-$' <<<"$output"
  run /code/vps status --json
  [ "$(jq -r .containers <<<"$output")" = null ]
}

@test "status rejects unknown options" {
  run /code/vps status --bogus
  [ "$status" -ne 0 ]
}

@test "status survives a failing df and prints disk -" {
  stub bin df 1
  run /code/vps status
  echo "$output"
  [ "$status" -eq 0 ]
  grep -Eq '^disk +-$' <<<"$output"
  run /code/vps status --json
  [ "$(jq -r .disk <<<"$output")" = null ]
}
