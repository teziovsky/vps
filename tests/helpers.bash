# Shared bats helpers. Usage: load helpers   (then call vps_test_env in setup)

# Isolated environment: fake HOME, stub bin/sbin dirs, sudo stub.
vps_test_env() {
  mkdir -p "$BATS_TEST_TMPDIR"/{home,bin,sbin}
  export HOME="$BATS_TEST_TMPDIR/home"
  export XDG_CONFIG_HOME="$HOME/.config"
  export VPS_ROOT=/code
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
  export VPS_SBIN_DIRS="$BATS_TEST_TMPDIR/sbin"
  export VPS_VIRT=none
  export VPS_PROFILE=default
  VPS_ROOT_OWNER="$(id -un)"; export VPS_ROOT_OWNER
  VPS_ROOT_GROUP="$(id -gn)"; export VPS_ROOT_GROUP
  stub_script bin sudo <<'SUDO'
if [[ "${FAKE_SUDO:-allow}" == deny ]]; then
  echo "sudo: a password is required" >&2
  exit 1
fi
while [[ "${1:-}" == -* ]]; do
  case "$1" in -u|-g) shift 2 ;; *) shift ;; esac
done
exec "$@"
SUDO
}

# stub <bin|sbin> <name> <exit> [stdout]
stub() {
  local dir="$1" name="$2" code="$3" out="${4-}"
  {
    echo '#!/usr/bin/env bash'
    [[ -n "$out" ]] && printf 'printf "%%s\\n" %q\n' "$out"
    echo "exit $code"
  } >"$BATS_TEST_TMPDIR/$dir/$name"
  chmod +x "$BATS_TEST_TMPDIR/$dir/$name"
}

# stub_script <bin|sbin> <name> <<'EOF' ... EOF   (body on stdin)
stub_script() {
  local dir="$1" name="$2" f="$BATS_TEST_TMPDIR/$1/$2"
  { echo '#!/usr/bin/env bash'; cat; } >"$f"
  chmod +x "$f"
}

# Source the shared library into the test shell.
load_lib() {
  # shellcheck disable=SC1091
  source /code/lib/common.sh
}
