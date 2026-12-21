#!/usr/bin/env bash
# fnm (Fast Node Manager) with Node LTS as the default. Shell init: dotfiles/zsh_configs/init.zsh.
source "$(dirname "$0")/../lib/common.sh"

export FNM_DIR="$HOME/.local/share/fnm"
fnm="$FNM_DIR/fnm"

if [[ -x "$fnm" ]]; then
  ok "$("$fnm" --version)"
else
  curl -fsSL https://fnm.vercel.app/install | bash -s -- --install-dir "$FNM_DIR" --skip-shell >/dev/null
  ok "installed $("$fnm" --version)"
fi

# Node's official builds need libatomic.so.1, which a minimal Debian/Ubuntu lacks.
dpkg -s libatomic1 >/dev/null 2>&1 || apt_install libatomic1

# An existing default is kept, even when it is not LTS.
if [[ -e "$FNM_DIR/aliases/default" ]]; then
  did=""
else
  "$fnm" install --lts >/dev/null
  "$fnm" default lts-latest >/dev/null
  did="installed "
fi
node_version="$("$fnm" exec --using default node --version)" || die "node does not run"
ok "${did}node $node_version"
