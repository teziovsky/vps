#!/usr/bin/env bats

setup() {
  load helpers
  vps_test_env
  all_pass_stubs
}

# Every command audit touches, stubbed so that everything passes.
all_pass_stubs() {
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
  mkdir -p "$HOME/.local/bin"
  # Without docker on PATH the docker checks are skipped; dotfile links are warnings only.
}

audit_json() { run /code/vps audit --json; }

status_of() { jq -r --arg id "$1" '.results[] | select(.id==$id).status' <<<"$output"; }

@test "json is valid" {
  audit_json
  echo "$output"
  jq -e .counts <<<"$output"
  jq -e '.results | length > 0' <<<"$output"
}

@test "sshd check passes with stubbed sshd -T" {
  audit_json
  [ "$(status_of sshd.password)" = pass ]
  [ "$(status_of sshd.root)" = pass ]
}

@test "sshd check is unknown, not fail, when sudo is denied" {
  FAKE_SUDO=deny audit_json
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(status_of sshd.password)" = unknown ]
  [ "$(status_of ufw.active)" = unknown ]
  jq -e '.results[] | select(.id=="sshd.password").message | endswith("(needs sudo: run '"'"'vps apply sudo'"'"')")' <<<"$output"
}

@test "sshd check fails when password login is on" {
  stub sbin sshd 0 "passwordauthentication yes"
  audit_json
  [ "$status" -eq 1 ]
  [ "$(status_of sshd.password)" = fail ]
}

@test "missing sshd binary is fail, not unknown" {
  rm "$BATS_TEST_TMPDIR/sbin/sshd"
  audit_json
  [ "$(status_of sshd.password)" = fail ]
}

@test "firewall module off: no ufw result at all" {
  stub sbin ufw 1
  VPS_MODULES="base" audit_json
  echo "$output"
  [ -z "$(status_of ufw.active)" ]
}

@test "a failing check of another module that is off gives warn" {
  stub_script bin systemctl <<'SC'
case "$*" in
  *"is-active --quiet fail2ban"*) exit 3 ;;
  *"-p Result"*) echo success ;;
  *"-p LastTriggerUSec"*) date -d '-1 hour' '+%a %Y-%m-%d %H:%M:%S %Z' ;;
esac
exit 0
SC
  VPS_MODULES="base" audit_json
  [ "$(status_of fail2ban.running)" = warn ]
  jq -e '.results[] | select(.id=="fail2ban.running").message | contains("module fail2ban is off")' <<<"$output"
}

@test "ufw inactive with module on gives fail" {
  stub sbin ufw 0 "Status: inactive"
  VPS_MODULES="firewall" audit_json
  [ "$(status_of ufw.active)" = fail ]
}

@test "exit 1 when any fail" {
  stub bin df 0 "Use%
 95%"
  audit_json
  [ "$status" -eq 1 ]
  [ "$(status_of disk.root)" = fail ]
  jq -e '.counts.fail >= 1' <<<"$output"
}

@test "disk 85 percent is warn" {
  stub bin df 0 "Use%
 85%"
  audit_json
  [ "$(status_of disk.root)" = warn ]
}

@test "security updates fail, other pending warn" {
  stub bin apt-get 0 "Inst libfoo [1] (2 Debian-Security:13/stable-security [amd64])
Inst bar [1] (2 Debian:13/stable [amd64])"
  audit_json
  [ "$(status_of updates.security)" = fail ]
  [ "$(status_of updates.pending)" = warn ]
}

@test "updates.stuck fails when unattended-upgrade has run for hours" {
  stub bin ps 0 "$(printf '%s\n' '3000000 /usr/bin/python3 /usr/share/unattended-upgrades/unattended-upgrade-shutdown --wait-for-signal' \
    '1936992 /usr/bin/python3 /usr/bin/unattended-upgrade' '1936983 /usr/bin/python3 /usr/bin/unattended-upgrade')"
  audit_json
  [ "$(status_of updates.stuck)" = fail ]
  jq -e '.results[] | select(.id=="updates.stuck").message | test("538h")' <<<"$output"
}

@test "updates.stuck passes for the shutdown helper and short runs" {
  stub bin ps 0 "$(printf '%s\n' '3000000 /usr/bin/python3 /usr/share/unattended-upgrades/unattended-upgrade-shutdown --wait-for-signal' \
    '600 /usr/bin/python3 /usr/bin/unattended-upgrade')"
  audit_json
  [ "$(status_of updates.stuck)" = pass ]
}

@test "text mode prints status words and exits 0 with no failures" {
  run /code/vps audit
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"  pass    sshd: password login disabled"* ]]
}

@test "audit_result flattens tabs and newlines in the message" {
  source /code/lib/audit.sh
  AUDIT_JSON=0 audit_result pass x $'a\tb\nc' >/dev/null
  [ "$AUDIT_LINES" = $'x\tpass\ta b c\n' ]
}

@test "two backup paths checked separately" {
  mkdir -p "$BATS_TEST_TMPDIR/b1" "$BATS_TEST_TMPDIR/b2"
  touch "$BATS_TEST_TMPDIR/b1/new.tar"
  touch -d '-30 hours' "$BATS_TEST_TMPDIR/b2/old.tar"
  mkdir -p "$XDG_CONFIG_HOME/vps"
  echo "BACKUP_PATH=\"$BATS_TEST_TMPDIR/b1 $BATS_TEST_TMPDIR/b2\"" >"$XDG_CONFIG_HOME/vps/local.env"
  audit_json
  echo "$output"
  [ "$status" -eq 1 ]
  [ "$(status_of "backup.age:$BATS_TEST_TMPDIR/b1")" = pass ]
  [ "$(status_of "backup.age:$BATS_TEST_TMPDIR/b2")" = fail ]
  jq -e --arg id "backup.age:$BATS_TEST_TMPDIR/b2" '.results[] | select(.id==$id).message | test("30h old \\(limit 26h\\)")' <<<"$output"
}

@test "backup path with no files fails" {
  mkdir -p "$BATS_TEST_TMPDIR/empty" "$XDG_CONFIG_HOME/vps"
  echo "BACKUP_PATH=\"$BATS_TEST_TMPDIR/empty\"" >"$XDG_CONFIG_HOME/vps/local.env"
  audit_json
  [ "$(status_of "backup.age:$BATS_TEST_TMPDIR/empty")" = fail ]
}

@test "empty BACKUP_PATH warns" {
  audit_json
  echo "$output"
  [ "$(status_of backup.age)" = warn ]
  jq -e '.results[] | select(.id=="backup.age").message | test("no backup check configured")' <<<"$output"
}

@test "keys.unmanaged: no result without authorized_keys" {
  audit_json
  [ -z "$(status_of keys.unmanaged)" ]
}

@test "keys.unmanaged warns on keys outside the block and passes otherwise" {
  mkdir -p "$HOME/.ssh"
  ssh-keygen -q -t ed25519 -N '' -C t -f "$BATS_TEST_TMPDIR/k"
  cat "$BATS_TEST_TMPDIR/k.pub" >"$HOME/.ssh/authorized_keys"
  audit_json
  [ "$(status_of keys.unmanaged)" = warn ]
  { echo '# BEGIN vps managed keys'; cat "$BATS_TEST_TMPDIR/k.pub"; echo '# END vps managed keys'; } >"$HOME/.ssh/authorized_keys"
  audit_json
  [ "$(status_of keys.unmanaged)" = pass ]
}

@test "claude.policy: no result without ~/.claude; fail when missing, warn when stale, pass when current" {
  export VPS_CLAUDE_MANAGED_DIR="$BATS_TEST_TMPDIR/managed"
  audit_json
  [ -z "$(status_of claude.policy)" ]
  mkdir -p "$HOME/.claude" "$VPS_CLAUDE_MANAGED_DIR"
  audit_json
  [ "$status" -eq 1 ]
  [ "$(status_of claude.policy)" = fail ]
  echo '{}' >"$VPS_CLAUDE_MANAGED_DIR/50-vps.json"
  audit_json
  [ "$(status_of claude.policy)" = warn ]
  cp /code/dotfiles/claude/managed-settings.json "$VPS_CLAUDE_MANAGED_DIR/50-vps.json"
  audit_json
  [ "$(status_of claude.policy)" = pass ]
}

@test "claude.settings warns while settings.json is still a symlink" {
  mkdir -p "$HOME/.claude"
  ln -s /code/dotfiles/claude/settings.json "$HOME/.claude/settings.json"
  audit_json
  [ "$(status_of claude.settings)" = warn ]
  jq -e '.results[] | select(.id=="claude.settings").message | test("old layout")' <<<"$output"
  rm "$HOME/.claude/settings.json"
  cp /code/dotfiles/claude/settings.json "$HOME/.claude/settings.json"
  audit_json
  [ "$(status_of claude.settings)" = pass ]
}
