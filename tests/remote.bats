#!/usr/bin/env bats

setup() {
  load helpers
  vps_test_env
  cd "$BATS_TEST_TMPDIR"
  export GIT_CONFIG_GLOBAL="$BATS_TEST_TMPDIR/gitconfig"
  git config --global init.defaultBranch main
  git config --global protocol.file.allow always
  git config --global user.name t; git config --global user.email t@example.invalid
  # ssh stub: record argv (one arg per line, "--" between calls); exit code from $SSH_RC_<alias> or 0.
  stub_script bin ssh <<'SSH'
{ for a in "$@"; do printf '%s\n' "$a"; done; echo "--"; } >>"$BATS_TEST_TMPDIR/ssh.log"
cat >/dev/null
host=""; for a in "$@"; do [[ "$a" == -* ]] || { host="$a"; break; }; done
var="SSH_RC_$host"
exit "${!var:-0}"
SSH
  mkdir -p "$XDG_CONFIG_HOME/vps"
}

@test "remote_cmd round-trips through zsh -c and bash -c" {
  mkdir -p "$HOME/.local/bin"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@"\n' >"$HOME/.local/bin/vps"
  chmod +x "$HOME/.local/bin/vps"
  s="$(bash -c 'source /code/lib/remote.sh; remote_cmd apply "a b" "it'\''s"')"
  expected=$'apply\na b\nit\'s'
  run zsh -c "$s"
  [ "$status" -eq 0 ]
  [ "$output" = "$expected" ]
  run bash -c "$s"
  [ "$status" -eq 0 ]
  [ "$output" = "$expected" ]
}

@test "-H all reads remotes file" {
  printf '# my servers\nh1\n\n  h2  \n' >"$XDG_CONFIG_HOME/vps/remotes"
  run /code/vps -H all status
  [ "$status" -eq 0 ]
  [[ "$output" == *"==> h1"* && "$output" == *"==> h2"* ]]
  [ "$(grep -c '^~/.local/bin/vps status$' "$BATS_TEST_TMPDIR/ssh.log")" -eq 2 ]
  grep -qx h1 "$BATS_TEST_TMPDIR/ssh.log"
  grep -qx h2 "$BATS_TEST_TMPDIR/ssh.log"
}

@test "-H all without remotes file dies with a hint, exit 2" {
  run /code/vps -H all status
  [ "$status" -eq 2 ]
  [[ "$output" == *"list ssh aliases in $XDG_CONFIG_HOME/vps/remotes"* ]]
}

@test "-H without a command exits 2" {
  run /code/vps -H h1
  [ "$status" -eq 2 ]
}

@test "-H a,b passes one quoted remote command and no -t without a tty" {
  run /code/vps -H h1,h2 apply "a b"
  [ "$status" -eq 0 ]
  ! grep -qx -e '-t' "$BATS_TEST_TMPDIR/ssh.log"
  grep -qxF '~/.local/bin/vps apply a\ b' "$BATS_TEST_TMPDIR/ssh.log"
}

@test "exit status is the max across hosts and later hosts still run" {
  printf 'h1\nh2\nh3\n' >"$XDG_CONFIG_HOME/vps/remotes"
  export SSH_RC_h1=3 SSH_RC_h2=1
  run /code/vps -H all audit
  [ "$status" -eq 3 ]
  [[ "$output" == *"==> h3"* ]]
}

@test "-H runs every host even when ssh reads stdin" {
  run /code/vps -H h1,h2,h3 status
  [ "$status" -eq 0 ]
  [ "$(grep -c '^~/.local/bin/vps status$' "$BATS_TEST_TMPDIR/ssh.log")" -eq 3 ]
}

@test "-H refuses an alias starting with a dash" {
  run /code/vps -H -oProxyCommand=x status
  [ "$status" -eq 2 ]
  printf -- '-oProxyCommand=x\n' >"$XDG_CONFIG_HOME/vps/remotes"
  run /code/vps -H all status
  [ "$status" -eq 2 ]
  [ ! -e "$BATS_TEST_TMPDIR/ssh.log" ]
}

@test "-H tolerates trailing commas and spaces; empty list exits 2" {
  run /code/vps -H "h1, h2," status
  [ "$status" -eq 0 ]
  [ "$(grep -c '^~/.local/bin/vps status$' "$BATS_TEST_TMPDIR/ssh.log")" -eq 2 ]
  run /code/vps -H "" status
  [ "$status" -eq 2 ]
  run /code/vps -H , status
  [ "$status" -eq 2 ]
}

# origin (bare) + workstation clone $WS
make_ws() {
  git init -q --bare "$BATS_TEST_TMPDIR/origin.git"
  git clone -q "$BATS_TEST_TMPDIR/origin.git" "$BATS_TEST_TMPDIR/ws" 2>/dev/null
  WS="$BATS_TEST_TMPDIR/ws"
  echo one >"$WS/f"; git -C "$WS" add .; git -C "$WS" commit -q -m init; git -C "$WS" push -q origin HEAD
  git clone -q "$BATS_TEST_TMPDIR/origin.git" "$BATS_TEST_TMPDIR/other"
  printf 'h1\n' >"$XDG_CONFIG_HOME/vps/remotes"
}

@test "push refuses when behind" {
  make_ws
  echo two >"$BATS_TEST_TMPDIR/other/g"; git -C "$BATS_TEST_TMPDIR/other" add .
  git -C "$BATS_TEST_TMPDIR/other" commit -q -m two; git -C "$BATS_TEST_TMPDIR/other" push -q origin HEAD
  VPS_ROOT="$WS" run bash /code/lib/remote.sh push --no-test
  [ "$status" -eq 1 ]
  [[ "$output" == *behind* ]]
  [ ! -e "$BATS_TEST_TMPDIR/ssh.log" ]
}

@test "push refuses when dirty" {
  make_ws
  echo x >>"$WS/f"
  VPS_ROOT="$WS" run bash /code/lib/remote.sh push --no-test
  [ "$status" -eq 1 ]
  [[ "$output" == *uncommitted* ]]
}

@test "push pushes, then pulls on all remotes" {
  make_ws
  echo more >"$WS/h"; git -C "$WS" add .; git -C "$WS" commit -q -m more
  VPS_ROOT="$WS" run bash /code/lib/remote.sh push --no-test
  [ "$status" -eq 0 ]
  [ "$(git -C "$WS" rev-parse HEAD)" = "$(git -C "$BATS_TEST_TMPDIR/origin.git" rev-parse HEAD)" ]
  grep -qxF '~/.local/bin/vps pull' "$BATS_TEST_TMPDIR/ssh.log"
}

@test "push with nothing to push says so and still pulls" {
  make_ws
  VPS_ROOT="$WS" run bash /code/lib/remote.sh push --no-test
  [ "$status" -eq 0 ]
  [[ "$output" == *"nothing to push"* ]]
  grep -qxF '~/.local/bin/vps pull' "$BATS_TEST_TMPDIR/ssh.log"
}

@test "push stops before pushing when tests fail" {
  make_ws
  echo more >"$WS/h"; git -C "$WS" add .; git -C "$WS" commit -q -m more
  mkdir -p "$WS/tests"
  printf '#!/usr/bin/env bash\nexit 1\n' >"$WS/tests/run.sh"; chmod +x "$WS/tests/run.sh"
  git -C "$WS" add .; git -C "$WS" commit -q -m runner
  stub bin docker 0
  VPS_ROOT="$WS" run bash /code/lib/remote.sh push
  [ "$status" -eq 1 ]
  [ "$(git -C "$BATS_TEST_TMPDIR/origin.git" rev-list --count HEAD)" -eq 1 ]
  [ ! -e "$BATS_TEST_TMPDIR/ssh.log" ]
}

@test "push rejects unknown flags with exit 2" {
  run bash /code/lib/remote.sh push --bogus
  [ "$status" -eq 2 ]
}
