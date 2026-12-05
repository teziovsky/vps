#!/usr/bin/env bats

setup() {
  load helpers
  vps_test_env
  export VPS_USER=tester
  export VPS_SUDOERS_DIR="$BATS_TEST_TMPDIR/sudoers.d"
  mkdir -p "$VPS_SUDOERS_DIR"
  echo 'tester ALL=(ALL) NOPASSWD:ALL' >"$VPS_SUDOERS_DIR/90-vps-user"
  stub bin id 0 "tester sudo"
  stub sbin sshd 0
  stub sbin ufw 0
  stub sbin fail2ban-client 0
}

@test "sudoers_render includes exact argv" {
  # shellcheck disable=SC1091
  source /code/modules/14-sudo.sh
  run sudoers_render tester /s/sshd /s/ufw /s/f2b
  [ "$status" -eq 0 ]
  [[ "$output" == *"/s/sshd -T,"* ]]
  [[ "$output" == *"/s/ufw status verbose"* ]]
  [[ "$output" == *"/s/f2b status sshd"* ]]
  [[ "$output" == *"tester ALL=(root) NOPASSWD: VPS_AUDIT"* ]]
}

@test "sudoers_render omits missing ufw" {
  # shellcheck disable=SC1091
  source /code/modules/14-sudo.sh
  run sudoers_render tester /s/sshd "" /s/f2b
  [ "$status" -eq 0 ]
  [[ "$output" != *ufw* ]]
  [[ "$output" == *"/s/sshd -T"* ]]
}

@test "rendered file passes visudo" {
  # shellcheck disable=SC1091
  source /code/modules/14-sudo.sh
  sudoers_render tester /usr/sbin/sshd /usr/sbin/ufw /usr/bin/fail2ban-client >"$BATS_TEST_TMPDIR/r"
  run /usr/sbin/visudo -cf "$BATS_TEST_TMPDIR/r"
  [ "$status" -eq 0 ]
}

@test "sudo module keeps 90-vps-user when the user has no password" {
  stub bin passwd 0 "tester NP 2024-01-01 0 99999 7 -1"
  run bash /code/modules/14-sudo.sh
  [ "$status" -eq 0 ]
  [ -f "$VPS_SUDOERS_DIR/90-vps-user" ]
  [ -f "$VPS_SUDOERS_DIR/50-vps-audit" ]
  [[ "$output" == *warn* ]]
}

@test "audit mode removes 90-vps-user when the user has a password" {
  stub bin passwd 0 "tester P 2024-01-01 0 99999 7 -1"
  SUDO_NOPASSWD=audit run bash /code/modules/14-sudo.sh
  [ "$status" -eq 0 ]
  [ ! -e "$VPS_SUDOERS_DIR/90-vps-user" ]
  [ "$(stat -c %a "$VPS_SUDOERS_DIR/50-vps-audit")" = 440 ]
}

@test "no mode keeps 90-vps-user without a password and drops the allowlist" {
  stub bin passwd 0 "tester L 2024-01-01 0 99999 7 -1"
  echo x >"$VPS_SUDOERS_DIR/50-vps-audit"
  SUDO_NOPASSWD=no run bash /code/modules/14-sudo.sh
  [ "$status" -eq 0 ]
  [ -f "$VPS_SUDOERS_DIR/90-vps-user" ]
  [ ! -e "$VPS_SUDOERS_DIR/50-vps-audit" ]
  [[ "$output" == *warn* ]]
}

@test "all mode writes NOPASSWD:ALL" {
  rm "$VPS_SUDOERS_DIR/90-vps-user"
  stub bin passwd 0 "tester P 2024-01-01 0 99999 7 -1"
  SUDO_NOPASSWD=all run bash /code/modules/14-sudo.sh
  [ "$status" -eq 0 ]
  [ "$(cat "$VPS_SUDOERS_DIR/90-vps-user")" = "tester ALL=(ALL) NOPASSWD:ALL" ]
}

@test "failed sudo -v keeps 90-vps-user" {
  stub bin passwd 0 "tester P 2024-01-01 0 99999 7 -1"
  FAKE_SUDO=deny run bash /code/modules/14-sudo.sh
  [ -f "$VPS_SUDOERS_DIR/90-vps-user" ]
}

@test "invalid rendering dies without touching the sudoers dir" {
  stub bin passwd 0 "tester P 2024-01-01 0 99999 7 -1"
  rm "$VPS_SUDOERS_DIR/90-vps-user"
  VPS_USER='bad user!' run bash /code/modules/14-sudo.sh
  [ "$status" -ne 0 ]
  [ -z "$(ls -A "$VPS_SUDOERS_DIR")" ]
}

@test "a group merely named like sudo (sudo-x) does not count as sudo membership" {
  stub bin passwd 0 "tester P 2024-01-01 0 99999 7 -1"
  stub bin id 0 "tester sudo-x"
  run bash /code/modules/14-sudo.sh
  [ "$status" -eq 0 ]
  [ -f "$VPS_SUDOERS_DIR/90-vps-user" ]
  [[ "$output" == *"not in a sudo/admin/wheel group"* ]]
}

@test "keeps 90-vps-user when the user has a password but is not in a sudo group" {
  stub bin passwd 0 "tester P 2024-01-01 0 99999 7 -1"
  stub bin id 0 "tester users"
  run bash /code/modules/14-sudo.sh
  [ "$status" -eq 0 ]
  [ -f "$VPS_SUDOERS_DIR/90-vps-user" ]
  [[ "$output" == *"not in a sudo/admin/wheel group"* ]]
}
