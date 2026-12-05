#!/usr/bin/env bash
# authorized_keys sync: a managed block that mirrors the desired key set exactly.
# Needs lib/common.sh (log, warn, VPS_STATE_DIR). Safety rules, because this runs over SSH:
#  - nothing is written unless the desired set was built successfully and has at least one key;
#  - lines outside the block are never dropped, except a line whose key is re-added inside the block;
#  - the file is replaced atomically (temp file in the same directory, mode 600, mv).

KEYS_BEGIN="# BEGIN vps managed keys"
KEYS_END="# END vps managed keys"

# keys_parse <line>: sets K_OPTS K_TYPE K_BLOB K_COMMENT. Returns 1 if the line is not a public key.
keys_parse() {
  local line="$1" re m
  re='(^|[[:space:]])((ssh-|ecdsa-|sk-)[[:alnum:]@._-]*)[[:space:]]+([A-Za-z0-9+/]+=*)([[:space:]]+(.*))?$'
  K_OPTS="" K_TYPE="" K_BLOB="" K_COMMENT=""
  [[ "$line" =~ ^[[:space:]]*# ]] && return 1
  [[ "$line" =~ $re ]] || return 1
  m="${BASH_REMATCH[0]}"
  K_TYPE="${BASH_REMATCH[2]}"
  K_BLOB="${BASH_REMATCH[4]}"
  K_COMMENT="${BASH_REMATCH[6]}"
  K_OPTS="${line%"$m"}"
  K_OPTS="${K_OPTS%"${K_OPTS##*[![:space:]]}"}"
  return 0
}

# keys_fp <line>: the ssh-keygen SHA256 fingerprint of one key line ("?" if it cannot be read).
keys_fp() {
  local t fp=""
  t="$(mktemp)"
  printf '%s\n' "$1" >"$t"
  fp="$(ssh-keygen -lf "$t" 2>/dev/null | awk 'NR==1{print $2}')" || true
  rm -f "$t"
  printf '%s\n' "${fp:-?}"
}

# keys_desired: the lines that belong in the managed block. Returns 1 on a failed fetch or no keys.
# KEYS_PROFILE_FILE overrides the host profile's .keys file; set it empty to use none (other users' keys).
keys_desired() {
  local out="" fetched line f="${KEYS_PROFILE_FILE-$VPS_STATE_DIR/hosts/$VPS_PROFILE.keys}"
  if [[ -n "${AUTHORIZED_KEYS_URL:-}" ]]; then
    if ! fetched="$(curl -fsSL --max-time 15 "$AUTHORIZED_KEYS_URL")"; then
      warn "could not fetch $AUTHORIZED_KEYS_URL"
      return 1
    fi
    fetched="${fetched//$'\r'/}"
    local urlkeys=""
    while IFS= read -r line; do
      [[ "$line" =~ ^(ssh-|ecdsa-|sk-) ]] && urlkeys+="$line"$'\n'
    done <<<"$fetched"
    if [[ -z "$urlkeys" ]]; then
      warn "$AUTHORIZED_KEYS_URL returned no keys"
      return 1
    fi
    out="$urlkeys"
  fi
  if [[ -f "$f" ]]; then
    while IFS= read -r line || [[ -n "$line" ]]; do
      line="${line//$'\r'/}"
      [[ -z "${line//[[:space:]]/}" || "$line" =~ ^[[:space:]]*# ]] && continue
      out+="$line"$'\n'
    done <"$f"
  fi
  [[ -n "$out" ]] || { warn "no keys to install (set AUTHORIZED_KEYS_URL or add $f)"; return 1; }
  printf '%s' "$out"
}

# keys_sync [--dry-run] [<file>]
keys_sync() {
  local dry=0 file="" desired line i
  while (($#)); do
    case "$1" in
      --dry-run) dry=1 ;;
      -*) die "keys sync: unknown option $1" ;;
      *) file="$1" ;;
    esac
    shift
  done
  file="${file:-$HOME/.ssh/authorized_keys}"

  desired="$(keys_desired)" || { warn "authorized_keys unchanged"; return 1; }

  # Valid, de-duplicated desired lines; dids/dlines are parallel newline lists.
  local dlines="" dids="" id n=0
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    if ! keys_parse "$line"; then warn "skipping a line that is not a public key"; continue; fi
    id="$K_TYPE $K_BLOB"
    grep -qxF -- "$id" <<<"$dids" && continue
    dids+="$id"$'\n'; dlines+="$line"$'\n'; n=$((n + 1))
  done <<<"$desired"
  ((n > 0)) || { warn "no valid keys to install; authorized_keys unchanged"; return 1; }

  local -a old=()
  if [[ -e "$file" ]]; then
    if [[ ! -f "$file" || ! -r "$file" ]]; then
      warn "cannot read $file; authorized_keys unchanged"
      return 1
    fi
    { while IFS= read -r line || [[ -n "$line" ]]; do old+=("$line"); done; } <"$file" \
      || { warn "reading $file failed; authorized_keys unchanged"; return 1; }
  fi

  # Locate the managed block; anything unusual aborts rather than guessing.
  local b=-1 e=-1 nb=0 ne=0
  for ((i = 0; i < ${#old[@]}; i++)); do
    if [[ "${old[i]}" == "$KEYS_BEGIN" ]]; then nb=$((nb + 1)); ((b < 0)) && b=$i; fi
    if [[ "${old[i]}" == "$KEYS_END" ]]; then ne=$((ne + 1)); ((e < 0)) && e=$i; fi
  done
  if ((nb > 1 || ne > 1 || nb != ne || (nb == 1 && e < b))); then
    warn "$file has a damaged vps block; fix it by hand. authorized_keys unchanged"
    return 1
  fi

  local -a new=()
  local oldids="" outids="" emitted=0 skip
  for ((i = 0; i < ${#old[@]}; i++)); do
    line="${old[i]}"
    if ((b >= 0 && i == b)); then
      new+=("$KEYS_BEGIN")
      while IFS= read -r skip; do [[ -n "$skip" ]] && new+=("$skip"); done <<<"$dlines"
      new+=("$KEYS_END")
      emitted=1
      continue
    fi
    if ((b >= 0 && i > b && i < e)); then
      keys_parse "$line" && oldids+="$K_TYPE $K_BLOB"$'\n'
      continue
    fi
    ((b >= 0 && i == e)) && continue
    if keys_parse "$line"; then
      id="$K_TYPE $K_BLOB"
      if grep -qxF -- "$id" <<<"$dids"; then outids+="$id"$'\n'; continue; fi
    fi
    new+=("$line")
  done
  if ((!emitted)); then
    new+=("$KEYS_BEGIN")
    while IFS= read -r skip; do [[ -n "$skip" ]] && new+=("$skip"); done <<<"$dlines"
    new+=("$KEYS_END")
  fi

  # Report: keys that are new to the file, and block keys that are gone.
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    keys_parse "$line"; id="$K_TYPE $K_BLOB"
    grep -qxF -- "$id" <<<"$oldids" && continue
    grep -qxF -- "$id" <<<"$outids" && continue
    printf '+ %s %s\n' "$(keys_fp "$line")" "$K_COMMENT"
  done <<<"$dlines"
  if ((b >= 0)); then
    for ((i = b + 1; i < e; i++)); do
      keys_parse "${old[i]}" || continue
      id="$K_TYPE $K_BLOB"
      grep -qxF -- "$id" <<<"$dids" && continue
      printf -- '- %s %s\n' "$(keys_fp "${old[i]}")" "$K_COMMENT"
    done
  fi

  ((dry)) && return 0

  local dir tmp
  dir="$(dirname "$file")"
  if [[ ! -d "$dir" ]]; then
    install -d -m 700 "$dir" || { warn "cannot create $dir; authorized_keys unchanged"; return 1; }
  fi
  tmp="$(mktemp "$dir/.authorized_keys.XXXXXX")" || { warn "mktemp in $dir failed; authorized_keys unchanged"; return 1; }
  chmod 600 "$tmp" || { rm -f "$tmp"; warn "chmod of the temp file failed; authorized_keys unchanged"; return 1; }
  printf '%s\n' "${new[@]}" >"$tmp" || { rm -f "$tmp"; warn "writing the temp file failed; authorized_keys unchanged"; return 1; }
  if [[ -f "$file" ]] && cmp -s "$tmp" "$file"; then
    rm -f "$tmp"
    return 0
  fi
  # Verify what is about to replace the file: markers present, and no unmanaged key lost
  # (except those migrated into the block).
  local vb=0 ve=0 vout=0 vi=0 kept=0 expect=0
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ "$line" == "$KEYS_BEGIN" ]] && { vb=1; vi=1; continue; }
    [[ "$line" == "$KEYS_END" ]] && { ve=1; vi=0; continue; }
    ((vi)) && continue
    keys_parse "$line" && vout=$((vout + 1))
  done <"$tmp" || { rm -f "$tmp"; warn "verifying the temp file failed; authorized_keys unchanged"; return 1; }
  vi=0
  for ((i = 0; i < ${#old[@]}; i++)); do
    line="${old[i]}"
    if [[ "$line" == "$KEYS_BEGIN" ]]; then vi=1; continue; fi
    if [[ "$line" == "$KEYS_END" ]]; then vi=0; continue; fi
    ((vi)) && continue
    keys_parse "$line" || continue
    grep -qxF -- "$K_TYPE $K_BLOB" <<<"$dids" || expect=$((expect + 1))
  done
  kept=$vout
  if ((!vb || !ve || kept < expect)); then
    rm -f "$tmp"
    warn "verification of the new $file failed; authorized_keys unchanged"
    return 1
  fi
  mv -f "$tmp" "$file" || { rm -f "$tmp"; warn "replacing $file failed; authorized_keys unchanged"; return 1; }
}

# keys_list [<file>]: one line per key: managed|unmanaged type fingerprint comment [options: ...]
keys_list() {
  local file="${1:-$HOME/.ssh/authorized_keys}" line in=0 kind
  [[ -f "$file" ]] || return 0
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" == "$KEYS_BEGIN" ]]; then in=1; continue; fi
    if [[ "$line" == "$KEYS_END" ]]; then in=0; continue; fi
    keys_parse "$line" || continue
    kind=unmanaged; ((in)) && kind=managed
    printf '%s %s %s %s%s\n' "$kind" "$K_TYPE" "$(keys_fp "$line")" "$K_COMMENT" "${K_OPTS:+ (options: $K_OPTS)}"
  done <"$file"
}

# keys_unmanaged_count [<file>]
keys_unmanaged_count() {
  keys_list "${1:-}" | grep -c '^unmanaged ' || true
}

cmd_keys() {
  local sub="${1:-}"
  shift || true
  case "$sub" in
    list) keys_list "$@" ;;
    sync) keys_sync "$@" ;;
    *) die "usage: vps keys list | vps keys sync [--dry-run]" ;;
  esac
}
