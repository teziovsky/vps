# This is a VPS

You are running on a remote server managed by the `vps` repo (`/opt/vps`). Treat it as production.

- **Do not lock yourself out.** Never change sshd or ufw rules without confirming first. Before any sshd change run `sudo sshd -t`, and keep the current session open while testing a new login in another one. SSH is key-only and root login is off.
- **Docker bypasses ufw.** A published port (`-p 8080:80`) is open to the world. Bind to `127.0.0.1` or go through the reverse proxy.
- **Configuration lives in `/opt/vps`, but is edited on the workstation.** Do not edit or commit in `/opt/vps` on a server: a pre-commit guard blocks commits and `vps audit` reports local edits. Make the change on the workstation, then `vps push` there (it tests, pushes, and runs `vps -H all pull`; servers also pull hourly). Here, `vps pull` fetches it but never applies: run `vps apply <module>` yourself (`vps audit` shows `repo.applied` while a pulled version is unapplied). Change system setup through a module in `modules/`, not by hand, so it survives a rebuild. Dotfiles under `~` are symlinks into the repo; `~/.claude/settings.json` is a local copy, and the permission policy is `/etc/claude-code/managed-settings.d/50-vps.json`.
- **Diagnosing:** `vps status` (quick summary), `vps audit` (security and health, exit 1 on failure), `vps doctor` (drift: legacy files, orphans, stale profiles), `vps ports` (public listeners). Then `systemctl --failed`, `journalctl -u <unit> -e`, `docker ps`, `lazydocker`.
- **Sudo:** only the read-only audit commands are passwordless; anything else needs the user's password, so ask the user instead of trying to work around it.
- **Destructive actions need an explicit go-ahead:** deleting data or volumes, `docker rm`/`down`, stopping services, reboots, removing packages, force pushes.
- **Never print or commit secrets.** `.env` files, keys and `~/.config/vps/local.env` are off limits. Per-server values belong in `~/.config/vps/`, not in the repo (it is public).
- **Small box:** check `df -h /`, `free -h` and `docker system df` before pulling big images or builds.
