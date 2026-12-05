# shellcheck shell=bash
# Audit: three-state results (pass|fail|warn|unknown), text or --json. Source it; never run it.
# Later tasks add checks by appending a call to audit_run_checks.

AUDIT_JSON=0
AUDIT_LINES=""
AUDIT_PASS=0 AUDIT_FAIL=0 AUDIT_WARN=0 AUDIT_UNKNOWN=0

# audit_result <pass|fail|warn|unknown> <id> <message>
audit_result() {
  local status="$1" id="$2" msg="$3" colour=""
  msg="${msg//$'\t'/ }"; msg="${msg//$'\n'/ }"   # results are tab/newline-encoded
  case "$status" in
    pass) AUDIT_PASS=$((AUDIT_PASS + 1)); colour=32 ;;
    fail) AUDIT_FAIL=$((AUDIT_FAIL + 1)); colour=31 ;;
    warn) AUDIT_WARN=$((AUDIT_WARN + 1)); colour=33 ;;
    unknown) AUDIT_UNKNOWN=$((AUDIT_UNKNOWN + 1)); colour=36 ;;
    *) die "audit_result: bad status '$status'" ;;
  esac
  AUDIT_LINES="${AUDIT_LINES}${id}"$'\t'"${status}"$'\t'"${msg}"$'\n'
  ((AUDIT_JSON)) && return 0
  if [[ -t 1 ]]; then
    printf '  \033[%sm%-7s\033[0m %s\n' "$colour" "$status" "$msg"
  else
    printf '  %-7s %s\n' "$status" "$msg"
  fi
}

# audit_check <module> <id> <desc> <fn> [args...]
# fn status: 0 pass, 77 unknown (no privilege), anything else fail (warn when the module is off).
audit_check() {
  local mod="$1" id="$2" desc="$3" rc=0
  shift 3
  "$@" >/dev/null 2>&1 || rc=$?
  if ((rc == 0)); then audit_result pass "$id" "$desc"
  elif ((rc == 77)); then audit_result unknown "$id" "$desc (needs sudo: run 'vps apply sudo')"
  elif module_enabled "$mod"; then audit_result fail "$id" "$desc"
  else audit_result warn "$id" "$desc (module $mod is off)"; fi
}

# ---- individual checks -----------------------------------------------------
# Capture first: `sshd -T | grep -q` dies of SIGPIPE under pipefail.
audit_sshd_is() {
  local bin cfg rc=0
  bin="$(sbin_path sshd)" || return 1
  cfg="$(root_read "$bin" -T 2>/dev/null)" || rc=$?
  ((rc == 0)) || { ((rc == 77)) && return 77; return 1; }
  grep -qix "$1 $2" <<<"$cfg"
}

audit_ufw_active() {
  local bin out rc=0
  bin="$(sbin_path ufw)" || return 1
  out="$(root_read "$bin" status 2>/dev/null)" || rc=$?
  ((rc == 0)) || { ((rc == 77)) && return 77; return 1; }
  grep -q "Status: active" <<<"$out"
}

audit_clock_synced() { [[ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" == yes ]]; }

# ---- probes: compute a value, print nothing else; shared by audit and `vps status` --------------
# probe_updates: "<total> <security>" from an apt simulation (no root, no network).
probe_updates() {
  local sim pending sec
  sim="$(apt-get -s full-upgrade 2>/dev/null | grep '^Inst' || true)"
  pending="$(grep -c . <<<"$sim" || true)"
  sec="$(grep -Ec -- '-security|Debian-Security' <<<"$sim" || true)"
  echo "$pending $sec"
}

# probe_reboot_days: days since the reboot-required flag appeared; nothing when no reboot is pending.
probe_reboot_days() {
  local f="${VPS_REBOOT_FILE:-/var/run/reboot-required}" mt
  [[ -f "$f" ]] || return 0
  mt="$(stat -c %Y "$f" 2>/dev/null || echo 0)"
  echo $((($(date +%s) - mt) / 86400))
}

# probe_upgrade_hours: whole hours the oldest running unattended-upgrade has been at it;
# nothing when none runs. (unattended-upgrade-shutdown is a different, long-lived process.)
probe_upgrade_hours() {
  local s
  s="$(ps -eo etimes=,args= 2>/dev/null \
    | awk '{e = $1; $1 = ""} $0 ~ /\/unattended-upgrade( |$)/ {print e}' | sort -n | tail -1 || true)"
  [[ -n "$s" ]] || return 0
  echo $((s / 3600))
}

# probe_disk_pct: root filesystem use, digits only.
probe_disk_pct() { df --output=pcent / 2>/dev/null | tail -1 | tr -dc 0-9; }

# probe_backup_age <dir>: age in whole hours of the newest file; nothing when there is none.
probe_backup_age() {
  local newest
  newest="$(find "$1" -type f -printf '%T@\n' 2>/dev/null | sort -n | tail -1 || true)"
  [[ -n "$newest" ]] || return 0
  echo $(( ($(date +%s) - ${newest%.*}) / 3600 ))
}

# probe_applied: never | current | changed, comparing the applied stamp with HEAD.
probe_applied() {
  local stamp="$VPS_STATE_DIR/applied"
  if [[ ! -f "$stamp" ]]; then echo never
  elif git -C "$VPS_ROOT" diff --quiet "$(cat "$stamp")" HEAD -- modules lib hosts 2>/dev/null; then echo current
  else echo changed; fi
}

audit_updates() {
  local pending sec
  read -r pending sec <<<"$(probe_updates)"
  if ((sec > 0)); then audit_result fail updates.security "$sec security updates pending (vps update)"
  else audit_result pass updates.security "no security updates pending"; fi
  if ((pending - sec > 0)); then audit_result warn updates.pending "$((pending - sec)) updates pending (vps update)"
  else audit_result pass updates.pending "no pending updates"; fi
}

# A hung unattended-upgrade holds the dpkg lock: every later apt run fails until it is killed.
audit_upgrade_stuck() {
  local h limit="${UPGRADE_STUCK_HOURS:-6}"
  h="$(probe_upgrade_hours)"
  if [[ -z "$h" ]]; then audit_result pass updates.stuck "no unattended-upgrade hanging"
  elif ((h >= limit)); then
    audit_result fail updates.stuck "unattended-upgrade running for ${h}h and holding the apt lock (systemctl list-jobs)"
  else audit_result pass updates.stuck "unattended-upgrade running (${h}h)"; fi
}

# apt-daily / apt-daily-upgrade must have last run successfully (no root needed).
audit_apt_daily() {
  local u r
  for u in apt-daily.service apt-daily-upgrade.service; do
    r="$(systemctl show -p Result --value "$u" 2>/dev/null || true)"
    [[ "$r" == success ]] || return 1
  done
}

# The upgrade timer must have fired within the last 48 h.
audit_apt_last_run() {
  local t ts msg="apt-daily-upgrade ran in the last 48h"
  t="$(systemctl show -p LastTriggerUSec --value apt-daily-upgrade.timer 2>/dev/null || true)"
  if [[ -z "$t" || "$t" == n/a ]]; then audit_result warn apt.last-run "apt-daily-upgrade has never run"; return; fi
  ts="$(date -d "$t" +%s 2>/dev/null)" || { audit_result warn apt.last-run "cannot parse apt-daily-upgrade last run: $t"; return; }
  if (($(date +%s) - ts > 48 * 3600)); then audit_result warn apt.last-run "apt-daily-upgrade last ran $t (over 48h ago)"
  else audit_result pass apt.last-run "$msg"; fi
}

audit_reboot() {
  local f="${VPS_REBOOT_FILE:-/var/run/reboot-required}" age pkgs=""
  if [[ ! -f "$f" ]]; then audit_result pass reboot.pending "no reboot pending"; return; fi
  age="$(probe_reboot_days)"
  [[ -f "$f.pkgs" ]] && pkgs="$(tr '\n' ' ' <"$f.pkgs" | sed 's/ *$//')"
  local msg="reboot required for $age days${pkgs:+ ($pkgs)}"
  if ((age > ${REBOOT_WARN_DAYS:-7} * 2)); then audit_result fail reboot.pending "$msg (vps reboot)"
  else audit_result warn reboot.pending "$msg (vps reboot)"; fi
}

audit_disk() {
  local use
  use="$(probe_disk_pct)"
  if ((use >= 90)); then audit_result fail disk.root "root disk ${use}% full"
  elif ((use >= 80)); then audit_result warn disk.root "root disk ${use}% full"
  else audit_result pass disk.root "root disk ${use}% used"; fi
}

audit_failed_units() {
  local failed
  failed="$(systemctl --failed --no-legend 2>/dev/null | awk '{print $2}' | paste -sd' ' - || true)"
  if [[ -n "$failed" ]]; then audit_result fail systemd.failed "failed units: $failed"
  else audit_result pass systemd.failed "no failed systemd units"; fi
}

audit_docker_health() {
  local t="" unhealthy
  have timeout && t="timeout 5"
  have docker && $t docker info >/dev/null 2>&1 || return 0
  unhealthy="$($t docker ps --filter health=unhealthy --format '{{.Names}}' | paste -sd' ' - || true)"
  if [[ -n "$unhealthy" ]]; then audit_result fail docker.unhealthy "unhealthy containers: $unhealthy"
  else audit_result pass docker.unhealthy "no unhealthy containers"; fi
}

audit_dotfiles() {
  local unlinked=0 lsrc ldst
  while read -r lsrc ldst; do
    [[ -L "$ldst" && "$(readlink "$ldst")" == "$lsrc" ]] || unlinked=$((unlinked + 1))
  done < <(dotfile_links)
  if ((unlinked)); then audit_result warn dotfiles.linked "$unlinked dotfiles not linked to the repo (vps links)"
  else audit_result pass dotfiles.linked "dotfiles linked"; fi
}

# shellcheck disable=SC2088  # literal tildes in the messages
audit_claude_settings() {
  local f="$HOME/.claude/settings.json"
  [[ -d "$HOME/.claude" ]] || return 0
  if [[ -L "$f" ]]; then
    audit_result warn claude.settings "~/.claude/settings.json is still a symlink (old layout; run vps apply dotfiles)"
  elif [[ -f "$f" ]] && ! cmp -s "$f" "$VPS_ROOT/dotfiles/claude/settings.json"; then
    audit_result warn claude.settings "~/.claude/settings.json differs from the repo (local preference changes; copy to the workstation if wanted)"
  else audit_result pass claude.settings "claude settings match the repo"; fi
}

# The managed-settings drop-in (permissions policy) must be installed and current. It is 0644: no sudo.
audit_claude_policy() {
  local f="${VPS_CLAUDE_MANAGED_DIR:-/etc/claude-code/managed-settings.d}/50-vps.json"
  [[ -d "$HOME/.claude" ]] || return 0
  if [[ ! -f "$f" ]]; then
    audit_result fail claude.policy "Claude policy $f missing (vps apply dotfiles)"
  elif ! cmp -s "$f" "$VPS_ROOT/dotfiles/claude/managed-settings.json"; then
    audit_result warn claude.policy "Claude policy $f differs from the repo (vps apply dotfiles)"
  else audit_result pass claude.policy "Claude policy installed and current"; fi
}

audit_backup() {
  if [[ -z "${BACKUP_PATH:-}" ]]; then
    audit_result warn backup.age "no backup check configured"
    return 0
  fi
  local dir age_h
  # BACKUP_PATH is space-separated: unquoted on purpose, so paths with spaces are not supported.
  # shellcheck disable=SC2086
  for dir in $BACKUP_PATH; do
    age_h="$(probe_backup_age "$dir")"
    if [[ -z "$age_h" ]]; then audit_result fail "backup.age:$dir" "backup: no files in $dir"; continue; fi
    if ((age_h > BACKUP_MAX_AGE_HOURS)); then
      audit_result fail "backup.age:$dir" "backup: newest file in $dir is ${age_h}h old (limit ${BACKUP_MAX_AGE_HOURS}h)"
    else audit_result pass "backup.age:$dir" "backup: newest file in $dir ${age_h}h old"; fi
  done
}

audit_docker_prune() {
  have docker && module_enabled docker && [[ "${DOCKER_PRUNE:-true}" == true ]] || return 0
  if systemctl is-enabled --quiet docker-prune.timer 2>/dev/null; then
    audit_result pass docker.prune "docker prune timer enabled"
  else audit_result warn docker.prune "docker prune timer not enabled"; fi
}

# probe_fetch_age <dir>: seconds since the last fetch (FETCH_HEAD mtime); nothing when it never fetched.
probe_fetch_age() {
  local f mt
  f="$(git -C "$1" rev-parse --git-path FETCH_HEAD 2>/dev/null)" || return 0
  [[ "$f" == /* ]] || f="$1/$f"
  [[ -f "$f" ]] || return 0
  mt="$(stat -c %Y "$f" 2>/dev/null)" || return 0
  echo $(($(date +%s) - mt))
}

# Sync state of the vps repo and the hosts repo. No network: behind-ness is judged from the last fetch.
audit_repo_one() {  # <dir> <id-prefix> <label>
  local dir="$1" pre="$2" label="$3" paths behind age
  paths="$(repo_dirty_paths "$dir" | awk 'NR <= 10' | paste -sd' ' -)"
  if [[ -n "$paths" ]]; then audit_result warn "$pre.clean" "$label has local changes: $paths (move them to the workstation)"
  else audit_result pass "$pre.clean" "$label clean"; fi
  git -C "$dir" rev-parse --abbrev-ref '@{u}' >/dev/null 2>&1 || return 0
  if behind="$(git -C "$dir" rev-list --count 'HEAD..@{u}' 2>/dev/null)"; then
    if ((behind > 0)); then audit_result warn "$pre.behind" "$label is $behind commits behind (vps pull)"
    else audit_result pass "$pre.behind" "$label up to date (as of the last fetch)"; fi
  fi
  # Servers pull hourly (vps-pull.timer); a stale fetch means the timer is stuck or failing.
  [[ "${VPS_ROLE:-server}" == server ]] || return 0
  age="$(probe_fetch_age "$dir")"
  if [[ -z "$age" ]]; then audit_result warn "$pre.fetched" "$label has never been fetched (vps pull; check vps-pull.timer)"
  elif ((age > 26 * 3600)); then audit_result warn "$pre.fetched" "$label last fetched $((age / 3600))h ago (check vps-pull.timer)"
  else audit_result pass "$pre.fetched" "$label fetched $((age / 3600))h ago"; fi
}

audit_repo() {
  if is_git_repo "$VPS_ROOT"; then
    audit_repo_one "$VPS_ROOT" repo "vps repo"
    case "$(probe_applied)" in
      never) audit_result warn repo.applied "never applied with this version (vps apply)" ;;
      current) audit_result pass repo.applied "modules unchanged since last apply" ;;
      *) audit_result warn repo.applied "modules changed since last apply (vps apply)" ;;
    esac
  fi
  is_git_repo "$(hosts_dir)" && audit_repo_one "$(hosts_dir)" hosts "hosts repo"
  return 0
}

audit_keys() {
  local f="$HOME/.ssh/authorized_keys" n
  [[ -f "$f" ]] || return 0
  declare -F keys_unmanaged_count >/dev/null || source "$VPS_ROOT/lib/keys.sh"
  n="$(keys_unmanaged_count "$f")"
  if ((n > 0)); then audit_result warn keys.unmanaged "$n key(s) outside the vps-managed block (vps keys list)"
  else audit_result pass keys.unmanaged "no keys outside the vps-managed block"; fi
}

# One function call per check, in display order. Append new checks here.
audit_run_checks() {
  audit_check ssh-harden  sshd.password "sshd: password login disabled" audit_sshd_is passwordauthentication no
  audit_check ssh-harden  sshd.root "sshd: root login disabled" audit_sshd_is permitrootlogin "${SSH_PERMIT_ROOT}"
  # A profile without the firewall module means "no ufw here" by design: no result at all.
  if module_enabled firewall; then audit_check firewall ufw.active "ufw active" audit_ufw_active; fi
  audit_check fail2ban    fail2ban.running "fail2ban running" systemctl is-active --quiet fail2ban
  audit_check auto-updates updates.auto "unattended upgrades scheduled" systemctl is-enabled --quiet apt-daily-upgrade.timer
  audit_check base        base.clock "clock synchronised" audit_clock_synced
  audit_check auto-updates apt.daily "apt-daily services last ran successfully" audit_apt_daily
  audit_apt_last_run
  audit_updates
  audit_upgrade_stuck
  audit_reboot
  audit_disk
  audit_failed_units
  audit_docker_health
  audit_dotfiles
  audit_claude_settings
  audit_claude_policy
  audit_backup
  audit_docker_prune
  audit_repo
  audit_keys
  audit_ports
}

audit_json() {
  jq -n --arg host "$(hostname)" --arg profile "$VPS_PROFILE" --arg virt "${VPS_VIRT:-none}" \
    --arg lines "$AUDIT_LINES" \
    --argjson pass "$AUDIT_PASS" --argjson fail "$AUDIT_FAIL" \
    --argjson warn "$AUDIT_WARN" --argjson unknown "$AUDIT_UNKNOWN" '
    {host: $host, profile: $profile, virt: $virt,
     results: ($lines | split("\n") | map(select(length > 0) | split("\t") | {id: .[0], status: .[1], message: .[2]})),
     counts: {pass: $pass, fail: $fail, warn: $warn, unknown: $unknown}}'
}

# audit_notify: notify when the sorted set of failing ids differs from the last run (warn/unknown ignored).
# The state file is only updated after a successful send (or when nothing is configured to send).
audit_notify() {
  local f="$VPS_STATE_DIR/last-audit-fails" cur prev="" n msg
  notify_configured || return 0
  cur="$(printf '%s' "$AUDIT_LINES" | awk -F'\t' '$2 == "fail" {print $1}' | LC_ALL=C sort -u)"
  [[ -f "$f" ]] && prev="$(cat "$f")"
  [[ "$cur" == "$prev" ]] && return 0
  if [[ -n "$cur" ]]; then
    n="$(grep -c . <<<"$cur")"
    msg="$n failed: $(paste -sd' ' - <<<"$cur")"
  else msg="all checks pass again"; fi
  notify "vps: $(hostname)" "$msg" || { warn "audit: notification failed; will retry next run"; return 0; }
  mkdir -p "$VPS_STATE_DIR"
  printf '%s' "$cur" >"$f"
  [[ -z "$cur" ]] || printf '\n' >>"$f"
}

# cmd_audit [--json] [--notify]
cmd_audit() {
  local arg do_notify=0
  AUDIT_JSON=0 AUDIT_LINES="" AUDIT_PASS=0 AUDIT_FAIL=0 AUDIT_WARN=0 AUDIT_UNKNOWN=0
  for arg in "$@"; do
    case "$arg" in
      --json) AUDIT_JSON=1 ;;
      --notify) do_notify=1 ;;
      *) die "audit: unknown option $arg" ;;
    esac
  done

  ((AUDIT_JSON)) || log "audit: $(hostname) / profile $VPS_PROFILE"
  audit_run_checks

  if ((AUDIT_JSON)); then
    audit_json
  else
    if ((AUDIT_FAIL)); then
      warn "$AUDIT_FAIL failed, $AUDIT_WARN warnings, $AUDIT_UNKNOWN unknown"
    else
      log "no failures, $AUDIT_WARN warnings, $AUDIT_UNKNOWN unknown"
    fi
  fi
  ((do_notify)) && audit_notify
  ((AUDIT_FAIL == 0)) || return 1
  return 0
}
