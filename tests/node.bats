#!/usr/bin/env bats
# bun + pnpm (70-bun), fnm + Node (72-fnm) and their zsh init.

setup() {
  load helpers
  vps_test_env
  unset XDG_DATA_HOME FNM_DIR PNPM_HOME
  export LOG="$BATS_TEST_TMPDIR/calls.log"
  FNM="$HOME/.local/share/fnm"
  : >"$LOG"
  stub_dpkg 0
}

fake_bun() {
  mkdir -p "$HOME/.bun/bin"
  cat >"$HOME/.bun/bin/bun" <<'SH'
#!/usr/bin/env bash
[[ "$1" == --version ]] && { echo 1.0.0; exit 0; }
echo "bun $*" >>"$LOG"
[[ -z "${BUN_FAIL:-}" ]] || exit 1
[[ "$1" == add ]] && install -m 755 /dev/null "$HOME/.bun/bin/pnpm"
exit 0
SH
  chmod +x "$HOME/.bun/bin/bun"
}

# A fake fnm that keeps its default alias where the real one does.
fake_fnm() {
  mkdir -p "$FNM"
  cat >"$FNM/fnm" <<'SH'
#!/usr/bin/env bash
echo "fnm $*" >>"$LOG"
case "$1" in
  --version) echo "fnm 1.0.0" ;;
  env) echo 'export FNM_READY=1' ;;
  exec) [[ -z "${NODE_BROKEN:-}" ]] || exit 127; echo v24.0.0 ;;
  default) if [[ -n "${2:-}" ]]; then mkdir -p "$FNM_DIR/aliases/default"; else echo v24.0.0; fi ;;
esac
SH
  chmod +x "$FNM/fnm"
}

# stub_dpkg <exit>: 0 = libatomic1 installed, 1 = missing. apt-get calls are logged.
stub_dpkg() {
  stub bin dpkg "$1"
  stub_script bin apt-get <<'SH'
echo "apt-get $*" >>"$LOG"
SH
}

# curl prints an installer that records its arguments and installs the fake fnm.
stub_installer() {
  fake_fnm
  mv "$FNM/fnm" "$BATS_TEST_TMPDIR/fnm"
  rmdir "$FNM"
  export FAKE_FNM="$BATS_TEST_TMPDIR/fnm"
  stub_script bin curl <<'SH'
echo "curl $*" >>"$LOG"
cat <<'INSTALLER'
echo "installer $*" >>"$LOG"
install -D -m 755 "$FAKE_FNM" "$HOME/.local/share/fnm/fnm"
INSTALLER
SH
}

@test "bun module installs pnpm" {
  fake_bun
  run /code/modules/70-bun.sh
  [ "$status" -eq 0 ]
  grep -qx 'bun add -g --trust pnpm@latest' "$LOG"
}

@test "bun module leaves an installed pnpm alone" {
  fake_bun
  /code/modules/70-bun.sh
  : >"$LOG"
  run /code/modules/70-bun.sh
  [ "$status" -eq 0 ]
  [ ! -s "$LOG" ]
}

@test "bun module fails when pnpm cannot be installed" {
  fake_bun
  BUN_FAIL=1 run /code/modules/70-bun.sh
  [ "$status" -ne 0 ]
  [[ "$output" != *"installed pnpm"* ]]
}

@test "fnm module installs fnm without touching shell files" {
  stub_installer
  run /code/modules/72-fnm.sh
  [ "$status" -eq 0 ]
  grep -qx "installer --install-dir $FNM --skip-shell" "$LOG"
}

@test "fnm module makes Node LTS the default" {
  stub_installer
  run /code/modules/72-fnm.sh
  [ "$status" -eq 0 ]
  grep -qx 'fnm install --lts' "$LOG"
  grep -qx 'fnm default lts-latest' "$LOG"
}

@test "fnm module keeps an existing install and default" {
  stub_installer
  /code/modules/72-fnm.sh
  : >"$LOG"
  run /code/modules/72-fnm.sh
  [ "$status" -eq 0 ]
  run grep -E '^(curl|installer|fnm install|fnm default .+)' "$LOG"
  [ "$status" -ne 0 ]
}

@test "fnm module installs libatomic1 only when it is missing" {
  stub_installer
  /code/modules/72-fnm.sh
  run grep apt-get "$LOG"
  [ "$status" -ne 0 ]
  stub_dpkg 1
  /code/modules/72-fnm.sh
  grep -q '^apt-get install .*libatomic1' "$LOG"
}

@test "fnm module fails when node does not run" {
  stub_installer
  NODE_BROKEN=1 run /code/modules/72-fnm.sh
  [ "$status" -ne 0 ]
}

@test "every shipped profile enables fnm" {
  local p
  for p in default full minimal; do
    VPS_PROFILE=$p run /code/vps list
    [ "$status" -eq 0 ]
    grep -Eq '^  fnm +on' <<<"$output" || { echo "off in $p"; return 1; }
  done
}

@test "zsh init loads fnm and puts pnpm's bin on PATH" {
  fake_fnm
  ln -s /code/dotfiles/zsh_configs "$HOME/.zsh_configs"
  # shellcheck disable=SC2016  # expanded by zsh
  run zsh -fc 'ZSH_CONFIG=$HOME/.zsh_configs; source $ZSH_CONFIG/init.zsh; print "ready=$FNM_READY"; print "home=$PNPM_HOME"; print -l $path'
  [[ "$output" == *"ready=1"* ]]
  [[ "$output" == *"home=$HOME/.local/share/pnpm"* ]]
  grep -qx "$HOME/.local/share/pnpm/bin" <<<"$output"
  grep -qx "$FNM" <<<"$output"
  grep -qx 'fnm env --use-on-cd --shell zsh' "$LOG"
}

@test "zsh init is quiet about fnm when it is not installed" {
  ln -s /code/dotfiles/zsh_configs "$HOME/.zsh_configs"
  # shellcheck disable=SC2016  # expanded by zsh
  run zsh -fc 'ZSH_CONFIG=$HOME/.zsh_configs; source $ZSH_CONFIG/init.zsh'
  [[ "$output" != *fnm* ]]
}

@test "zshrc has the marker that stops bun from editing it" {
  # ~/.zshrc is a symlink into the repo: without this exact line `bun upgrade` leaves the server clone dirty.
  grep -qx '# bun completions' /code/dotfiles/zshrc
}
