#!/usr/bin/env bats

setup() {
  load helpers
  vps_test_env
}

@test "vps help lists commands" {
  run /code/vps help
  [ "$status" -eq 0 ]
  [[ "$output" == *audit* ]]
  [[ "$output" == *apply* ]]
}

@test "vps help mentions every command" {
  run /code/vps help
  [ "$status" -eq 0 ]
  local c
  for c in apply audit update pull hosts reboot links list profile init keys user status ports doctor push -H; do
    [[ "$output" == *"$c"* ]] || { echo "missing in help: $c"; return 1; }
  done
}

@test "vps help fits in 100 columns" {
  run /code/vps help
  [ "$status" -eq 0 ]
  local line
  while IFS= read -r line; do
    ((${#line} <= 100)) || { echo "too wide: $line"; return 1; }
  done <<<"$output"
}

@test "shellcheck is clean" {
  run shellcheck -x -S warning /code/vps /code/bootstrap.sh /code/lib/*.sh /code/modules/*.sh
  echo "$output"
  [ "$status" -eq 0 ]
}
