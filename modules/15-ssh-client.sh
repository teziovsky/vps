#!/usr/bin/env bash
# ~/.ssh: a key for this server, and your public keys in authorized_keys.
source "$(dirname "$0")/../lib/common.sh"

install -d -m 700 "$HOME/.ssh"   # config itself is linked by 12-dotfiles

key="$HOME/.ssh/id_ed25519_github"
if [[ ! -f "$key" ]]; then
  ssh-keygen -q -t ed25519 -N '' -C "$USER@$(hostname -s)" -f "$key"
  ok "generated $key"
fi

if ! github_ssh_works; then
  warn "this server's key is not on GitHub yet. Add it (Settings > SSH keys, or a deploy key):"
  cat "$key.pub"
fi

# Exact sync: the vps-managed block mirrors AUTHORIZED_KEYS_URL (+ the host .keys file); removals are revoked.
source "$VPS_ROOT/lib/keys.sh"
if [[ -n "${AUTHORIZED_KEYS_URL:-}" || -f "$VPS_STATE_DIR/hosts/$VPS_PROFILE.keys" ]]; then
  keys_sync || warn "authorized_keys unchanged (could not build the key list)"
fi

# A clone made over https can push once GitHub accepts the key.
if github_ssh_works && [[ "$(git -C "$VPS_ROOT" remote get-url origin 2>/dev/null)" == https://github.com/* ]]; then
  git -C "$VPS_ROOT" remote set-url origin "$(git -C "$VPS_ROOT" remote get-url origin | sed 's|https://github.com/|git@github.com:|')"
  ok "vps repo remote switched to ssh"
fi
