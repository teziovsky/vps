#!/usr/bin/env bats
# 75-browser-libs: what headless Chromium needs from the system.

setup() {
  load helpers
  vps_test_env
  export LOG="$BATS_TEST_TMPDIR/calls.log"
  : >"$LOG"
  stub bin dpkg 1
  stub bin apt-cache 0
  stub_script bin apt-get <<'SH'
echo "apt-get $*" >>"$LOG"
SH
}

@test "browser-libs installs the libraries and a font" {
  run /code/modules/75-browser-libs.sh
  [ "$status" -eq 0 ]
  grep -q '^apt-get install .*libnss3 .*libgbm1 .*libasound2t64 fonts-dejavu-core$' "$LOG"
}

@test "browser-libs does nothing when everything is installed" {
  stub bin dpkg 0
  run /code/modules/75-browser-libs.sh
  [ "$status" -eq 0 ]
  [ ! -s "$LOG" ]
}

@test "browser-libs installs only what is missing" {
  stub_script bin dpkg <<'SH'
[[ "$2" != libgbm1 ]]
SH
  run /code/modules/75-browser-libs.sh
  [ "$status" -eq 0 ]
  grep -q '^apt-get install .* libgbm1$' "$LOG"
  ! grep -q libnss3 "$LOG"
}

@test "browser-libs uses the names without t64 on an older release" {
  stub_script bin apt-cache <<'SH'
[[ "$2" != *t64 ]]
SH
  run /code/modules/75-browser-libs.sh
  [ "$status" -eq 0 ]
  grep -q '^apt-get install .*libasound2 ' "$LOG"
  ! grep -q t64 "$LOG"
}

@test "no shipped profile enables browser-libs" {
  local p
  for p in default full minimal; do
    VPS_PROFILE=$p run /code/vps list
    [ "$status" -eq 0 ]
    ! grep -Eq '^  browser-libs +on' <<<"$output" || { echo "on in $p"; return 1; }
  done
}
