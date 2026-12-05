#!/usr/bin/env bash
# sudo: NOPASSWD allowlist for the read-only commands `vps audit` runs, and the fate of 90-vps-user.
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"

# sudoers_render <user> <sshd> <ufw> <fail2ban-client>   (an empty path omits that command)
sudoers_render() {
  local user="$1" sshd="$2" ufw="$3" f2b="$4" list="" c
  local -a cmds=()
  [[ -n "$sshd" ]] && cmds+=("$sshd -T")
  [[ -n "$ufw" ]] && cmds+=("$ufw status" "$ufw status verbose")
  [[ -n "$f2b" ]] && cmds+=("$f2b status" "$f2b status sshd")
  for c in "${cmds[@]+"${cmds[@]}"}"; do list="${list:+$list, }$c"; done
  printf '%s\n' '# Managed by vps (modules/14-sudo.sh): read-only commands for `vps audit`.'
  printf 'Cmnd_Alias VPS_AUDIT = %s\n' "$list"
  printf '%s ALL=(root) NOPASSWD: VPS_AUDIT\n' "$user"
}

# user_has_password <user>: true when passwd -S reports a usable password (status P).
user_has_password() {
  local st
  st="$(as_root passwd -S "$1" 2>/dev/null | awk '{print $2}')" || return 1
  [[ "$st" == P ]]
}

# user_has_group_sudo <user>: member of a group that grants password sudo (exactly sudo, admin or wheel).
user_has_group_sudo() {
  local groups g
  groups="$(id -nG "$1" 2>/dev/null)" || return 1
  for g in $groups; do
    case "$g" in sudo|admin|wheel) return 0 ;; esac
  done
  return 1
}

# validate_sudoers <file>: visudo syntax check.
validate_sudoers() {
  local visudo
  visudo="$(sbin_path visudo)" || visudo=/usr/sbin/visudo
  "$visudo" -cf "$1" >/dev/null
}

# install_sudoers <name> <file-with-content>: validate first, then install 0440.
install_sudoers() {
  local name="$1" src="$2"
  validate_sudoers "$src" || die "refusing to install invalid sudoers file $name"
  write_root_file "$SUDOERS_DIR/$name" 0440 <"$src" || (($? == 1)) || die "could not install $SUDOERS_DIR/$name"
}

sudo_main() {
  local user="${VPS_USER:-$USER}" mode="${SUDO_NOPASSWD:-audit}"
  SUDOERS_DIR="${VPS_SUDOERS_DIR:-/etc/sudoers.d}"
  case "$mode" in audit|all|no) ;; *) die "SUDO_NOPASSWD must be audit, all or no (got '$mode')" ;; esac

  local sshd ufw f2b remove_user=0
  tmp="$(mktemp -d)"   # global: the EXIT trap runs after this function returns
  trap 'rm -rf "$tmp"' EXIT
  sshd="$(sbin_path sshd || true)"
  ufw="$(sbin_path ufw || true)"
  f2b="$(sbin_path fail2ban-client || true)"

  # Render and validate everything before touching the sudoers dir.
  if [[ "$mode" != no ]]; then
    sudoers_render "$user" "$sshd" "$ufw" "$f2b" >"$tmp/audit"
    validate_sudoers "$tmp/audit" || die "rendered allowlist for $user is not valid sudoers"
  fi
  if [[ "$mode" == all ]]; then
    printf '%s ALL=(ALL) NOPASSWD:ALL\n' "$user" >"$tmp/user"
    validate_sudoers "$tmp/user" || die "rendered sudoers entry for $user is not valid"
  fi

  if [[ "$mode" == no ]]; then
    if [[ -e "$SUDOERS_DIR/50-vps-audit" ]]; then as_root rm -f "$SUDOERS_DIR/50-vps-audit"; ok "removed 50-vps-audit"; fi
  else
    install_sudoers 50-vps-audit "$tmp/audit"
  fi
  [[ "$mode" == all ]] && install_sudoers 90-vps-user "$tmp/user"

  if [[ "$mode" != all && -e "$SUDOERS_DIR/90-vps-user" ]]; then
    if ! user_has_password "$user"; then
      warn "kept $SUDOERS_DIR/90-vps-user: $user has no usable password, removing it would lock you out of sudo"
    elif ! user_has_group_sudo "$user"; then
      warn "kept $SUDOERS_DIR/90-vps-user: $user is not in a sudo/admin/wheel group, so nothing else would grant full sudo"
    else
      remove_user=1
    fi
  fi

  # Last action: drop passwordless sudo, after caching a credential for the rest of `vps apply`.
  if ((remove_user)); then
    if ((EUID != 0)) && ! sudo -v; then
      warn "kept $SUDOERS_DIR/90-vps-user: could not authenticate with sudo"
    else
      as_root rm -f "$SUDOERS_DIR/90-vps-user"
      ok "removed $SUDOERS_DIR/90-vps-user (sudo now asks for a password)"
    fi
  fi
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then sudo_main; fi
