# shellcheck shell=bash
# Listening-port inventory: `vps ports` and the ports.unexpected audit check. Source it; never run it.

# public_listeners: "proto/port<TAB>address" per listener from `ss -tulnH`, sorted, unique.
# Not public (dropped): 127.0.0.0/8, ::1, ::ffff:127.*, fe80::/10, %lo, and Tailscale-scoped
# addresses (100.64.0.0/10, fd7a:115c:a1e0::/48, %tailscale0). Wildcards print as "*".
# Other specific addresses are kept. Prints nothing when ss is missing.
public_listeners() {
  command -v ss >/dev/null 2>&1 || return 0
  { ss -tulnH 2>/dev/null || true; } | awk '
    {
      proto = $1; local = $5
      i = match(local, /:[^:]*$/)               # split on the LAST colon
      if (!i) next
      host = substr(local, 1, i - 1); port = substr(local, i + 1)
      gsub(/^\[|\]$/, "", host)
      h = tolower(host)
      if (h ~ /%(lo|tailscale0)$/) next
      if (h ~ /^127\./ || h == "::1" || h ~ /^::ffff:127\./) next
      if (h ~ /^fe[89ab][0-9a-f]:/) next
      if (h ~ /^fd7a:115c:a1e0:/) next
      if (h ~ /^100\.[0-9]+\./) { split(h, o, "."); if (o[2] + 0 >= 64 && o[2] + 0 <= 127) next }
      if (h == "" || h == "*" || h == "0.0.0.0" || h == "::") host = "*"
      if (port !~ /^[0-9]+$/) next
      print proto "/" port "\t" host
    }' | sort -u
}

# public_ports: one proto/port per line, sorted, unique (IPv4 and IPv6 collapse).
public_ports() { public_listeners | cut -f1 | sort -u; }

ports_is_expected() {
  local p
  for p in ${PORTS_EXPECTED:-}; do [[ "$p" == "$1" ]] && return 0; done
  return 1
}

# vps ports: proto/port, addresses, expected|UNEXPECTED
cmd_ports() {
  local rows="" pp addrs state
  command -v ss >/dev/null 2>&1 || die "ports: ss not found"
  while IFS= read -r pp; do
    addrs="$(public_listeners | awk -F'\t' -v p="$pp" '$1 == p {print $2}' | paste -sd, -)"
    if ports_is_expected "$pp"; then state=expected; else state=UNEXPECTED; fi
    rows+="${pp}"$'\t'"${addrs}"$'\t'"${state}"$'\n'
  done < <(public_ports)
  { printf 'PORT\tADDRESSES\tSTATUS\n'; printf '%s' "$rows"; } |
    awk -F'\t' '{ r[NR] = $0; for (i = 1; i <= 3; i++) if (length($i) > w[i]) w[i] = length($i) }
      END { for (n = 1; n <= NR; n++) { split(r[n], f, "\t"); printf "%-*s  %-*s  %s\n", w[1], f[1], w[2], f[2], f[3] } }'
}

audit_ports() {
  command -v ss >/dev/null 2>&1 || return 0
  local ports unexpected="" p
  ports="$(public_ports | paste -sd' ' -)"
  if [[ -z "$ports" ]]; then audit_result pass ports.unexpected "no public listening ports"; return; fi
  if [[ -z "${PORTS_EXPECTED:-}" ]]; then
    audit_result warn ports.unexpected "no PORTS_EXPECTED set: $ports"; return
  fi
  for p in $ports; do ports_is_expected "$p" || unexpected+="${unexpected:+ }$p"; done
  if [[ -n "$unexpected" ]]; then audit_result warn ports.unexpected "unexpected: $unexpected"
  else audit_result pass ports.unexpected "all public ports expected"; fi
}
