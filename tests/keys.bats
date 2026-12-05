#!/usr/bin/env bats

setup() {
  load helpers
  vps_test_env
  load_lib
  # shellcheck disable=SC1091
  source /code/lib/keys.sh
  mkdir -p "$HOME/.ssh"
  AUTH="$HOME/.ssh/authorized_keys"
  for n in a b c; do
    ssh-keygen -q -t ed25519 -N '' -C "test-$n" -f "$BATS_TEST_TMPDIR/k$n"
  done
  export AUTHORIZED_KEYS_URL="https://example.invalid/keys"
  use_url_keys a b
}

# stub curl to print the public keys of the named test keys (none = fail)
use_url_keys() {
  if (($# == 0)); then stub bin curl 22; return; fi
  : >"$BATS_TEST_TMPDIR/served"
  local n
  for n in "$@"; do cat "$BATS_TEST_TMPDIR/k$n.pub" >>"$BATS_TEST_TMPDIR/served"; done
  stub_script bin curl <<EOF2
cat "$BATS_TEST_TMPDIR/served"
EOF2
}

pub() { cat "$BATS_TEST_TMPDIR/k$1.pub"; }
blob() { awk '{print $2}' "$BATS_TEST_TMPDIR/k$1.pub"; }

@test "keys_sync leaves file untouched when fetch fails" {
  { echo "# mine"; pub c; } >"$AUTH"
  before="$(sha256sum "$AUTH")"
  use_url_keys
  run keys_sync
  [ "$status" -eq 1 ]
  [ "$(sha256sum "$AUTH")" = "$before" ]
}

@test "keys_sync aborts when the fetch returns no keys" {
  pub c >"$AUTH"
  before="$(sha256sum "$AUTH")"
  stub bin curl 0 "<html>not keys</html>"
  run keys_sync
  [ "$status" -eq 1 ]
  [ "$(sha256sum "$AUTH")" = "$before" ]
}

@test "keys_sync creates the block on first run and sets mode 600" {
  run keys_sync
  [ "$status" -eq 0 ]
  [[ "$output" == *"+ SHA256:"*"test-a"* ]]
  grep -qx '# BEGIN vps managed keys' "$AUTH"
  grep -qx '# END vps managed keys' "$AUTH"
  grep -qF "$(blob a)" "$AUTH"
  [ "$(stat -c %a "$AUTH")" = 600 ]
}

@test "keys_sync removes a key dropped from GitHub" {
  keys_sync >/dev/null
  use_url_keys a
  run keys_sync
  [ "$status" -eq 0 ]
  [[ "$output" == *"- SHA256:"*"test-b"* ]]
  grep -qF "$(blob a)" "$AUTH"
  ! grep -qF "$(blob b)" "$AUTH"
}

@test "keys_sync keeps unmanaged lines" {
  printf '%s\n' "# note" "$(pub c)" >"$AUTH"
  run keys_sync
  [ "$status" -eq 0 ]
  [ "$(sed -n 1,2p "$AUTH")" = "$(printf '# note\n%s' "$(pub c)")" ]
  grep -qF "$(blob a)" "$AUTH"
}

@test "keys_sync migrates existing matching keys into the block" {
  { pub c; echo "$(awk '{print $1" "$2}' "$BATS_TEST_TMPDIR/ka.pub") other-comment"; } >"$AUTH"
  run keys_sync
  [ "$status" -eq 0 ]
  [ "$(grep -cF "$(blob a)" "$AUTH")" -eq 1 ]
  begin="$(grep -n 'BEGIN vps' "$AUTH" | cut -d: -f1)"
  line="$(grep -nF "$(blob a)" "$AUTH" | cut -d: -f1)"
  [ "$line" -gt "$begin" ]
  grep -qF "$(blob c)" "$AUTH"
}

@test "keys_sync replaces the block in place and preserves surrounding lines" {
  keys_sync >/dev/null
  printf '%s\n' "$(pub c)" >>"$AUTH"
  use_url_keys b
  run keys_sync
  [ "$status" -eq 0 ]
  [ "$(tail -n1 "$AUTH")" = "$(pub c)" ]
  ! grep -qF "$(blob a)" "$AUTH"
}

@test "host .keys lines with options are kept verbatim" {
  mkdir -p "$VPS_STATE_DIR/hosts"
  line="restrict,command=\"echo hi there\" $(pub c | awk '{print $1" "$2}') ci-deploy"
  { echo "# ci"; echo; echo "$line"; } >"$VPS_STATE_DIR/hosts/$VPS_PROFILE.keys"
  run keys_sync
  [ "$status" -eq 0 ]
  grep -qxF "$line" "$AUTH"
}

@test "host .keys alone works when AUTHORIZED_KEYS_URL is empty" {
  AUTHORIZED_KEYS_URL=""
  mkdir -p "$VPS_STATE_DIR/hosts"
  pub c >"$VPS_STATE_DIR/hosts/$VPS_PROFILE.keys"
  run keys_sync
  [ "$status" -eq 0 ]
  grep -qF "$(blob c)" "$AUTH"
}

@test "keys_sync with nothing desired fails" {
  AUTHORIZED_KEYS_URL=""
  pub c >"$AUTH"
  run keys_sync
  [ "$status" -eq 1 ]
  [ "$(cat "$AUTH")" = "$(pub c)" ]
}

@test "dry-run changes nothing" {
  pub c >"$AUTH"
  before="$(sha256sum "$AUTH")"
  run keys_sync --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"+ SHA256:"* ]]
  [ "$(sha256sum "$AUTH")" = "$before" ]
}

@test "dry-run does not create a missing file" {
  run keys_sync --dry-run
  [ "$status" -eq 0 ]
  [ ! -e "$AUTH" ]
}

@test "keys_sync takes another file and is idempotent" {
  f="$BATS_TEST_TMPDIR/other_keys"
  keys_sync "$f" >/dev/null
  before="$(sha256sum "$f")"
  run keys_sync "$f"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(sha256sum "$f")" = "$before" ]
}

@test "keys_sync refuses an unterminated block" {
  printf '%s\n' '# BEGIN vps managed keys' "$(pub c)" >"$AUTH"
  before="$(sha256sum "$AUTH")"
  run keys_sync
  [ "$status" -eq 1 ]
  [ "$(sha256sum "$AUTH")" = "$before" ]
}

@test "vps keys list shows managed and unmanaged" {
  printf '%s\n' "restrict $(pub c)" >"$AUTH"
  keys_sync >/dev/null
  run /code/vps keys list
  [ "$status" -eq 0 ]
  [[ "$output" == *"unmanaged ssh-ed25519 SHA256:"*"test-c"*"restrict"* ]]
  [[ "$output" == *"managed ssh-ed25519 SHA256:"*"test-a"* ]]
}

@test "vps keys sync --dry-run works through the CLI" {
  run /code/vps keys sync --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"+ SHA256:"* ]]
  [ ! -e "$AUTH" ]
}

@test "keys_sync refuses an unreadable file and leaves it alone" {
  printf '%s\n' "# mine" "$(pub c)" >"$AUTH"
  chmod 000 "$AUTH"
  run keys_sync "$AUTH"
  chmod 600 "$AUTH"
  [ "$status" -eq 1 ]
  [ "$(cat "$AUTH")" = "$(printf '# mine\n%s' "$(pub c)")" ]
}

@test "keys_sync fails when the temp file cannot be created" {
  printf '%s\n' "$(pub c)" >"$AUTH"
  before="$(sha256sum "$AUTH")"
  chmod 500 "$HOME/.ssh"
  run keys_sync "$AUTH"
  chmod 700 "$HOME/.ssh"
  [ "$status" -eq 1 ]
  [ "$(sha256sum "$AUTH")" = "$before" ]
}

@test "keys_sync does not replace the file when the write fails" {
  printf '%s\n' "$(pub c)" >"$AUTH"
  before="$(sha256sum "$AUTH")"
  # ulimit -f 0 makes every write fail with EFBIG (SIGXFSZ ignored)
  run bash -c 'trap "" XFSZ; ulimit -f 0; source /code/lib/common.sh; source /code/lib/keys.sh; keys_sync "$1"' _ "$AUTH"
  [ "$status" -eq 1 ]
  [ "$(sha256sum "$AUTH")" = "$before" ]
  [ -z "$(ls -A "$HOME/.ssh" | grep -v '^authorized_keys$' || true)" ]
}

@test "commented-out keys are not live: kept, not unmanaged" {
  printf '%s\n' "# $(pub a)" >"$AUTH"
  run keys_sync
  [ "$status" -eq 0 ]
  grep -qxF "# $(pub a)" "$AUTH"
  run keys_list
  [[ "$output" != *unmanaged* ]]
  [ "$(keys_unmanaged_count "$AUTH")" -eq 0 ]
}
