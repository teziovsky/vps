# shellcheck shell=bash
# Shared helpers for vps modules. Source it; never run it.
set -euo pipefail

VPS_ROOT="${VPS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
export VPS_ROOT
USER="${USER:-$(id -un)}"; export USER
export VPS_RUN_TS="${VPS_RUN_TS:-$(date +%Y%m%d-%H%M%S)}"
VPS_STATE_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/vps"

export PATH="$HOME/.local/bin:$HOME/.bun/bin:$PATH"

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
ok()   { printf '  \033[32mok\033[0m    %s\n' "$*"; }
warn() { printf '\033[1;33mwarn:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

have() { command -v "$1" >/dev/null 2>&1; }

as_root() {
  if ((EUID == 0)); then "$@"; else sudo "$@"; fi
}

# sbin_path <name>: first executable <dir>/<name> in VPS_SBIN_DIRS (sbin dirs are often not on a user's PATH).
sbin_path() {
  local d
  for d in ${VPS_SBIN_DIRS:-/usr/sbin /usr/bin /sbin /bin}; do
    if [[ -x "$d/$1" && ! -d "$d/$1" ]]; then printf '%s\n' "$d/$1"; return 0; fi
  done
  return 1
}

# root_read <abs-cmd> [args...]: run as root without prompting. Status 77 = privilege unavailable.
root_read() {
  if ((EUID == 0)); then "$@"; return; fi
  local errf rc=0
  errf="$(mktemp)"
  sudo -n "$@" 2>"$errf" || rc=$?
  if ((rc != 0)) && grep -qE 'a password is required|a terminal is required|is not allowed to execute|may not run sudo|not in the sudoers' "$errf"; then
    rm -f "$errf"
    return 77
  fi
  cat "$errf" >&2
  rm -f "$errf"
  return "$rc"
}

is_lxc() { [[ "${VPS_VIRT:-none}" == lxc ]]; }

# ---- profile ---------------------------------------------------------------
# default.env, then hosts/<profile>.env, then ~/.config/vps/local.env (untracked).
vps_profile_name() {
  if [[ -n "${VPS_PROFILE:-}" ]]; then echo "$VPS_PROFILE"
  elif [[ -f "$VPS_STATE_DIR/profile" ]]; then cat "$VPS_STATE_DIR/profile"
  elif [[ -f "$VPS_STATE_DIR/hosts/$(hostname -s).env" || -f "$VPS_ROOT/hosts/$(hostname -s).env" ]]; then hostname -s
  else echo default
  fi
}

load_profile() {
  VPS_PROFILE="$(vps_profile_name)"
  export VPS_PROFILE
  # shellcheck disable=SC1090
  source "$VPS_ROOT/hosts/default.env"
  if [[ "$VPS_PROFILE" != default ]]; then
    local f="$VPS_STATE_DIR/hosts/$VPS_PROFILE.env"
    [[ -f "$f" ]] || f="$VPS_ROOT/hosts/$VPS_PROFILE.env"
    [[ -f "$f" ]] || die "no profile $VPS_PROFILE (looked in $VPS_STATE_DIR/hosts and hosts/)"
    # shellcheck disable=SC1090  # profile path is dynamic
    source "$f"
  fi
  [[ -f "$VPS_STATE_DIR/local.env" ]] && source "$VPS_STATE_DIR/local.env"
  # One-off override from the command line (used by bootstrap.sh on a fresh server).
  [[ -n "${VPS_MODULES:-}" ]] && MODULES="$VPS_MODULES"
  if [[ -z "${VPS_VIRT:-}" ]]; then
    VPS_VIRT="$(systemd-detect-virt --container 2>/dev/null || true)"
    [[ -n "$VPS_VIRT" ]] || VPS_VIRT=none
  fi
  export VPS_VIRT
  EFFECTIVE_MODULES="$(effective_modules)"
  return 0
}

# Prints the reason and returns 0 when module <m> cannot run in this environment.
module_unsupported() {
  case "$1" in
    sysctl) is_lxc && { echo "sysctl is read-only in LXC"; return 0; } ;;
  esac
  return 1
}

# MODULES without the unsupported ones, plus lxc-units on LXC.
effective_modules() {
  local m out=()
  for m in $MODULES; do
    module_unsupported "$m" >/dev/null || out+=("$m")
  done
  if is_lxc && [[ " ${out[*]-} " != *" lxc-units "* ]]; then out+=(lxc-units); fi
  echo "${out[*]-}"
}

module_enabled() { [[ " ${EFFECTIVE_MODULES-} " == *" $1 "* ]]; }

# ---- packages --------------------------------------------------------------
apt_update_once() {
  [[ -n "${_APT_UPDATED:-}" ]] && return 0
  as_root apt-get update -qq
  _APT_UPDATED=1
}

apt_install() {
  apt_update_once
  as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends "$@" >/dev/null
}

# Install what the distro has; a package missing on this release is not an error.
apt_install_optional() {
  local pkg
  apt_update_once
  for pkg in "$@"; do
    if apt-cache show "$pkg" >/dev/null 2>&1; then
      apt_install "$pkg" || warn "could not install $pkg"
    else
      warn "package $pkg not available on this release"
    fi
  done
}

# ---- files -----------------------------------------------------------------
# Symlink $2 -> $1. An existing real file/dir is moved to ~/.vps-backup/<ts>/ first.
link_file() {
  local src="$1" dst="$2"
  if [[ -L "$dst" && "$(readlink "$dst")" == "$src" ]]; then return 0; fi
  if [[ -e "$dst" || -L "$dst" ]]; then
    local bak="$HOME/.vps-backup/${VPS_RUN_TS:-$(date +%Y%m%d-%H%M%S)}"
    mkdir -p "$bak"
    mv "$dst" "$bak/$(basename "$dst")"
    warn "moved existing $dst to $bak/"
  fi
  mkdir -p "$(dirname "$dst")"
  ln -s "$src" "$dst"
  ok "linked $dst"
}

# The synced dotfiles as "source destination" lines. Used by modules/12-dotfiles.sh and `vps links`.
dotfile_links() {
  local d="$VPS_ROOT/dotfiles"
  cat <<LINKS
$d/zshrc $HOME/.zshrc
$d/zsh_configs $HOME/.zsh_configs
$d/vimrc $HOME/.vimrc
$d/gitconfig $HOME/.gitconfig
$d/ssh_config $HOME/.ssh/config
$d/claude/CLAUDE.md $HOME/.claude/CLAUDE.md
$d/claude/statusline-starship.sh $HOME/.claude/statusline-starship.sh
$d/claude/starship-statusline.toml $HOME/.claude/starship-statusline.toml
LINKS
}

# Claude settings are split: permissions are policy (managed-settings drop-in, root-owned), the rest
# is a local, writable copy that Claude Code may edit (/model, /config, ...).
claude_seed_settings() {
  local repo="$VPS_ROOT/dotfiles/claude/settings.json" local_f="$HOME/.claude/settings.json"
  local seed="$VPS_STATE_DIR/claude-settings.seed" tmp repo_sum
  repo_sum="$(sha256sum "$repo" | cut -d' ' -f1)"
  mkdir -p "$HOME/.claude" "$VPS_STATE_DIR"
  if [[ -L "$local_f" || ! -e "$local_f" ]]; then
    :   # old symlink layout, or nothing yet: fall through to copy
  elif [[ -f "$local_f" ]]; then
    if [[ "$(sha256sum "$local_f" | cut -d' ' -f1)" == "$(cat "$seed" 2>/dev/null)" && "$repo_sum" != "$(cat "$seed")" ]]; then
      :   # untouched copy of an older repo version: follow the repo
    else
      return 0   # local edits (or already current): leave alone
    fi
  else
    return 0
  fi
  tmp="$(mktemp "$HOME/.claude/.settings.XXXXXX")"
  cp "$repo" "$tmp"
  chmod 644 "$tmp"
  mv -f "$tmp" "$local_f"
  printf '%s\n' "$repo_sum" >"$seed"
  ok "seeded $local_f from the repo"
}

claude_install_policy() {
  local src="$VPS_ROOT/dotfiles/claude/managed-settings.json"
  if ! jq -e . "$src" >/dev/null 2>&1; then
    warn "invalid JSON in $src: Claude policy not installed"
    return 0
  fi
  local dest="${VPS_CLAUDE_MANAGED_DIR:-/etc/claude-code/managed-settings.d}/50-vps.json"
  write_root_file "$dest" 644 <"$src" || (($? == 1)) || die "could not install the Claude policy $dest"
}

# write_root_file <dest> <mode>   (content on stdin)
# Returns 0 when the file changed, 1 when it was already identical, 2 when it could not be written.
# Callers run it in a `||` list (set -e is off inside), so every step checks its own status, and
# callers must treat 2 as fatal:  write_root_file ... || (($? == 1)) || die "..."
write_root_file() {
  local dest="$1" mode="$2" tmp
  tmp="$(mktemp)" || { warn "write_root_file: mktemp failed"; return 2; }
  cat >"$tmp" || { rm -f "$tmp"; warn "could not read the content for $dest"; return 2; }
  if [[ -f "$dest" ]] && as_root cmp -s "$tmp" "$dest"; then
    rm -f "$tmp"
    return 1
  fi
  as_root install -D -o "${VPS_ROOT_OWNER:-root}" -g "${VPS_ROOT_GROUP:-root}" -m "$mode" "$tmp" "$dest" \
    || { rm -f "$tmp"; warn "could not install $dest"; return 2; }
  rm -f "$tmp"
  ok "wrote $dest"
  return 0
}

# ---- systemd user units (shared by the repo-sync and audit-timer modules) ---------------------
# shellcheck disable=SC2034  # used by the modules that source this file
USER_UNIT_DIR="$HOME/.config/systemd/user"
USER_UNITS_CHANGED=0

# write_user_file <dest> (content on stdin): rewrite only when the content differs.
write_user_file() {
  local dest="$1" tmp
  tmp="$(mktemp)"
  cat >"$tmp"
  if [[ -f "$dest" ]] && cmp -s "$tmp" "$dest"; then rm -f "$tmp"; return 0; fi
  mkdir -p "$(dirname "$dest")"
  install -m 0644 "$tmp" "$dest"
  rm -f "$tmp"
  USER_UNITS_CHANGED=1
  ok "wrote $dest"
}

# enable_user_timer <unit.timer>: daemon-reload when a unit changed, then enable --now.
enable_user_timer() {
  local timer="$1"
  if ! have systemctl; then warn "systemctl not found; $timer not enabled"; return 0; fi
  if ((USER_UNITS_CHANGED)); then
    systemctl --user daemon-reload || warn "systemctl --user daemon-reload failed"
  fi
  systemctl --user enable --now "$timer" >/dev/null 2>&1 \
    && ok "$timer enabled" \
    || warn "could not enable $timer (no systemd user session?); run: systemctl --user enable --now $timer"
}

# ensure_linger: user units stop when the last session closes unless lingering is on.
ensure_linger() {
  have loginctl || return 0
  [[ "$(loginctl show-user "$USER" -p Linger --value 2>/dev/null || true)" == yes ]] && return 0
  as_root loginctl enable-linger "$USER" \
    || warn "timers run only while you are logged in (loginctl enable-linger $USER)"
}

# Clone or fast-forward a git checkout.
git_sync() {
  local url="$1" dir="$2"
  if [[ -d "$dir/.git" ]]; then
    git -C "$dir" pull --ff-only -q || warn "could not update $dir"
  else
    git clone --depth 1 -q "$url" "$dir"
    ok "cloned $url"
  fi
}

github_ssh_works() {
  local out
  out="$(ssh -o BatchMode=yes -o ConnectTimeout=8 -T git@github.com 2>&1 || true)"
  [[ "$out" == *"successfully authenticated"* ]]
}

arch_name() {
  case "$(uname -m)" in
    x86_64) echo x86_64 ;;
    aarch64|arm64) echo aarch64 ;;
    *) die "unsupported architecture $(uname -m)" ;;
  esac
}

load_profile
