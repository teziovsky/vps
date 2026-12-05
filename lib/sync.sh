# shellcheck shell=bash
# One-way sync helpers: the workstation edits, servers only pull. Source it; never run it.
# Needs lib/common.sh (log, warn, die, VPS_STATE_DIR).

# is_git_repo <dir>: <dir> itself holds a usable git repository (not merely a path inside another one).
is_git_repo() {
  [[ -e "$1/.git" ]] && git -C "$1" rev-parse --git-dir >/dev/null 2>&1
}

# repo_dirty_paths <dir>: changed paths (porcelain "XY path" lines minus the status), one per line.
repo_dirty_paths() {
  git -C "$1" status --porcelain 2>/dev/null | cut -c4-
}

# repo_state <dir>: "clean|dirty <ahead> <behind>" against @{u} (0 0 without an upstream).
repo_state() {
  local dir="$1" state=clean counts ahead=0 behind=0
  [[ -n "$(git -C "$dir" status --porcelain 2>/dev/null)" ]] && state=dirty
  if counts="$(git -C "$dir" rev-list --left-right --count 'HEAD...@{u}' 2>/dev/null)"; then
    read -r ahead behind <<<"$counts"
  fi
  echo "$state $ahead $behind"
}

# repo_pull <dir>: fetch and fast-forward, even with a dirty tree (git itself refuses a merge that would
# overwrite a local change). Never stashes, resets or discards.
# 0 = updated or current, tree clean; 2 = merged/current but the tree is dirty (paths printed); 1 = failed.
repo_pull() {
  local dir="$1" paths err
  if ! git -C "$dir" rev-parse --abbrev-ref '@{u}' >/dev/null 2>&1; then
    warn "$dir: no upstream branch to pull from"
    return 1
  fi
  if ! git -C "$dir" fetch -q; then
    warn "$dir: fetch failed"
    return 1
  fi
  if ! err="$(git -C "$dir" merge --ff-only -q '@{u}' 2>&1 >/dev/null)"; then
    warn "$dir: cannot fast-forward (diverged, or a local change overlaps the incoming one); not updated"
    [[ -z "$err" ]] || printf '    %s\n' "$err" >&2
    return 1
  fi
  paths="$(repo_dirty_paths "$dir")"
  if [[ -n "$paths" ]]; then
    warn "$dir has local changes (move them to the workstation):"
    printf '    %s\n' $paths >&2
    return 2
  fi
  return 0
}

# ---- applied stamp ----------------------------------------------------------
# The commit last applied in full goes to $VPS_STATE_DIR/applied; `vps audit` compares against it.
applied_stamp_write() {
  is_git_repo "$VPS_ROOT" || return 0
  mkdir -p "$VPS_STATE_DIR"
  git -C "$VPS_ROOT" rev-parse HEAD >"$VPS_STATE_DIR/applied" 2>/dev/null || true
}

# install_commit_guard <dir>: point the repo at the pre-commit hook that blocks commits (servers only pull).
install_commit_guard() {
  git -C "$1" config core.hooksPath "$VPS_ROOT/dotfiles/git-hooks"
}

# ---- hosts repo -------------------------------------------------------------
hosts_dir() { echo "$VPS_STATE_DIR/hosts"; }

# hosts_sync [git-url]: pull the private hosts repo; with a URL and no repo, (re)clone it.
hosts_sync() {
  local dir url="${1:-}" bak=""
  dir="$(hosts_dir)"
  if is_git_repo "$dir"; then
    repo_pull "$dir"
    return
  fi
  [[ -n "$url" ]] || die "no git repo in $dir; run: vps hosts sync <git-url>"
  mkdir -p "$VPS_STATE_DIR"
  if [[ -e "$dir" ]]; then
    bak="$dir.bak-$(date +%Y%m%d-%H%M%S)"
    mv "$dir" "$bak"
    warn "moved existing $dir to $bak"
  fi
  git clone -q "$url" "$dir" || {
    rm -rf "$dir"
    [[ -z "$bak" ]] || mv "$bak" "$dir"
    die "clone failed; restored $dir"
  }
  ok "cloned hosts repo into $dir"
  if [[ "${VPS_ROLE:-server}" == server ]]; then
    install_commit_guard "$dir" && ok "commit guard active in $dir" || warn "could not set the commit guard in $dir"
  fi
}

cmd_hosts() {
  case "${1:-}" in
    sync) shift; hosts_sync "$@" ;;
    *) die "usage: vps hosts sync [git-url]" ;;
  esac
}

# cmd_pull: update this repo and the hosts repo; never applies. 1 if any pull failed.
cmd_pull() {
  local rc bad=0 dir
  repo_pull "$VPS_ROOT" && rc=0 || rc=$?
  ((rc != 1)) || bad=1
  dir="$(hosts_dir)"
  if is_git_repo "$dir"; then
    repo_pull "$dir" && rc=0 || rc=$?
    ((rc != 1)) || bad=1
  fi
  return "$bad"
}
