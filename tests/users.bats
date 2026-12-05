#!/usr/bin/env bats

setup() {
  load helpers
  vps_test_env
  export USER=tester
  T="$BATS_TEST_TMPDIR"
  LOG="$T/cmd.log"; : >"$LOG"
  export T LOG
  mkdir -p "$T/homes"
  # passwd db: name:x:uid:gid:gecos:home:shell
  cat >"$T/passwd" <<PW
root:x:0:0:root:/root:/bin/bash
tester:x:1000:1000::$T/homes/tester:/bin/bash
alice:x:1001:1001::$T/homes/alice:/bin/bash
bob:x:1002:1002::$T/homes/bob:/bin/bash
svc:x:1003:1003::$T/homes/svc:/usr/sbin/nologin
daemon:x:1:1::/usr/sbin:/usr/sbin/nologin
nobody:x:65534:65534::/nonexistent:/usr/sbin/nologin
PW
  printf '%s\n' "alice sudo docker" "bob" "tester sudo" >"$T/groups"
  stub_script bin getent <<'EOF2'
echo "getent $*" >>"$LOG"
case "$1" in
  passwd) if [[ -n "${2:-}" ]]; then grep "^$2:" "$T/passwd"; else cat "$T/passwd"; fi ;;
  group) [[ -f "$T/nodocker" && "$2" == docker ]] && exit 2; echo "$2:x:999:" ;;
esac
EOF2
  stub_script bin id <<'EOF2'
if [[ "$1" == -nG ]]; then
  while read -r n g; do [[ "$n" == "$2" ]] && echo "$n $g"; done <"$T/groups"
  exit 0
fi
exec /usr/bin/id "$@"
EOF2
  for c in usermod chsh deluser; do
    stub_script bin "$c" <<'EOF2'
echo "$(basename "$0") $*" >>"$LOG"
EOF2
  done
  stub_script bin adduser <<'EOF2'
echo "adduser $*" >>"$LOG"
n="${!#}"
mkdir -p "$T/homes/$n"
echo "$n:x:1100:1100::$T/homes/$n:/bin/bash" >>"$T/passwd"
EOF2
  # install without -o/-g (tests are not root), still logs the real argv
  stub_script bin install <<'EOF2'
echo "install $*" >>"$LOG"
a=()
while (($#)); do case "$1" in -o|-g) shift 2 ;; *) a+=("$1"); shift ;; esac; done
exec /usr/bin/install "${a[@]}"
EOF2
  stub_script sbin passwd <<'EOF2'
echo "passwd $*" >>"$LOG"
n="$2"; st=P; [[ -f "$T/locked.$n" ]] && st=L
echo "$n $st 2024-01-01 0 99999 7 -1"
EOF2
  ssh-keygen -q -t ed25519 -N '' -C "test-a" -f "$T/ka"
  cat "$T/ka.pub" >"$T/served"
  stub_script bin curl <<EOF2
cat "$T/served"
EOF2
  # the invoking user's own profile keys must never reach other users
  mkdir -p "$HOME/.config/vps/hosts"
  ssh-keygen -q -t ed25519 -N '' -C "test-main" -f "$T/kmain"
  cat "$T/kmain.pub" >"$HOME/.config/vps/hosts/default.keys"
}

@test "user add runs adduser and keys_sync" {
  run /code/vps user add carol --keys-url https://example.invalid/keys
  [ "$status" -eq 0 ]
  grep -qx "adduser --disabled-password --gecos  carol" "$LOG"
  f="$T/homes/carol/.ssh/authorized_keys"
  [ -f "$f" ]
  grep -qF "$(awk '{print $2}' "$T/ka.pub")" "$f"
  ! grep -qF "$(awk '{print $2}' "$T/kmain.pub")" "$f"
  [[ "$output" == *"add carol to SSH_ALLOW_USERS in the host profile, then vps apply ssh-harden"* ]]
  grep -q "^install -d -o carol -g carol -m 700 $T/homes/carol/.ssh" "$LOG"
}

@test "user add --sudo --docker adds groups" {
  run /code/vps user add carol --sudo --docker --keys-url x
  [ "$status" -eq 0 ]
  grep -qx "usermod -aG sudo carol" "$LOG"
  grep -qx "usermod -aG docker carol" "$LOG"
}

@test "user add --docker warns when there is no docker group" {
  touch "$T/nodocker"
  run /code/vps user add carol --docker --keys-url x
  [ "$status" -eq 0 ]
  ! grep -q "usermod -aG docker" "$LOG"
  [[ "$output" == *docker* ]]
}

@test "user add without keys-url warns and installs no keys" {
  run /code/vps user add carol
  [ "$status" -eq 0 ]
  [[ "$output" == *"no keys installed; carol cannot log in over SSH yet"* ]]
  [ ! -e "$T/homes/carol/.ssh/authorized_keys" ]
}

@test "user add keeps the user but fails when keys cannot be fetched" {
  stub bin curl 22
  run /code/vps user add carol --keys-url https://example.invalid/keys
  [ "$status" -eq 1 ]
  grep -q "^adduser" "$LOG"
  ! grep -q "^deluser" "$LOG"
  [ ! -e "$T/homes/carol/.ssh/authorized_keys" ]
}

@test "user add rejects bad names and existing users" {
  run /code/vps user add 'Bad Name'
  [ "$status" -eq 2 ]
  run /code/vps user add -x
  [ "$status" -eq 2 ]
  run /code/vps user add alice
  [ "$status" -ne 0 ]
  ! grep -q "^adduser" "$LOG"
}

@test "user lock refuses current user" {
  run /code/vps user lock tester
  [ "$status" -eq 2 ]
  ! grep -qE "^(usermod|chsh)" "$LOG"
}

@test "user lock refuses the sudo-invoking user even when USER is root" {
  USER=root SUDO_USER=alice run /code/vps user lock alice
  [ "$status" -eq 2 ]
  [[ "$output" == *"refusing to touch alice"* ]]
  VPS_USER=bob run /code/vps user lock bob
  [ "$status" -eq 2 ]
  ! grep -qE "^(usermod|chsh)" "$LOG"
}

@test "user lock and remove refuse root, low uids, nobody and unknown users" {
  for n in root daemon nobody nobody_x; do
    run /code/vps user lock "$n"
    [ "$status" -eq 2 ]
    run /code/vps user remove "$n" --yes
    [ "$status" -eq 2 ]
  done
  ! grep -qE "^(usermod|chsh|deluser)" "$LOG"
}

@test "user lock locks and sets nologin shell" {
  run /code/vps user lock alice
  [ "$status" -eq 0 ]
  grep -qx "usermod -L -e 1 alice" "$LOG"
  grep -qx "chsh -s /usr/sbin/nologin alice" "$LOG"
}

@test "user remove asks without --yes and no tty" {
  run /code/vps user remove alice </dev/null
  [ "$status" -ne 0 ]
  ! grep -q "^deluser" "$LOG"
}

@test "user remove --yes deletes; --purge removes the home" {
  run /code/vps user remove alice --yes
  [ "$status" -eq 0 ]
  grep -qx "deluser alice" "$LOG"
  run /code/vps user remove bob --purge --yes
  [ "$status" -eq 0 ]
  grep -qx "deluser --remove-home bob" "$LOG"
}

@test "user list parses getent output" {
  mkdir -p "$T/homes/alice/.ssh"
  { cat "$T/ka.pub"; echo "# comment"; echo "garbage"; } >"$T/homes/alice/.ssh/authorized_keys"
  touch "$T/locked.bob"
  run /code/vps user list
  [ "$status" -eq 0 ]
  [[ "$output" == *alice*y*y*n*1* ]]
  [[ "$output" == *bob*n*n*y* ]]
  [[ "$output" != *svc* ]]
  [[ "$output" != *daemon* ]]
  [[ "$output" != *nobody* ]]
  [[ "$output" != *root* ]]
}

@test "user list shows ? when privilege or files are unavailable" {
  FAKE_SUDO=deny run /code/vps user list
  [ "$status" -eq 0 ]
  line="$(grep '^bob' <<<"$output")"
  [[ "$line" == *'?'* ]]
}

@test "user with no or unknown subcommand is a usage error" {
  run /code/vps user
  [ "$status" -eq 2 ]
  run /code/vps user frob
  [ "$status" -eq 2 ]
}
