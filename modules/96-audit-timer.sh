#!/usr/bin/env bash
# Daily `vps audit --notify` user timer: Pushover on change (set NOTIFY_PUSHOVER_TOKEN/USER in local.env).
# Off by default: add audit-timer to MODULES in the host profile, then `vps apply audit-timer`.
source "$(dirname "$0")/../lib/common.sh"

write_user_file "$USER_UNIT_DIR/vps-audit.service" <<'UNIT'
[Unit]
Description=vps audit, notify when the set of failures changes

[Service]
Type=oneshot
TimeoutStartSec=10min
Environment=GIT_TERMINAL_PROMPT=0
ExecStart=%h/.local/bin/vps audit --notify
UNIT

write_user_file "$USER_UNIT_DIR/vps-audit.timer" <<'UNIT'
[Unit]
Description=Daily vps audit

[Timer]
OnCalendar=*-*-* 07:00
Persistent=true

[Install]
WantedBy=timers.target
UNIT

enable_user_timer vps-audit.timer
ensure_linger
