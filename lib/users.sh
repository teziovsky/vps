#!/usr/bin/env bash
# vps user list|add|lock|remove. Needs lib/common.sh and lib/keys.sh.

USER_NAME_RE='^[a-z_][a-z0-9_-]{0,31}$'

user_usage() {
  printf '\033[1;31merror:\033[0m %s\n' "$*" >&2
  exit 2
}

# user_field <name> <n>: field n of the user's passwd entry; returns 1 if there is no such user.
user_field() {
  local e
  e="$(getent passwd "$1")" || return 1
  [[ -n "$e" ]] || return 1
  cut -d: -f"$2" <<<"$e"
}

# user_guard <name>: refuse the invoking user (also behind sudo), the vps user, root, system users
# (uid outside 1000..65533, so also nobody) and unknown users (exit 2).
user_guard() {
  local name="$1" uid self
  [[ "$name" =~ $USER_NAME_RE ]] || user_usage "bad user name: $name"
  self="$(id -un 2>/dev/null || true)"
  case "$name" in
    root|"${USER:-}"|"${SUDO_USER:-}"|"$self"|"${VPS_USER:-}") user_usage "refusing to touch $name" ;;
  esac
  uid="$(user_field "$name" 3)" || user_usage "no such user: $name"
  [[ "$uid" =~ ^[0-9]+$ ]] && ((uid >= 1000 && uid < 65534)) || user_usage "refusing to touch system user $name (uid $uid)"
}

user_in_group() {  # <name> <group>...
  local name="$1" g groups
  shift
  groups=" $(id -nG "$name" 2>/dev/null || true) "
  for g in "$@"; do [[ "$groups" == *" $g "* ]] && return 0; done
  return 1
}

user_locked() {  # <name> -> y|n|?
  local pw out
  pw="$(sbin_path passwd)" || { echo '?'; return; }
  out="$(root_read "$pw" -S "$1" 2>/dev/null)" || { echo '?'; return; }
  [[ "$(awk '{print $2}' <<<"$out")" == L ]] && echo y || echo n
}

user_keycount() {  # <home> -> number or ?
  local f="$1/.ssh/authorized_keys" line n=0
  [[ -f "$f" && -r "$f" ]] || { echo '?'; return; }
  while IFS= read -r line || [[ -n "$line" ]]; do
    if keys_parse "$line"; then n=$((n + 1)); fi
  done <"$f"
  echo "$n"
}

user_list() {
  local name uid home shell sudo docker
  printf '%-16s %-5s %-6s %-7s %s\n' USER SUDO DOCKER LOCKED KEYS
  while IFS=: read -r name _ uid _ _ home shell; do
    [[ "$uid" =~ ^[0-9]+$ ]] && ((uid >= 1000 && uid < 65534)) || continue
    [[ "$shell" == */nologin || "$shell" == */false ]] && continue
    sudo=n; user_in_group "$name" sudo admin wheel && sudo=y
    docker=n; user_in_group "$name" docker && docker=y
    printf '%-16s %-5s %-6s %-7s %s\n' "$name" "$sudo" "$docker" "$(user_locked "$name")" "$(user_keycount "$home")"
  done < <(getent passwd)
}

user_add() {
  local name="" sudo=0 docker=0 url="" home tmp rc=0
  while (($#)); do
    case "$1" in
      --sudo) sudo=1 ;;
      --docker) docker=1 ;;
      --keys-url) shift; [[ -n "${1:-}" ]] || user_usage "user add: --keys-url needs a URL"; url="$1" ;;
      -*) user_usage "user add: unknown option $1" ;;
      *) [[ -z "$name" ]] || user_usage "user add: one name only"; name="$1" ;;
    esac
    shift
  done
  [[ -n "$name" ]] || user_usage "usage: vps user add <name> [--sudo] [--docker] [--keys-url URL]"
  [[ "$name" =~ $USER_NAME_RE ]] || user_usage "bad user name: $name"
  ! getent passwd "$name" >/dev/null || die "user $name already exists"

  as_root adduser --disabled-password --gecos '' "$name"
  ((sudo)) && as_root usermod -aG sudo "$name"
  if ((docker)); then
    if getent group docker >/dev/null; then as_root usermod -aG docker "$name"
    else warn "no docker group; $name not added to it (apply the docker module first)"; fi
  fi

  if [[ -z "$url" ]]; then
    warn "no keys installed; $name cannot log in over SSH yet"
  else
    home="$(user_field "$name" 6)" || die "cannot find the home of $name"
    tmp="$(mktemp -d)"
    if AUTHORIZED_KEYS_URL="$url" KEYS_PROFILE_FILE="" keys_sync "$tmp/authorized_keys" \
       && as_root install -d -o "$name" -g "$name" -m 700 "$home/.ssh" \
       && as_root install -o "$name" -g "$name" -m 600 "$tmp/authorized_keys" "$home/.ssh/authorized_keys"; then
      ok "keys installed for $name"
    else
      rc=1
    fi
    rm -rf "$tmp"
    if ((rc)); then
      warn "keys not installed; $name was created but cannot log in over SSH yet"
      return 1
    fi
  fi
  log "add $name to SSH_ALLOW_USERS in the host profile, then vps apply ssh-harden"
}

user_lock() {
  (($# == 1)) || user_usage "usage: vps user lock <name>"
  user_guard "$1"
  as_root usermod -L -e 1 "$1"
  as_root chsh -s /usr/sbin/nologin "$1"
  ok "locked $1"
}

user_remove() {
  local name="" purge=0 yes=0
  while (($#)); do
    case "$1" in
      --purge) purge=1 ;;
      --yes|-y) yes=1 ;;
      -*) user_usage "user remove: unknown option $1" ;;
      *) [[ -z "$name" ]] || user_usage "user remove: one name only"; name="$1" ;;
    esac
    shift
  done
  [[ -n "$name" ]] || user_usage "usage: vps user remove <name> [--purge] [--yes]"
  user_guard "$name"
  if ((!yes)); then
    if [[ -t 0 ]]; then
      ui_yesno "Remove user $name$( ((purge)) && echo ' and their home')?" n || { warn "aborted"; exit 1; }
    else
      echo "aborting: removing a user needs confirmation (rerun on a terminal or pass --yes)" >&2
      exit 1
    fi
  fi
  if ((purge)); then as_root deluser --remove-home "$name"; else as_root deluser "$name"; fi
  ok "removed $name"
}

cmd_user() {
  local sub="${1:-}"
  shift || true
  case "$sub" in
    list) user_list ;;
    add) user_add "$@" ;;
    lock) user_lock "$@" ;;
    remove) user_remove "$@" ;;
    *) user_usage "usage: vps user list | add <name> [--sudo] [--docker] [--keys-url URL] | lock <name> | remove <name> [--purge] [--yes]" ;;
  esac
}
