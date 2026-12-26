#!/usr/bin/env bats

setup() {
  load helpers
  vps_test_env
}

@test "openbot-firewall is off by default" {
  run /code/vps list
  [ "$status" -eq 0 ]
  [[ "$output" == *"  openbot-firewall off"* ]]
}

@test "openbot-firewall only ever matches the OpenBot bridges" {
  f=/code/modules/85-openbot-firewall.sh
  bash -n "$f"
  [ "$(grep -cE ' drop$' "$f")" -eq 5 ]
  [ "$(grep -cE '^ +iifname "br-openbot(-apps)?" .*drop$' "$f")" -eq 5 ]
}
