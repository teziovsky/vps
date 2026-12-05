# shellcheck shell=bash
# Pushover notifications. Source it; never run it.
# NOTIFY_PUSHOVER_TOKEN / NOTIFY_PUSHOVER_USER belong in ~/.config/vps/local.env only.

notify_configured() { [[ -n "${NOTIFY_PUSHOVER_TOKEN:-}" && -n "${NOTIFY_PUSHOVER_USER:-}" ]]; }

# _curl_cfg_quote <value>: a value as a curl config string (newlines dropped, " and \ escaped).
_curl_cfg_quote() {
  local v="${1//$'\n'/}"
  v="${v//$'\r'/}"
  v="${v//\\/\\\\}"
  v="${v//\"/\\\"}"
  printf '"%s"' "$v"
}

# notify <title> <message>: no-op (returns 0) without credentials.
# Credentials go to curl on stdin (--config -), never argv, where other users could read them.
notify() {
  notify_configured || return 0
  {
    printf 'form-string = %s\n' "$(_curl_cfg_quote "token=$NOTIFY_PUSHOVER_TOKEN")"
    printf 'form-string = %s\n' "$(_curl_cfg_quote "user=$NOTIFY_PUSHOVER_USER")"
  } | curl --config - -fsS --max-time 15 \
    --form-string "title=$1" --form-string "message=$2" \
    https://api.pushover.net/1/messages.json >/dev/null
}
