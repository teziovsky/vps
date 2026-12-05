#!/usr/bin/env bats

setup() {
  load helpers
  vps_test_env
  # Netid State Recv-Q Send-Q Local:Port Peer:Port
  stub_script bin ss <<'SS'
cat <<'OUT'
tcp   LISTEN 0 4096 127.0.0.1:5433        0.0.0.0:*
tcp   LISTEN 0 4096 0.0.0.0:443           0.0.0.0:*
tcp   LISTEN 0 4096 [::]:443              [::]:*
tcp   LISTEN 0 4096 *:22                  *:*
udp   UNCONN 0 0    127.0.0.53%lo:53      0.0.0.0:*
udp   UNCONN 0 0    [fe80::1%eth0]:546    [::]:*
tcp   LISTEN 0 4096 [::ffff:127.0.0.1]:9000 [::]:*
tcp   LISTEN 0 4096 [::1]:631             [::]:*
tcp   LISTEN 0 4096 100.101.102.103:22    0.0.0.0:*
tcp   LISTEN 0 4096 [fd7a:115c:a1e0::1]:22 [::]:*
tcp   LISTEN 0 4096 [fd7a:115c:a1e0::1%tailscale0]:2222 [::]:*
tcp   LISTEN 0 4096 10.1.2.3:80           0.0.0.0:*
tcp   LISTEN 0 4096 [2001:db8::1]:8080    [::]:*
udp   UNCONN 0 0    0.0.0.0:41641         0.0.0.0:*
OUT
SS
  source /code/lib/common.sh
  source /code/lib/audit.sh
  source /code/lib/ports.sh
}

@test "loopback and tailscale-scoped addresses excluded" {
  run public_ports
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'tcp/22\ntcp/443\ntcp/80\ntcp/8080\nudp/41641')" ]
}

@test "public_listeners keeps specific addresses, drops excluded ones" {
  run public_listeners
  [[ "$output" == *$'tcp/80\t10.1.2.3'* ]]
  [[ "$output" == *$'tcp/8080\t2001:db8::1'* ]]
  [[ "$output" == *$'tcp/443\t*'* ]]
  [[ "$output" != *5433* && "$output" != *9000* && "$output" != *100.101* && "$output" != *fd7a* && "$output" != *546* ]]
}

@test "no ss prints nothing" {
  rm "$BATS_TEST_TMPDIR/bin/ss"
  PATH="$BATS_TEST_TMPDIR/bin:/usr/bin:/bin"
  run public_ports
  [ -z "$output" ]
}

@test "vps ports prints a table with expected and UNEXPECTED" {
  run bash -c 'source /code/lib/common.sh; source /code/lib/ports.sh; PORTS_EXPECTED="tcp/22 tcp/443"; cmd_ports'
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"tcp/443"*"expected"* ]]
  [[ "$output" =~ tcp/8080.*UNEXPECTED ]]
  [[ "$output" =~ tcp/80[[:space:]]+10\.1\.2\.3[[:space:]]+UNEXPECTED ]]
}

run_audit() { run /code/vps audit --json; }
status_of() { jq -r --arg id "$1" '.results[] | select(.id==$id).status' <<<"$output"; }
msg_of() { jq -r --arg id "$1" '.results[] | select(.id==$id).message' <<<"$output"; }

@test "unexpected port warns" {
  mkdir -p "$XDG_CONFIG_HOME/vps"
  echo 'PORTS_EXPECTED="tcp/22 tcp/443"' >"$XDG_CONFIG_HOME/vps/local.env"
  run_audit
  [ "$(status_of ports.unexpected)" = warn ]
  [[ "$(msg_of ports.unexpected)" == "unexpected: tcp/80 tcp/8080 udp/41641" ]]
}

@test "all expected passes" {
  mkdir -p "$XDG_CONFIG_HOME/vps"
  echo 'PORTS_EXPECTED="tcp/22 tcp/443 tcp/80 tcp/8080 udp/41641"' >"$XDG_CONFIG_HOME/vps/local.env"
  run_audit
  [ "$(status_of ports.unexpected)" = pass ]
  [ "$(msg_of ports.unexpected)" = "all public ports expected" ]
}

@test "empty PORTS_EXPECTED warns and lists the ports" {
  mkdir -p "$XDG_CONFIG_HOME/vps"
  echo 'PORTS_EXPECTED=""' >"$XDG_CONFIG_HOME/vps/local.env"
  run_audit
  [ "$(status_of ports.unexpected)" = warn ]
  [[ "$(msg_of ports.unexpected)" == "no PORTS_EXPECTED set: tcp/22 tcp/443"* ]]
}

@test "no listening ports passes" {
  stub bin ss 0
  mkdir -p "$XDG_CONFIG_HOME/vps"
  echo 'PORTS_EXPECTED=""' >"$XDG_CONFIG_HOME/vps/local.env"
  run_audit
  [ "$(status_of ports.unexpected)" = pass ]
}

@test "no ss gives no result" {
  rm "$BATS_TEST_TMPDIR/bin/ss"
  PATH="$BATS_TEST_TMPDIR/bin:/usr/bin:/bin" run /code/vps audit --json
  [ -z "$(status_of ports.unexpected)" ]
}
