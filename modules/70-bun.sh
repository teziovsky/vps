#!/usr/bin/env bash
source "$(dirname "$0")/../lib/common.sh"

if [[ -x "$HOME/.bun/bin/bun" ]]; then
  ok "bun $("$HOME/.bun/bin/bun" --version)"
else
  curl -fsSL https://bun.sh/install | bash >/dev/null
  ok "installed bun $("$HOME/.bun/bin/bun" --version)"
fi

# --trust: pnpm's install script sets up its native binary.
if [[ -x "$HOME/.bun/bin/pnpm" ]]; then
  ok "pnpm"
else
  "$HOME/.bun/bin/bun" add -g --trust pnpm@latest >/dev/null
  ok "installed pnpm"
fi
