#!/usr/bin/env bash
# Servers only pull: an hourly user timer runs `vps pull`; a pre-commit hook blocks commits here.
# Workstations set VPS_ROLE=workstation in ~/.config/vps/local.env and skip this module.
source "$(dirname "$0")/../lib/common.sh"
# shellcheck source=lib/sync.sh
source "$(dirname "$0")/../lib/sync.sh"

role="${VPS_ROLE:-server}"
[[ "$role" == server ]] || { ok "not a server (VPS_ROLE=$role); skipping"; exit 0; }

unit_dir="$USER_UNIT_DIR"

write_user_file "$unit_dir/vps-pull.service" <<'UNIT'
[Unit]
Description=Pull the vps repo and the hosts repo (never applies)

[Service]
Type=oneshot
TimeoutStartSec=10min
Environment=GIT_TERMINAL_PROMPT=0
ExecStart=%h/.local/bin/vps pull
UNIT

write_user_file "$unit_dir/vps-pull.timer" <<'UNIT'
[Unit]
Description=Hourly vps pull

[Timer]
OnCalendar=hourly
RandomizedDelaySec=10m
Persistent=true

[Install]
WantedBy=timers.target
UNIT

enable_user_timer vps-pull.timer
ensure_linger

if [[ -e "$VPS_ROOT/.git" ]]; then
  install_commit_guard "$VPS_ROOT"
  ok "commit guard active in $VPS_ROOT"
else
  warn "$VPS_ROOT is not a git checkout; commit guard not installed"
fi
if is_git_repo "$(hosts_dir)"; then
  install_commit_guard "$(hosts_dir)"
  ok "commit guard active in $(hosts_dir)"
fi
