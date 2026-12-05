#!/usr/bin/env bats

setup() {
  load helpers
  vps_test_env
  load_lib
}

@test "sbin_path finds stub in VPS_SBIN_DIRS" {
  stub sbin sshd 0
  run sbin_path sshd
  [ "$status" -eq 0 ]
  [ "$output" = "$BATS_TEST_TMPDIR/sbin/sshd" ]
}

@test "sbin_path fails for missing" {
  run sbin_path no-such-tool
  [ "$status" -eq 1 ]
}

@test "root_read returns 77 when sudo denies" {
  stub sbin sshd 0 x
  FAKE_SUDO=deny run root_read "$BATS_TEST_TMPDIR/sbin/sshd"
  [ "$status" -eq 77 ]
}

@test "root_read passes output and status when allowed" {
  stub sbin sshd 3 hi
  run root_read "$BATS_TEST_TMPDIR/sbin/sshd"
  [ "$status" -eq 3 ]
  [ "$output" = hi ]
}

@test "VPS_VIRT honours preset" {
  VPS_VIRT=lxc
  load_profile
  [ "$VPS_VIRT" = lxc ]
  is_lxc
}

@test "VPS_VIRT falls back to none when detection fails" {
  unset VPS_VIRT
  stub bin systemd-detect-virt 1 none
  load_profile
  [ "$VPS_VIRT" = none ]
  ! is_lxc
}

@test "write_root_file: 0 when written, 1 when unchanged, 2 when install fails" {
  dest="$BATS_TEST_TMPDIR/etc/x.conf"
  run write_root_file "$dest" 644 <<<"a"
  [ "$status" -eq 0 ]
  [[ "$output" == *"wrote $dest"* ]]
  run write_root_file "$dest" 644 <<<"a"
  [ "$status" -eq 1 ]
  VPS_ROOT_OWNER=nosuchuser-vps run write_root_file "$dest" 644 <<<"b"
  [ "$status" -eq 2 ]
  [[ "$output" != *"wrote"* ]]
  [ "$(cat "$dest")" = a ]
}
