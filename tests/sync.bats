#!/usr/bin/env bats

setup() {
  load helpers
  vps_test_env
  cd "$BATS_TEST_TMPDIR"
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
  export GIT_CONFIG_GLOBAL="$BATS_TEST_TMPDIR/gitconfig"
  git config --global init.defaultBranch main
  git config --global protocol.file.allow always
  git config --global user.name t; git config --global user.email t@example.invalid
  load_lib
  # shellcheck disable=SC1091
  source /code/lib/sync.sh
}

# origin (bare) + two clones: $A pushes, $B is the one under test.
make_repos() {
  O="$BATS_TEST_TMPDIR/origin.git"; A="$BATS_TEST_TMPDIR/a"; B="$BATS_TEST_TMPDIR/b"
  git init -q --bare "$O"
  git clone -q "$O" "$A" 2>/dev/null
  printf 'one\n' >"$A/f1"; printf 'two\n' >"$A/f2"
  git -C "$A" add .; git -C "$A" commit -q -m init; git -C "$A" push -q origin HEAD
  git clone -q "$O" "$B"
}

push_change() {  # <file> <content>
  printf '%s\n' "$2" >"$A/$1"
  git -C "$A" add .; git -C "$A" commit -q -m change; git -C "$A" push -q origin HEAD
}

# A writable copy of the repo that is a real git work tree (/code has no usable .git in the container).
make_vps_repo() {
  R="$BATS_TEST_TMPDIR/vps"
  mkdir -p "$R"
  cp -a /code/. "$R/"
  rm -rf "$R/.git"
  git -C "$R" init -q
  git -C "$R" add -A; git -C "$R" commit -q -m init
}

@test "repo_pull fast-forwards a clean clone" {
  make_repos
  push_change f1 changed
  run repo_pull "$B"
  [ "$status" -eq 0 ]
  [ "$(cat "$B/f1")" = changed ]
}

@test "repo_pull keeps a dirty tree and reports it" {
  make_repos
  echo local >>"$B/f1"
  push_change f2 incoming
  run repo_pull "$B"
  [ "$status" -eq 2 ]
  [[ "$output" == *f1* ]]
  [ "$(cat "$B/f2")" = incoming ]
  [ "$(cat "$B/f1")" = "$(printf 'one\nlocal')" ]
}

@test "repo_pull refuses an overlapping change" {
  make_repos
  echo local >>"$B/f1"
  push_change f1 incoming
  run repo_pull "$B"
  [ "$status" -eq 1 ]
  [[ "$output" == *"would be overwritten"* ]]   # git's own reason is shown
  [ "$(cat "$B/f1")" = "$(printf 'one\nlocal')" ]
}

@test "repo_pull fails without an upstream" {
  git init -q "$BATS_TEST_TMPDIR/lone"
  run repo_pull "$BATS_TEST_TMPDIR/lone"
  [ "$status" -eq 1 ]
}

@test "repo_state reports dirty and behind" {
  make_repos
  run repo_state "$B"
  [ "$output" = "clean 0 0" ]
  echo local >>"$B/f1"
  push_change f2 incoming
  git -C "$B" fetch -q
  run repo_state "$B"
  [ "$output" = "dirty 0 1" ]
}

@test "pre-commit hook blocks commits" {
  make_repos
  git -C "$B" config core.hooksPath /code/dotfiles/git-hooks
  echo x >>"$B/f1"
  git -C "$B" add f1
  run git -C "$B" commit -q -m nope
  [ "$status" -ne 0 ]
  [[ "$output" == *"commits are made on the workstation; push from there (VPS_ALLOW_COMMIT=1 to override)"* ]]
  VPS_ALLOW_COMMIT=1 run git -C "$B" commit -q -m ok
  [ "$status" -eq 0 ]
}

@test "apply writes applied stamp" {
  make_vps_repo
  VPS_MODULES=git run "$R/vps" apply
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/.config/vps/applied")" = "$(git -C "$R" rev-parse HEAD)" ]
}

@test "apply with explicit modules or --dry-run does not write the stamp" {
  make_vps_repo
  run "$R/vps" apply git
  [ "$status" -eq 0 ]
  [ ! -e "$HOME/.config/vps/applied" ]
  VPS_MODULES=git run "$R/vps" apply --dry-run
  [ ! -e "$HOME/.config/vps/applied" ]
}

# A copy of the code without .git: /code itself is a git work tree in a normal checkout and in CI.
nogit_copy() {
  C="$BATS_TEST_TMPDIR/nogit"
  mkdir -p "$C"
  tar -C /code --exclude=.git -cf - . | tar -C "$C" -xf -
  export VPS_ROOT="$C"
}

@test "apply outside a git repo skips the stamp silently" {
  nogit_copy
  VPS_MODULES=git run "$C/vps" apply
  [ "$status" -eq 0 ]
  [ ! -e "$HOME/.config/vps/applied" ]
}

audit_in() { VPS_ROOT="$R" run "$R/vps" audit --json; }
status_of() { jq -r --arg id "$1" '.results[] | select(.id==$id).status' <<<"$output"; }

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
}

@test "repo.applied warns without a stamp and after modules change" {
  audit_stubs
  make_vps_repo
  audit_in
  [ "$(status_of repo.applied)" = warn ]
  [ "$(status_of repo.clean)" = pass ]
  VPS_MODULES=git run "$R/vps" apply
  audit_in
  [ "$(status_of repo.applied)" = pass ]
  echo '# change' >>"$R/modules/65-git.sh"
  git -C "$R" commit -q -am "touch module"
  audit_in
  [ "$(status_of repo.applied)" = warn ]
  jq -e '.results[] | select(.id=="repo.applied").message | contains("modules changed since last apply")' <<<"$output"
}

@test "repo.clean warns on a dirty tree; repo.behind skips without upstream" {
  audit_stubs
  make_vps_repo
  echo "# x" >>"$R/hosts/default.env"
  audit_in
  [ "$(status_of repo.clean)" = warn ]
  [ -z "$(status_of repo.behind)" ]
}

@test "repo.behind warns when behind the last fetch; hosts.clean checks the hosts repo" {
  audit_stubs
  make_vps_repo
  O="$BATS_TEST_TMPDIR/origin.git"; A="$BATS_TEST_TMPDIR/a"
  git init -q --bare "$O"
  git -C "$R" remote add origin "$O"
  git -C "$R" push -q -u origin HEAD
  git clone -q "$O" "$A"
  push_change zz new
  git -C "$R" fetch -q
  mkdir -p "$HOME/.config/vps"
  git clone -q "$O" "$HOME/.config/vps/hosts"
  echo x >>"$HOME/.config/vps/hosts/zz"
  audit_in
  [ "$(status_of repo.behind)" = warn ]
  [ "$(status_of hosts.clean)" = warn ]
  [ "$(status_of hosts.behind)" = pass ]
  push_change zz newer
  git -C "$HOME/.config/vps/hosts" fetch -q
  audit_in
  [ "$(status_of hosts.behind)" = warn ]
}

@test "repo.fetched / hosts.fetched warn when never or long ago fetched; not on a workstation" {
  audit_stubs
  make_vps_repo
  O="$BATS_TEST_TMPDIR/origin.git"
  git init -q --bare "$O"
  git -C "$R" remote add origin "$O"
  git -C "$R" push -q -u origin HEAD
  mkdir -p "$HOME/.config/vps"
  git clone -q "$O" "$HOME/.config/vps/hosts"
  audit_in
  [ "$(status_of repo.fetched)" = warn ]
  [ "$(status_of hosts.fetched)" = warn ]   # a fresh clone has no FETCH_HEAD yet
  git -C "$R" fetch -q
  git -C "$HOME/.config/vps/hosts" fetch -q
  audit_in
  [ "$(status_of repo.fetched)" = pass ]
  [ "$(status_of hosts.fetched)" = pass ]
  touch -d '-1565 minutes' "$R/.git/FETCH_HEAD"
  audit_in
  [ "$(status_of repo.fetched)" = warn ]
  jq -e '.results[] | select(.id=="repo.fetched").message | test("vps-pull.timer")' <<<"$output"
  VPS_ROLE=workstation audit_in
  [ -z "$(status_of repo.fetched)" ]
  [ -z "$(status_of hosts.fetched)" ]
}

@test "audit emits no repo results outside a git work tree" {
  audit_stubs
  nogit_copy
  run "$C/vps" audit --json
  [ -z "$(status_of repo.clean)" ]
  [ -z "$(status_of repo.applied)" ]
}

@test "hosts sync pulls an existing hosts repo; clones from a url; needs a url otherwise" {
  make_repos
  mkdir -p "$HOME/.config/vps"
  run /code/vps hosts sync
  [ "$status" -ne 0 ]
  [[ "$output" == *"vps hosts sync <git-url>"* ]]
  run /code/vps hosts sync "$O"
  [ "$status" -eq 0 ]
  [ -d "$HOME/.config/vps/hosts/.git" ]
  push_change f1 newer
  run /code/vps hosts sync
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/.config/vps/hosts/f1")" = newer ]
  mv "$HOME/.config/vps/hosts" "$HOME/.config/vps/hosts-plain"
  mkdir -p "$HOME/.config/vps/hosts"; echo x >"$HOME/.config/vps/hosts/old.env"
  run /code/vps hosts sync "$O"
  [ "$status" -eq 0 ]
  ls -d "$HOME"/.config/vps/hosts.bak-*
  [ -d "$HOME/.config/vps/hosts/.git" ]
}

@test "vps pull never applies and exits 1 when a repo cannot be pulled" {
  make_vps_repo
  run "$R/vps" pull
  [ "$status" -eq 1 ]   # no upstream
  [ ! -e "$HOME/.config/vps/applied" ]
}

@test "repo-sync module skips on a workstation and installs units on a server" {
  stub_script bin systemctl <<'SC'
echo "$*" >>"$BATS_TEST_TMPDIR/sc.log"
SC
  VPS_ROLE=workstation run bash /code/modules/95-repo-sync.sh
  [ "$status" -eq 0 ]
  [[ "$output" == *"not a server"* ]]
  [ ! -e "$HOME/.config/systemd/user/vps-pull.timer" ]
  make_vps_repo
  git init -q "$HOME/.config/vps/hosts"
  VPS_ROOT="$R" run bash "$R/modules/95-repo-sync.sh"
  [ "$status" -eq 0 ]
  grep -q 'ExecStart=%h/.local/bin/vps pull' "$HOME/.config/systemd/user/vps-pull.service"
  grep -qx 'TimeoutStartSec=10min' "$HOME/.config/systemd/user/vps-pull.service"
  grep -qx 'Environment=GIT_TERMINAL_PROMPT=0' "$HOME/.config/systemd/user/vps-pull.service"
  [ "$(git -C "$HOME/.config/vps/hosts" config core.hooksPath)" = "$R/dotfiles/git-hooks" ]
  grep -q 'OnCalendar=hourly' "$HOME/.config/systemd/user/vps-pull.timer"
  grep -q 'RandomizedDelaySec=10m' "$HOME/.config/systemd/user/vps-pull.timer"
  grep -q 'Persistent=true' "$HOME/.config/systemd/user/vps-pull.timer"
  grep -q 'enable --now vps-pull.timer' "$BATS_TEST_TMPDIR/sc.log"
  [ "$(git -C "$R" config core.hooksPath)" = "$R/dotfiles/git-hooks" ]
}

@test "hosts sync sets the commit guard on a server clone, not on a workstation" {
  make_repos
  run /code/vps hosts sync "$O"
  [ "$status" -eq 0 ]
  [ "$(git -C "$HOME/.config/vps/hosts" config core.hooksPath)" = /code/dotfiles/git-hooks ]
  rm -rf "$HOME/.config/vps/hosts"
  VPS_ROLE=workstation run /code/vps hosts sync "$O"
  [ "$status" -eq 0 ]
  [ -d "$HOME/.config/vps/hosts/.git" ]
  [ -z "$(git -C "$HOME/.config/vps/hosts" config core.hooksPath)" ]
}

@test "hosts sync restores the old hosts dir when the clone fails" {
  mkdir -p "$HOME/.config/vps/hosts"; echo keep >"$HOME/.config/vps/hosts/old.env"
  run /code/vps hosts sync "$BATS_TEST_TMPDIR/no-such-repo.git"
  [ "$status" -ne 0 ]
  [ "$(cat "$HOME/.config/vps/hosts/old.env")" = keep ]
  [ -z "$(ls -d "$HOME"/.config/vps/hosts.bak-* 2>/dev/null)" ]
}

linger_stubs() {  # <yes|no>
  stub_script bin systemctl <<'SC'
exit 0
SC
  stub_script bin loginctl <<SC
case "\$1" in
  show-user) echo $1 ;;
  enable-linger) echo "\$*" >>"$BATS_TEST_TMPDIR/linger.log" ;;
esac
SC
  make_vps_repo
}

@test "repo-sync enables lingering when it is off" {
  linger_stubs no
  VPS_ROOT="$R" run bash "$R/modules/95-repo-sync.sh"
  [ "$status" -eq 0 ]
  grep -q "enable-linger" "$BATS_TEST_TMPDIR/linger.log"
}

@test "repo-sync leaves lingering alone when it is on" {
  linger_stubs yes
  VPS_ROOT="$R" run bash "$R/modules/95-repo-sync.sh"
  [ "$status" -eq 0 ]
  [ ! -e "$BATS_TEST_TMPDIR/linger.log" ]
}
