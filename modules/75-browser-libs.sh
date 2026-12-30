#!/usr/bin/env bash
# System libraries and a font that headless Chromium needs (T3 Code's preview, Playwright). No browser is installed.
# Not in the default profiles: add `browser-libs` to MODULES in the host's profile.
source "$(dirname "$0")/../lib/common.sh"

packages=(libnspr4 libnss3 libatk1.0-0t64 libatk-bridge2.0-0t64 libatspi2.0-0t64 libxcomposite1 libxdamage1 libxfixes3
  libxrandr2 libgbm1 libxkbcommon0 libasound2t64 fonts-dejavu-core)

missing=()
for pkg in "${packages[@]}"; do
  # Releases before Debian 13 and Ubuntu 24.04 have the same libraries without the t64 suffix.
  dpkg -s "$pkg" >/dev/null 2>&1 || dpkg -s "${pkg%t64}" >/dev/null 2>&1 || missing+=("$pkg")
done
if ((${#missing[@]} == 0)); then
  ok "browser libraries"
  exit 0
fi

apt_update_once
for i in "${!missing[@]}"; do
  apt-cache show "${missing[i]}" >/dev/null 2>&1 || missing[i]="${missing[i]%t64}"
done
apt_install "${missing[@]}"
ok "installed browser libraries: ${missing[*]}"
