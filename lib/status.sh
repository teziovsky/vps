# shellcheck shell=bash
# `vps status`: a read-only summary. No root, no network; anything unavailable shows as - or null.
# Source it after lib/audit.sh (it reuses the probe_* functions) and lib/sync.sh.

status_distro() {
  ( . /etc/os-release 2>/dev/null && echo "${PRETTY_NAME:-${NAME:-}}" ) || true
}

status_uptime() { uptime -p 2>/dev/null | sed 's/^up //' || true; }

status_load() {
  local l
  l="$(cut -d' ' -f1-3 /proc/loadavg 2>/dev/null)" || l=""
  [[ -n "$l" ]] || l="$(uptime 2>/dev/null | sed -n 's/.*load averages\?: *//p' | tr -d ',' || true)"
  echo "$l"
}

# "<used>M/<total>M" from free -m.
status_mem() {
  free -m 2>/dev/null | awk '/^Mem:/ {print $3 "M/" $2 "M"}' || true
}

# "<running> <unhealthy>" or nothing when docker is missing or unreachable.
status_containers() {
  local t=""
  have timeout && t="timeout 5"
  have docker && $t docker info >/dev/null 2>&1 || return 0
  local run bad
  run="$($t docker ps --format '{{.Names}}' 2>/dev/null | grep -c . || true)"
  bad="$($t docker ps --filter health=unhealthy --format '{{.Names}}' 2>/dev/null | grep -c . || true)"
  echo "$run $bad"
}

cmd_status() {
  local arg json=0
  for arg in "$@"; do
    case "$arg" in
      --json) json=1 ;;
      *) die "status: unknown option $arg" ;;
    esac
  done

  local host distro up load mem disk cont crun cbad upd utotal usec reb dir age
  local rstate="" rbehind="" applied=""
  host="$(hostname)"; distro="$(status_distro)"; up="$(status_uptime)"
  load="$(status_load)"; mem="$(status_mem)"
  disk="$(probe_disk_pct || true)"; [[ -n "$disk" ]] && disk="$disk%"
  cont="$(status_containers)"; crun="" cbad=""; [[ -z "$cont" ]] || read -r crun cbad <<<"$cont"
  upd="$(have apt-get && probe_updates || true)"; utotal="" usec=""; [[ -z "$upd" ]] || read -r utotal usec <<<"$upd"
  reb="$(probe_reboot_days)"
  if is_git_repo "$VPS_ROOT"; then
    read -r rstate _ rbehind <<<"$(repo_state "$VPS_ROOT")"
    applied="$(probe_applied)"
  fi

  # backup: tab-separated "<dir>\t<hours or empty>" lines
  local backups=""
  # shellcheck disable=SC2086  # BACKUP_PATH is space-separated on purpose
  for dir in ${BACKUP_PATH:-}; do
    age="$(probe_backup_age "$dir")"
    backups="${backups}${dir}"$'\t'"${age}"$'\n'
  done

  if ((json)); then
    jq -n --arg host "$host" --arg profile "$VPS_PROFILE" --arg virt "${VPS_VIRT:-none}" \
      --arg distro "$distro" --arg uptime "$up" --arg load "$load" --arg mem "$mem" --arg disk "$disk" \
      --arg crun "$crun" --arg cbad "$cbad" --arg utotal "$utotal" --arg usec "$usec" --arg reb "$reb" \
      --arg backups "$backups" --arg rstate "$rstate" --arg rbehind "$rbehind" --arg applied "$applied" '
      def s: if . == "" then null else . end;
      def n: if . == "" then null else tonumber end;
      {host: $host, profile: $profile, virt: $virt, distro: ($distro | s), uptime: ($uptime | s),
       load: ($load | s), mem: ($mem | s), disk: ($disk | s),
       containers: (if $crun == "" then null else {running: ($crun | tonumber), unhealthy: ($cbad | tonumber)} end),
       updates: (if $utotal == "" then null else {total: ($utotal | tonumber), security: ($usec | tonumber)} end),
       reboot: (if $reb == "" then {pending: false, days: null} else {pending: true, days: ($reb | tonumber)} end),
       backup: ($backups | split("\n") | map(select(length > 0) | split("\t") | {path: .[0], age_hours: ((.[1] // "") | n)})),
       repo: (if $rstate == "" then null else {state: $rstate, behind: ($rbehind | n), applied: ($applied | s)} end)}'
    return 0
  fi

  local v
  row() { printf '%-11s %s\n' "$1" "${2:--}"; }
  row host "$host"; row profile "$VPS_PROFILE"; row virt "${VPS_VIRT:-none}"; row distro "$distro"
  row uptime "$up"; row load "$load"; row mem "$mem"; row disk "$disk"
  if [[ -z "$crun" ]]; then row containers -; else row containers "$crun running, $cbad unhealthy"; fi
  if [[ -z "$utotal" ]]; then row updates '?'; else row updates "$utotal ($usec security)"; fi
  if [[ -z "$reb" ]]; then row reboot none; else row reboot "pending $reb days"; fi
  if [[ -z "$backups" ]]; then row backup "not configured"
  else
    while IFS=$'\t' read -r dir age; do
      [[ -n "$dir" ]] || continue
      v="-"; [[ -z "$age" ]] || v="${age}h"
      row backup "$dir  $v"
    done <<<"$backups"
  fi
  if [[ -z "$rstate" ]]; then row repo -
  else
    v="$rstate, behind $rbehind"
    case "$applied" in current) v="$v, applied yes" ;; *) v="$v, applied no" ;; esac
    row repo "$v"
  fi
}
