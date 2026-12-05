#!/usr/bin/env bats

setup() {
  load helpers
  vps_test_env
  export VPS_CLAUDE_MANAGED_DIR="$BATS_TEST_TMPDIR/managed"
  SEED="$XDG_CONFIG_HOME/vps/claude-settings.seed"
  LOCAL="$HOME/.claude/settings.json"
}

run_module() { run bash /code/modules/12-dotfiles.sh; echo "$output"; [ "$status" -eq 0 ]; }

@test "policy file installed as root-owned copy" {
  run_module
  f="$VPS_CLAUDE_MANAGED_DIR/50-vps.json"
  [ -f "$f" ]
  [[ ! -L "$f" ]]
  jq -e '.permissions.deny | length > 20' "$f"
  jq -e '.permissions.deny | index("Read(~/.config/vps/local.env)")' "$f"
}

@test "policy file is not rewritten when unchanged" {
  run_module
  run_module
  [[ "$output" != *"50-vps.json"* ]]
}

@test "old symlink replaced by copy" {
  mkdir -p "$HOME/.claude"
  ln -s /code/dotfiles/claude/settings.json "$LOCAL"
  run_module
  [[ ! -L "$LOCAL" ]]
  cmp "$LOCAL" /code/dotfiles/claude/settings.json
  [ "$(cat "$SEED")" = "$(sha256sum /code/dotfiles/claude/settings.json | cut -d' ' -f1)" ]
}

@test "missing local file is seeded from the repo" {
  run_module
  cmp "$LOCAL" /code/dotfiles/claude/settings.json
  [ -s "$SEED" ]
}

@test "local edits are kept" {
  run_module
  jq '.theme = "light"' "$LOCAL" >"$LOCAL.new" && mv "$LOCAL.new" "$LOCAL"
  run_module
  [ "$(jq -r .theme "$LOCAL")" = light ]
}

@test "untouched copy follows repo updates" {
  mkdir -p "$HOME/.claude" "$(dirname "$SEED")"
  echo '{"theme":"old"}' >"$LOCAL"
  sha256sum "$LOCAL" | cut -d' ' -f1 >"$SEED"
  run_module
  cmp "$LOCAL" /code/dotfiles/claude/settings.json
  [ "$(cat "$SEED")" = "$(sha256sum /code/dotfiles/claude/settings.json | cut -d' ' -f1)" ]
}

@test "invalid policy json is skipped with a warning" {
  load_lib
  export VPS_ROOT="$BATS_TEST_TMPDIR/repo"
  mkdir -p "$VPS_ROOT/dotfiles/claude"
  echo '{nope' >"$VPS_ROOT/dotfiles/claude/managed-settings.json"
  cp /code/dotfiles/claude/settings.json "$VPS_ROOT/dotfiles/claude/"
  run claude_install_policy
  [ "$status" -eq 0 ]
  [[ "$output" == *invalid* ]]
  [ ! -e "$VPS_CLAUDE_MANAGED_DIR/50-vps.json" ]
}

@test "preferences file has no permissions key" {
  jq -e 'has("permissions") | not' /code/dotfiles/claude/settings.json
  jq -e '.statusLine and .enabledPlugins and .modelSettings' /code/dotfiles/claude/settings.json
}

@test "settings.json is no longer a dotfile link" {
  load_lib
  run dotfile_links
  [[ "$output" != *"claude/settings.json"* ]]
  [[ "$output" == *"claude/CLAUDE.md"* ]]
}

@test "audit warns when local settings differ from the repo" {
  load_lib
  source /code/lib/audit.sh
  mkdir -p "$HOME/.claude"
  echo '{}' >"$LOCAL"
  run audit_claude_settings
  [[ "$output" == *warn*"differs from the repo"* ]]
  cp /code/dotfiles/claude/settings.json "$LOCAL"
  run audit_claude_settings
  [[ "$output" == *pass*"claude settings match"* ]]
  rm -rf "$HOME/.claude"
  run audit_claude_settings
  [ -z "$output" ]
}

@test "dotfiles module fails when the policy cannot be installed" {
  VPS_ROOT_OWNER=nosuchuser-vps run bash /code/modules/12-dotfiles.sh
  [ "$status" -ne 0 ]
  [[ "$output" == *"could not install"* ]]
  [ ! -e "$VPS_CLAUDE_MANAGED_DIR/50-vps.json" ]
}
