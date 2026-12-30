# vps

One repo that turns a fresh Debian/Ubuntu VPS into *your* server: shell, git, ssh, Claude, bun, Docker, the `apps` CLI — plus the hardening and update routine a production box needs. The same repo manages every server; `hosts/<name>.env` says which parts each one gets.

## New server

As root on the fresh VPS (the repo must be reachable over https; it holds no secrets):

```bash
curl -fsSL https://raw.githubusercontent.com/<owner>/vps/main/bootstrap.sh | VPS_USER=<login> bash
```

This creates the login user with root's SSH keys, clones the repo to `/opt/vps`, and runs `vps apply` as that user. Afterwards:

1. Add the printed public key (`~/.ssh/id_ed25519_github.pub`) to GitHub, then `vps apply apps` if the profile has apps.
2. **Open a second terminal and log in as the new user before closing the root session** — sshd is now key-only and root login is off.
3. `claude` login once (interactive).

Existing machine: `sudo install -d -o "$USER" -g "$USER" /opt/vps && git clone <your-git-url> /opt/vps && /opt/vps/vps apply`. Your current `~/.zshrc`, `~/.zsh_configs`, `~/.vimrc`, `~/.gitconfig` are moved to `~/.vps-backup/<timestamp>/` and replaced by symlinks into this repo.

## Workflow: edit on the workstation, servers pull

Configuration changes happen **only on the workstation** (your laptop's clone of this repo). Servers never push.

```bash
vps push             # run the tests (when Docker is available), git push this repo and the hosts repo, then `vps -H all pull`
```

- Servers run an hourly user timer `vps-pull` (module `repo-sync`) that fast-forwards this repo and the hosts repo. `vps pull` **never applies**: module changes still need a human `vps apply`. `vps audit` shows `repo.applied` when a pulled version has not been applied yet, and `repo.fetched` / `hosts.fetched` when a repo has not been fetched for over 26 hours (a stuck or failing timer).
- On servers a pre-commit hook (`VPS_ROLE=server`, the default) blocks commits in `/opt/vps` and in the hosts repo, and `vps audit` reports a dirty tree. On a workstation set `VPS_ROLE=workstation` in `~/.config/vps/local.env`.
- Dotfiles (`~/.zshrc`, ...) are symlinks into the repo; `~/.claude/settings.json` is a local copy (see below).

## Daily use

```bash
vps audit [--json] [--notify]   # security + health check, exit 1 on failure
vps status [--json]             # one-screen summary, no root, no network
vps ports                       # public listening ports vs PORTS_EXPECTED
vps doctor                      # read-only drift report: legacy files, orphans, stale profiles, repos
vps apply [module...] [--dry-run]   # re-run everything or some modules; safe to repeat
vps update [--yes]              # apt full-upgrade (asks before removals), bun/claude, pull, re-apply
vps pull                        # fast-forward this repo and the hosts repo, never applies
vps reboot [--at HH:MM] [--yes] # reboot now or at a time
vps links                       # check/repair the dotfile symlinks
vps list | profile [name] | init   # inspect modules, switch profile, wizard
```

`vps help` lists every command. On a macOS workstation (`/bin/bash` 3.2) only `-H` and `push` work; there `vps help` shows just those, and other commands exit 2 (run them as `vps -H <host> <cmd>`).

### Several servers from the workstation

List ssh aliases, one per line, in `~/.config/vps/remotes`, then:

```bash
vps -H server1,server2 audit    # run any command on some hosts
vps -H all status               # all aliases from the remotes file
```

### Keys and users

```bash
vps keys list                   # managed and unmanaged authorized_keys entries, with fingerprints
vps keys sync [--dry-run]       # make the managed block match the sources
vps user list                   # login users: sudo, docker, locked, key count
vps user add <name> [--sudo] [--docker] [--keys-url URL]
vps user lock <name>            # lock password, expire account, shell nologin
vps user remove <name> [--purge] [--yes]
```

`keys sync` owns a **managed block** in `~/.ssh/authorized_keys`: it holds the keys from `AUTHORIZED_KEYS_URL` plus an optional `<profile>.keys` file in the private hosts dir. A key removed from the sources is revoked on the next sync. Keys outside the block are kept (a copy of a key that is now managed moves into the block). A sync is refused if no valid keys remain or if an unmanaged key would be lost, and a failed fetch leaves the file unchanged.

## Sudo model

`vps audit` needs root for a few read-only commands. Module `sudo` installs a narrow NOPASSWD allowlist for exactly those (`sshd -T`, `ufw status`, `fail2ban-client status`), validated with `visudo -cf`. Everything else asks for the password. `SUDO_NOPASSWD` in the profile:

- `audit` (default): the allowlist only. The broad passwordless rule from bootstrap is dropped once the user has a password.
- `all`: also keep full passwordless sudo.
- `no`: neither.

The broad rule is never removed while the user has no usable password, so you cannot lock yourself out. Without privilege, audit checks report `unknown` instead of failing.

## LXC containers

`systemd-detect-virt` is used to detect LXC guests (for example on shared VPS platforms). There the `sysctl` module and swap creation are skipped (the kernel settings are read-only), and `lxc-units` is enabled automatically: it masks units that cannot work in a container (`sys-kernel-config.mount`, `sys-kernel-debug.mount`, `systemd-remount-fs`, `xfs_scrub_all`, and `snapd` when no snaps are installed) so `vps audit` stays clean. `xfs_scrub_all` matters most: in a container it hangs, and when needrestart restarts it after an upgrade, `unattended-upgrade` waits on it forever and keeps the apt lock. `vps audit` reports such a hang as `updates.stuck`.

## Audit timer and notifications

`vps audit --notify` sends a Pushover message when the set of failing checks changes. The `audit-timer` module installs a daily user timer that runs it. It is **off by default**: add `audit-timer` to `MODULES` in the host's profile, then `vps apply audit-timer`. `NOTIFY_PUSHOVER_TOKEN` and `NOTIFY_PUSHOVER_USER` go in `~/.config/vps/local.env` only, never in a profile or this repo; without both, notifications are skipped.

## Modules (`modules/NN-name.sh`, run in order)

| Module | What it does |
| --- | --- |
| `base` | packages (zsh, git, curl, rg, fzf, eza, bat, delta…), timezone, locale, time sync, optional swap |
| `dotfiles` | symlinks `~/.zshrc`, `~/.zsh_configs`, `~/.vimrc`, `~/.gitconfig`, `~/.ssh/config` and the Claude status line into this repo; installs Claude permissions as `/etc/claude-code/managed-settings.d/50-vps.json` and seeds `~/.claude/settings.json` as a local copy |
| `ssh-client` | a per-server GitHub key; the managed block of public keys in `authorized_keys` (`AUTHORIZED_KEYS_URL`, see `vps keys`) |
| `ssh-harden` | key-only login, no root, `AllowUsers`; refuses to run if the user has no key; validates with `sshd -t` |
| `sudo` | NOPASSWD allowlist for audit reads (see Sudo model) |
| `tailscale` | Tailscale SSH, only when Tailscale is installed and logged in |
| `firewall` | ufw: deny in, allow out, SSH rate-limited, profile's ports |
| `fail2ban` | sshd jail via the systemd journal |
| `auto-updates` | unattended security upgrades, needrestart, optional timed reboot |
| `sysctl` | network/kernel hardening (leaves `ip_forward` for Docker) |
| `shell` | zsh plugins, starship, mcfly, login shell → zsh |
| `git` | git config and hooks; delta as pager (plain `less` if missing) |
| `bun` | Bun and pnpm |
| `claude` | the Claude Code CLI |
| `fnm` | fnm in `~/.local/share/fnm`, Node LTS as the default (an existing default is kept) |
| `browser-libs` | system libraries and a font for headless Chromium (T3 Code's preview, Playwright); installs no browser (off by default) |
| `docker` | Docker Engine, log rotation, docker group, lazydocker, weekly `docker system prune` timer (never volumes; `DOCKER_PRUNE=false` to skip) |
| `openbot-firewall` | nftables table that keeps the OpenBot container off the host, LAN and tailnet (off by default) |
| `lxc-units` | masks units that cannot run in LXC (automatic there) |
| `repo-sync` | servers: hourly `vps pull` timer and commit guard |
| `audit-timer` | daily `vps audit --notify` timer (off by default) |
| `apps` | clones the repo in `APPS_REPO` (if set) and installs its `apps` CLI, if it has one |

A failing module does not stop the run; `vps apply` lists what failed and how to retry.

## Profiles and the private hosts repo

`hosts/default.env` holds generic defaults. Server-specific profiles are **not** kept in this public repo. They live in `$XDG_CONFIG_HOME/vps/hosts` (default `~/.config/vps/hosts`), which can be a private git repo (for example `vps-hosts`). Manage it with:

```bash
vps hosts sync <your-git-url>   # first time: clone it; afterwards just `vps hosts sync` (or `vps pull`)
```

It holds `<name>.env` profiles (picked by `VPS_PROFILE`, then `~/.config/vps/profile`, then the hostname) and optional `<name>.keys` files. Machine-only values and secrets go in `~/.config/vps/local.env`, which is not in any repo. On a fresh server pass a one-off module list with `VPS_MODULES="..."`. Per-machine shell tweaks go in `~/.zshrc.local`, git tweaks in `~/.gitconfig.local`.

## Things to know

- **Docker bypasses ufw.** A published port (`-p 8080:80`) is open to the world no matter what `ufw status` says. Bind to `127.0.0.1` or go through the reverse proxy.
- **Backup monitoring:** set `BACKUP_PATH` (and `BACKUP_MAX_AGE_HOURS`, default 26) in your profile; `vps audit` fails if the newest file there is too old.
- **Claude on the server** gets `~/.claude/CLAUDE.md` (server rules). Its deny/ask permissions are installed as a managed policy, `/etc/claude-code/managed-settings.d/50-vps.json`, which local settings cannot override. `~/.claude/settings.json` is a local copy seeded from the repo; your local edits are kept.
- **Security updates are automatic, reboots are not** (`AUTO_REBOOT=false`). `vps audit` warns when a reboot is pending.
- **Nothing secret lives here.** SSH private keys, Claude logins and `.env` files stay on each server; `apps backup` covers app state.
- `AUTHORIZED_KEYS_URL` trusts every key on that GitHub account. Remove old keys from GitHub when you retire a device (`vps keys sync` then revokes it from the managed block).
