#!/usr/bin/env bats

setup() {
  load helpers
  vps_test_env
  export VPS_SYSTEM_BIN_DIR="$BATS_TEST_TMPDIR/sysbin"
  mkdir -p "$VPS_SYSTEM_BIN_DIR" "$HOME/.config/vps"
  stub bin hostname 0 testhost
}

@test "doctor reports duplicate local.env key" {
  printf 'FOO=1\nBAR=2\nexport FOO=3\n' >"$HOME/.config/vps/local.env"
  run /code/vps doctor
  echo "$output"
  [ "$status" -eq 0 ]
  grep -Eq 'FOO.*1.*3' <<<"$output"
  ! grep -q 'BAR' <<<"$output"
}

@test "doctor reports orphan codex with size" {
  mkdir -p "$HOME/.local/bin"
  head -c 20480 /dev/zero >"$HOME/.local/bin/codex"
  run /code/vps doctor
  echo "$output"
  [ "$status" -eq 0 ]
  grep -Eq '\.local/bin/codex +[0-9.]+K' <<<"$output"
  grep -q 'rm ~/.local/bin/codex' <<<"$output"
  [ -f "$HOME/.local/bin/codex" ]
}

@test "doctor reports legacy dotfiles, system binaries and stale profiles" {
  echo 'x' >"$HOME/.aliases"
  ln -s /nonexistent "$HOME/.exports"
  mkdir -p "$HOME/.local/bin" "$HOME/.config/vps/hosts"
  echo x >"$VPS_SYSTEM_BIN_DIR/starship"
  echo 'MODULES="base"' >"$HOME/.config/vps/hosts/other.env"
  run /code/vps doctor
  echo "$output"
  [ "$status" -eq 0 ]
  grep -q '\.aliases' <<<"$output"
  ! grep -q '\.exports' <<<"$output"
  grep -q "$VPS_SYSTEM_BIN_DIR/starship" <<<"$output"
  grep -q 'other.env.*possibly stale' <<<"$output"
}

@test "doctor reports a clean machine as ok and exits 0" {
  run /code/vps doctor
  echo "$output"
  [ "$status" -eq 0 ]
  for h in 'legacy dotfiles' orphans 'duplicate keys' profiles repos binaries; do
    grep -q "^$h" <<<"$output"
  done
}

@test "doctor deletes nothing" {
  mkdir -p "$HOME/.local/bin" "$HOME/.config/vps/hosts" "$HOME/.oh-my-zsh"
  echo x >"$HOME/.local/bin/codex"
  echo x >"$HOME/.aliases"
  echo x >"$HOME/.oh-my-zsh/f"
  printf 'A=1\nA=2\n' >"$HOME/.config/vps/local.env"
  echo x >"$VPS_SYSTEM_BIN_DIR/mcfly"
  echo x >"$HOME/.local/bin/mcfly"
  echo 'MODULES=""' >"$HOME/.config/vps/hosts/other.env"
  hash_tree() { find "$HOME" "$HOME/.config/vps" -exec sha256sum {} + 2>/dev/null | sort; find "$HOME" | sort; }
  before="$(hash_tree)"
  run /code/vps doctor
  [ "$status" -eq 0 ]
  after="$(hash_tree)"
  [ "$before" == "$after" ]
}
