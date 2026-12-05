#!/usr/bin/env bats

setup() {
  load helpers
  vps_test_env
}

@test "effective_modules drops sysctl and adds lxc-units on lxc" {
  load_lib
  VPS_VIRT=lxc MODULES="base sysctl docker"
  run effective_modules
  [ "$status" -eq 0 ]
  [ "$(echo $output | tr ' ' '\n' | sort | tr '\n' ' ')" = "base docker lxc-units " ]
}

@test "effective_modules unchanged on bare metal" {
  load_lib
  VPS_VIRT=none MODULES="base sysctl docker"
  run effective_modules
  [ "$status" -eq 0 ]
  [ "$output" = "base sysctl docker" ]
}

@test "apply --dry-run shows skipped reason" {
  VPS_VIRT=lxc VPS_MODULES="base sysctl" run /code/vps apply --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *sysctl* ]]
  [[ "$output" == *"read-only in LXC"* ]]
  [[ "$output" == *lxc-units* ]]
}

@test "explicit unsupported module is skipped with a warning" {
  VPS_VIRT=lxc run /code/vps apply --dry-run sysctl
  [ "$status" -eq 0 ]
  [[ "$output" == *"skipped: sysctl (sysctl is read-only in LXC)"* ]]
}

@test "vps list marks unsupported" {
  VPS_VIRT=lxc VPS_MODULES="base sysctl" run /code/vps list
  [ "$status" -eq 0 ]
  [[ "$output" == *"  sysctl         skip (sysctl is read-only in LXC)"* ]]
  [[ "$output" == *"  lxc-units      on"* ]]
}

@test "lxc-units masks xfs_scrub_all on lxc" {
  stub bin systemd-detect-virt 0 lxc
  stub_script bin systemctl <<SC
echo "\$*" >>"$BATS_TEST_TMPDIR/systemctl.log"
SC
  run /code/modules/45-lxc-units.sh
  [ "$status" -eq 0 ]
  grep -q '^mask .*xfs_scrub_all.timer xfs_scrub_all.service' "$BATS_TEST_TMPDIR/systemctl.log"
}

@test "auto-updates keeps needrestart away from xfs_scrub" {
  grep -q '^\$nrconf{override_rc}->{qr(^xfs_scrub)} = 0;$' /code/modules/40-auto-updates.sh
}
