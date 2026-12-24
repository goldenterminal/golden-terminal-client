#!/bin/sh
set -eu
umask 077

DEFAULT_BASE="https://mcp.goldenterminal.dev/golden-agent/"
BASE="${GOLDEN_TERMINAL_AGENT_URL:-$DEFAULT_BASE}"
case "$BASE" in */) ;; *) BASE="$BASE/" ;; esac

PAIR_START="${BASE}pair/start"
PAIR_STATUS="${BASE}pair/status"
POLL_URL="${BASE}poll"
RESULT_URL="${BASE}result"

die(){ printf '%s\n' "Golden Terminal: $*" >&2; exit 1; }
need(){ command -v "$1" >/dev/null 2>&1 || die "$1 is required"; }

platform="$(uname -s)"
case "$platform" in
  Darwin) need plutil; need osascript; default_shell=/bin/zsh ;;
  Linux)
    need python3
    need setsid
    python3 -IS -c 'import os, sys; sys.exit(not (os.isatty(1) and os.tcgetpgrp(1) == os.getpgrp()))' ||
      die 'start this session in a foreground terminal (use a terminal when connecting over SSH)'
    default_shell=/bin/sh ;;
  *) die 'foreground Session Mode requires macOS or Linux' ;;
esac

need curl
need mktemp
need awk
need sed
need tr
need tail
need wc

TMP="$(mktemp -d "${TMPDIR:-/tmp}/golden-terminal-session.XXXXXX")"
# Do not inherit an export attribute for secrets from the invoking shell.
unset pair_response PAIR_ID PAIR_SECRET PAIR_URL AGENT_TOKEN
POLL_PID=""
CHILD_PID=""
stop_child(){
  [ -n "$CHILD_PID" ] || return 0
  if [ "$platform" = Linux ]; then
    # A signal can arrive before setsid runs. Also stop the direct child in that case.
    kill -TERM "-$CHILD_PID" 2>/dev/null || kill -TERM "$CHILD_PID" 2>/dev/null || true
    sleep 0.2
    kill -KILL "-$CHILD_PID" 2>/dev/null || kill -KILL "$CHILD_PID" 2>/dev/null || true
  else
    kill "$CHILD_PID" 2>/dev/null || true
  fi
}
cleanup(){
  if [ -n "${POLL_PID:-}" ]; then
    kill "$POLL_PID" >/dev/null 2>&1 || true
    wait "$POLL_PID" 2>/dev/null || true
  fi
  stop_child
  rm -rf "$TMP"
}
trap 'exit 130' INT HUP TERM
trap cleanup EXIT

ESC="$(printf '\033')"
RESET="${ESC}[0m"
YELLOW="${ESC}[93m"
DARK_YELLOW="${ESC}[33m"
WHITE="${ESC}[97m"
GRAY="${ESC}[37m"
DARK_GRAY="${ESC}[90m"
GREEN="${ESC}[32m"
RED="${ESC}[31m"
CYAN="${ESC}[36m"

color_line(){ color="$1"; shift; printf '%s%s%s\n' "$color" "$*" "$RESET"; }
chatgpt_steps(){
  # Derive the public links from the configured origin, never the pairing URL.
  host="${BASE#*://}"
  host="${host%%/*}"
  origin="${BASE%%://*}://${host##*@}"
  color_line "$CYAN" "  Help / Choose app  $origin/customer-auth/account/help"
  color_line "$YELLOW" '  [ NEXT IN CHATGPT ]  Keep this window open to stay connected.'
  color_line "$GRAY" '  Already installed Golden Terminal in ChatGPT? Go to step 4.'
  color_line "$GRAY" '  1. Open https://chatgpt.com/plugins and click + > Add custom MCP server.'
  color_line "$GRAY" '  2. Name it Golden Terminal. Choose OAuth and paste this server URL.'
  color_line "$CYAN" "     $origin/client-mcp"
  color_line "$GRAY" '  3. Review the warning, click Create as a plugin and install it.'
  color_line "$GRAY" '     When prompted, sign in with the same Golden account as here.'
  color_line "$GRAY" '  4. Select Golden Terminal in a new chat and send this message.'
  color_line "$WHITE" '     Show my Golden account reference and available computers.'
  color_line "$WHITE" '     Wait for me to confirm the right computer. Then run hostname'
  color_line "$WHITE" '     and show the result. Do not change anything.'
}
repeat_char(){ ch="$1"; count="$2"; out=""; i=0; while [ "$i" -lt "$count" ]; do out="$out$ch"; i=$((i+1)); done; printf '%s' "$out"; }
# Pin the complete locale: an inherited LC_ALL overrides LC_CTYPE.
case "$platform" in Darwin) ui_locale=en_US.UTF-8 ;; Linux) ui_locale=C.UTF-8 ;; esac
text_len(){ printf '%s' "$1" | LC_ALL="$ui_locale" wc -m | tr -d '[:space:]'; }
truncate_text(){ printf '%s' "$1" | LC_ALL="$ui_locale" sed -E "s/^(.{0,$2}).*/\\1/"; }
pad_text(){ value="$1"; width="$2"; value="$(truncate_text "$value" "$width")"; len="$(text_len "$value")"; spaces=$((width-len)); printf '%s' "$value"; [ "$spaces" -gt 0 ] && repeat_char ' ' "$spaces" || true; }
console_cols(){ cols=""; if [ -r /dev/tty ]; then cols="$(stty size </dev/tty 2>/dev/null | awk '{print $2}' || true)"; fi; case "$cols" in ''|*[!0-9]*) cols=100 ;; esac; [ "$cols" -lt 43 ] && cols=43; [ "$cols" -gt 99 ] && cols=99; printf '%s' "$cols"; }

BOX_WIDTH="$(console_cols)"
BOX_WIDTH=$((BOX_WIDTH-3))
[ "$BOX_WIDTH" -lt 40 ] && BOX_WIDTH=40
[ "$BOX_WIDTH" -gt 96 ] && BOX_WIDTH=96

border(){ left="$1"; right="$2"; printf '%s%s%s%s%s\n' "$DARK_YELLOW" "$left" "$(repeat_char '═' $((BOX_WIDTH-2)))" "$right" "$RESET"; }
box_line(){ color="$1"; shift; text="$*"; inner=$((BOX_WIDTH-4)); printf '%s║ ' "$color"; pad_text "$text" "$inner"; printf ' ║%s\n' "$RESET"; }
wordmark_line(){
  text="$1"; inner=$((BOX_WIDTH-4)); text="$(truncate_text "$text" $((inner-2)))"; len="$(text_len "$text")"
  printf '%s║   %s%s' "$DARK_YELLOW" "$text" "$RESET"
  printf '\r%s║ %s' "$DARK_YELLOW" "$RESET"
  i=1
  while [ "$i" -le "$len" ]; do
    ch="$(printf '%s' "$text" | cut -c "$i")"
    if [ "$ch" = '#' ]; then printf '%s#%s' "$YELLOW" "$RESET"; else printf '\033[C'; fi
    i=$((i+1))
  done
  remain=$((inner-len)); [ "$remain" -gt 0 ] && printf '\033[%sC' "$remain"
  printf ' %s║%s\n' "$DARK_YELLOW" "$RESET"
}
rule(){ title="${1:-}"; inner=$((BOX_WIDTH-2)); if [ -z "$title" ]; then printf '%s╠%s╣%s\n' "$DARK_YELLOW" "$(repeat_char '═' "$inner")" "$RESET"; return; fi; label="[ $title ]"; label_len="$(text_len "$label")"; free=$((inner-label_len)); [ "$free" -lt 0 ] && free=0; left=$((free/2)); right=$((free-left)); printf '%s╠%s%s%s╣%s\n' "$DARK_YELLOW" "$(repeat_char '═' "$left")" "$label" "$(repeat_char '═' "$right")" "$RESET"; }
authority_label(){ if [ "$(id -u)" -eq 0 ]; then printf 'ROOT'; else printf 'STANDARD USER'; fi; }

splash(){
  authority="$1"
  command -v clear >/dev/null 2>&1 && clear || printf '\033[2J\033[H'
  border '╔' '╗'
  if [ "$BOX_WIDTH" -lt 86 ]; then
    box_line "$YELLOW" '>_  GOLDEN TERMINAL'
    box_line "$GRAY" 'Secure local execution for your AI assistant'
    rule 'CAPABILITIES'
    box_line "$GRAY" '[>] Shell & CLI execution'
    box_line "$GRAY" '[N] Network & system inspection'
    box_line "$GRAY" '[F] Files & paths via shell'
    box_line "$GRAY" '[G] Git / Docker / local dev tools'
    box_line "$GRAY" '[*] Browser-paired foreground session'
    rule ''
    box_line "$DARK_GRAY" "SESSION  FOREGROUND   AUTHORITY  $authority"
    box_line "$DARK_YELLOW" 'PRO PREVIEW · MULTI-TARGET · HIGHER LIMITS · ADVANCED OPS'
    border '╚' '╝'
    printf '\n'
    return
  fi
  box_line "$YELLOW" '>_  LOCAL · PRIVATE · USER CONTROLLED'
  box_line "$WHITE" 'WELCOME TO'
  box_line "$DARK_YELLOW" ''
  wordmark_line ' #######   #######   ##        ######    ########  ##    ##'
  wordmark_line '##        ##     ##  ##        ##   ##   ##        ###   ##'
  wordmark_line '##  ####  ##     ##  ##        ##    ##  ######    ## #  ##'
  wordmark_line '##    ##  ##     ##  ##        ##   ##   ##        ##  # ##'
  wordmark_line ' #######   #######   ########  ######    ########  ##   ###'
  box_line "$DARK_YELLOW" ''
  wordmark_line '########  ########  #######   ##   ##  ####  ##    ##   #######   ##'
  wordmark_line '   ##     ##        ##    ##  ### ###   ##   ###   ##  ##     ##  ##'
  wordmark_line '   ##     ######    #######   ## # ##   ##   ## #  ##  #########  ##'
  wordmark_line '   ##     ##        ##  ##    ##   ##   ##   ##  # ##  ##     ##  ##'
  wordmark_line '   ##     ########  ##   ###  ##   ##  ####  ##   ###  ##     ##  ########'
  box_line "$DARK_YELLOW" ''
  box_line "$GRAY" 'Secure local execution for your AI assistant'
  rule 'CAPABILITIES'
  box_line "$GRAY" '[>] Shell & CLI       [N] Network & system       [P] Processes & services'
  box_line "$GRAY" '[F] Files & paths     [G] Git / Docker / dev     [*] Browser-paired session'
  rule ''
  box_line "$DARK_GRAY" "SESSION  FOREGROUND    TARGET  CONNECTED-DEVICE    AUTHORITY  $authority"
  box_line "$DARK_YELLOW" 'PRO PREVIEW · MULTI-TARGET · HIGHER LIMITS · ADVANCED OPS'
  border '╚' '╝'
  printf '\n'
}

state_line(){ color="$1"; label="$2"; value="$3"; printf '  %s[%s●%s] %-18s %s%s%s\n' "$DARK_YELLOW" "$color" "$DARK_YELLOW" "$label" "$color" "$value" "$RESET"; }
activity_width(){ cols="$(console_cols)"; cols=$((cols-2)); [ "$cols" -gt "$BOX_WIDTH" ] && cols="$BOX_WIDTH"; [ "$cols" -lt 40 ] && cols=40; printf '%s' "$cols"; }
clear_idle(){ width="$(activity_width)"; printf '\r'; repeat_char ' ' "$width"; printf '\r'; }
activity_header(){ width="$(activity_width)"; label='  [ LIVE ACTIVITY ] '; line="$label"; remain=$((width-$(text_len "$line"))); [ "$remain" -gt 0 ] && line="$line$(repeat_char '─' "$remain")"; color_line "$DARK_YELLOW" "$line"; note='  Real events only · commands are shown as received · no synthetic activity.'; color_line "$DARK_GRAY" "$(truncate_text "$note" "$width")"; }
sanitize_preview(){ printf '%s' "$1" | tr '\000-\037\177' ' ' | sed 's/[[:space:]][[:space:]]*/ /g;s/^ //;s/ $//'; }
activity(){ symbol="$1"; kind="$2"; color="$3"; shift 3; message="$(sanitize_preview "$*")"; clear_idle; width="$(activity_width)"; clock="$(date '+%H:%M:%S')"; prefix="$(printf '  %s  [%s]  %-8s ' "$clock" "$symbol" "$(printf '%s' "$kind" | tr '[:lower:]' '[:upper:]')")"; available=$((width-$(text_len "$prefix"))); [ "$available" -lt 8 ] && available=8; if [ "$(text_len "$message")" -gt "$available" ]; then keep=$((available-3)); [ "$keep" -lt 1 ] && keep=1; message="$(truncate_text "$message" "$keep")..."; fi; printf '%s%s%s' "$DARK_GRAY" "$prefix" "$RESET"; color_line "$color" "$message"; }
LAST_RESPONSE="$(date '+%H:%M:%S')"
idle(){ frame="$1"; case $((frame%4)) in 0) spinner='|' ;; 1) spinner='/' ;; 2) spinner='-' ;; *) spinner='\' ;; esac; width="$(activity_width)"; line="$(printf '  %s  [%s]  WAITING   Golden Cloud online · waiting for real command · last response %s' "$(date '+%H:%M:%S')" "$spinner" "$LAST_RESPONSE")"; line="$(truncate_text "$line" "$width")"; printf '\r%s' "$DARK_GRAY"; pad_text "$line" "$width"; printf '%s' "$RESET"; }
# Read pairing responses from stdin so the session credentials never enter a file.
json_value(){
  if [ "$platform" = Darwin ]; then
    plutil -extract "$1" raw -o - - 2>/dev/null || true
  else
    python3 -IS -c '
import json, sys
try:
    value = json.load(sys.stdin)
    for key in sys.argv[1].split("."):
        value = value[key]
    if type(value) in (str, int, float):
        sys.stdout.write(str(value))
except (ValueError, TypeError, KeyError):
    pass
' "$1"
  fi
}
json_get(){ json_value "$2" <"$1"; }

# The macOS default browser may be unset or broken. A launch failure must not
# cancel a valid pairing request; the user can still open its temporary URL.
open_pairing_browser(){
  if [ "$platform" = Linux ]; then
    [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] || return 1
    command -v xdg-open >/dev/null 2>&1 || return 1
    # Some desktop launchers wait for the browser to close. Keep pairing responsive.
    xdg-open "$PAIR_URL" </dev/null >/dev/null 2>&1 &
    color_line "$GRAY" '  Browser launch requested using the system default.'
    return 0
  fi
  command -v open >/dev/null 2>&1 || return 1
  if open "$PAIR_URL" >/dev/null 2>&1; then
    color_line "$GREEN" '  Browser launch requested using the system default.'
    return 0
  fi
  for browser in 'Safari' 'Google Chrome' 'Firefox' 'Microsoft Edge' 'Brave Browser' 'Arc' 'Yandex Browser' 'Yandex' 'Chromium' 'Opera' 'Vivaldi' 'Orion'; do
    if open -a "$browser" "$PAIR_URL" >/dev/null 2>&1; then
      color_line "$GREEN" "  Browser launch requested using $browser."
      return 0
    fi
  done
  return 1
}
now_ms(){
  if [ "$platform" = Darwin ]; then
    osascript -l JavaScript -e 'Date.now()' 2>/dev/null | tr -d '\r\n'
  else
    python3 -IS -c 'import time; print(int(time.monotonic() * 1000))'
  fi
}

TOOLS_JSON='[{"name":"targets","title":"Available macOS session","description":"Shows the currently connected foreground macOS session. Session Mode exposes only local; Ctrl+C or closing this terminal disconnects it.","inputSchema":{"type":"object","properties":{},"additionalProperties":false}},{"name":"exec","title":"Run shell command","description":"Runs a bounded command in a child shell with the same macOS user authority as this open Golden Terminal session. No background process control is exposed. Closing this terminal disconnects Golden Terminal.","inputSchema":{"type":"object","properties":{"command":{"type":"string","minLength":1,"maxLength":32768},"target":{"type":"string","enum":["local"],"default":"local"},"cwd":{"type":"string","minLength":1,"maxLength":4096},"timeout":{"type":"number","minimum":0.01,"maximum":25,"default":3}},"required":["command"],"additionalProperties":false}}]'

if [ "$platform" = Linux ]; then
  TOOLS_JSON="$(printf '%s' "$TOOLS_JSON" | sed 's/macOS/Linux/g')"
fi

# Display metadata only. Never persist a machine identifier or session credential.
display_host=$(uname -n 2>/dev/null || true)
display_host=${display_host%%.*}
case "$display_host" in *[!A-Za-z0-9_-]*) display_host="" ;; esac
case "$platform" in Darwin) display_platform=macOS ;; Linux) display_platform=Linux ;; esac

write_poll_body(){
  wait_ms="$1"
  printf '{"wait_ms":%s,"tools":%s}' "$wait_ms" "$TOOLS_JSON" >"$TMP/poll-body.json"
}

poll_once(){
  wait_ms="$1"; animate="$2"
  write_poll_body "$wait_ms"
  : >"$TMP/poll-response.json"; : >"$TMP/poll-code"; : >"$TMP/poll-error"
  # Track curl itself so a local disconnect also closes the relay's pending poll.
  : >"$TMP/poll-http-error"
  printf 'header = "Authorization: AgentSession %s"\n' "$AGENT_TOKEN" |
    curl -q -sS --max-time 25 --config - -H 'Content-Type: application/json' \
      -H "X-Golden-Host: $display_host" -H "X-Golden-Platform: $display_platform" \
      --data-binary @"$TMP/poll-body.json" -o "$TMP/poll-response.json" \
      -w '%{http_code}' "$POLL_URL" >"$TMP/poll-code" 2>"$TMP/poll-error" &
  POLL_PID=$!
  frame=0
  while kill -0 "$POLL_PID" >/dev/null 2>&1; do
    [ "$animate" = "yes" ] && idle "$frame"
    sleep 0.25
    frame=$((frame+1))
  done
  if wait "$POLL_PID"; then rc=0; else rc=$?; fi
  POLL_PID=""
  [ "$animate" = "yes" ] && clear_idle
  code="$(cat "$TMP/poll-code" 2>/dev/null || true)"
  LAST_RESPONSE="$(date '+%H:%M:%S')"
  [ "$rc" -eq 0 ] || return "$rc"
  [ "$code" = "200" ] || { printf '%s' "$code" >"$TMP/poll-http-error"; return 22; }
  return 0
}

check_session_status(){
  if [ "$1" = "403" ] && [ "$2" = "SESSION_DISCONNECTED" ]; then
    activity '○' 'OFFLINE' "$GRAY" 'Session disconnected from My Account.'
    exit 0
  fi
  if [ "$1" = "401" ] || [ "$1" = "403" ]; then
    activity '×' 'AUTH' "$RED" 'Session authorization expired or was revoked.'
    die 'session authorization expired or was revoked. Run the command again.'
  fi
}

post_result(){
  : >"$TMP/result-code"; : >"$TMP/result-response"
  printf 'header = "Authorization: AgentSession %s"\n' "$AGENT_TOKEN" |
    curl -q -sS --max-time 10 --config - -H 'Content-Type: application/json' --data-binary @"$TMP/result.json"       -o "$TMP/result-response" -w '%{http_code}' "$RESULT_URL" >"$TMP/result-code"
  code="$(cat "$TMP/result-code")"
  if [ "$code" != "200" ]; then
    check_session_status "$code" "$(json_get "$TMP/result-response" 'error')"
    die "could not return the result (HTTP $code)"
  fi
}

write_targets_result(){
  request_id="$1"
  cat >"$TMP/result.json" <<EOF
{"request_id":"$request_id","result":{"isError":false,"content":[{"type":"text","text":"{\"status\":\"success\",\"targets\":[{\"name\":\"local\",\"type\":\"local\",\"capabilities\":[\"exec\"]}],\"publication\":{\"client_catalog\":\"unverified_by_server\"}}"}],"structuredContent":{"status":"success","targets":[{"name":"local","type":"local","capabilities":["exec"]}],"publication":{"client_catalog":"unverified_by_server"}}}}
EOF
}

write_invalid_result(){
  request_id="$1"; reason="$2"
  cat >"$TMP/result.json" <<EOF
{"request_id":"$request_id","result":{"isError":true,"content":[{"type":"text","text":"{\"status\":\"error\",\"error\":{\"code\":\"INVALID_ARGUMENT\",\"message\":\"$reason\",\"human_message\":\"$reason\",\"retryable\":false}}"}],"structuredContent":{"status":"error","error":{"code":"INVALID_ARGUMENT","message":"$reason","human_message":"$reason","retryable":false}}}}
EOF
}

if [ "$platform" = Darwin ]; then
cat >"$TMP/build-result.js" <<'JXA'
ObjC.import('Foundation');
function readText(path) {
  const data = $.NSData.dataWithContentsOfFile(path);
  if (!data) return '';
  let text = $.NSString.alloc.initWithDataEncoding(data, $.NSUTF8StringEncoding);
  if (!text) text = $.NSString.alloc.initWithDataEncoding(data, $.NSISOLatin1StringEncoding);
  return text ? ObjC.unwrap(text) : '';
}
function run(argv) {
  const requestId = argv[0];
  const status = argv[1];
  const exitRaw = argv[2];
  const truncated = argv[3] === 'true';
  const stdout = readText(argv[4]);
  const stderr = readText(argv[5]);
  const reason = argv[6] || '';
  const isError = argv[7] === 'true';
  const localExecMs = argv[8] === undefined || argv[8] === '' ? null : Math.max(0, Math.round(Number(argv[8]) || 0));
  const structured = {
    status: status,
    exit_code: exitRaw === 'null' ? null : Number(exitRaw),
    stdout: stdout,
    stderr: stderr,
    truncated: truncated,
    target: 'local'
  };
  if (reason) structured.reason = reason;
  const envelope = {
    request_id: requestId,
    result: {
      isError: isError,
      content: [{type:'text', text:JSON.stringify(structured)}],
      structuredContent: structured
    }
  };
  if (localExecMs !== null) envelope.telemetry = {local_exec_ms: localExecMs};
  return JSON.stringify(envelope);
}
JXA
fi

write_exec_result(){
  request_id="$1"; status="$2"; exit_code="$3"; truncated="$4"; reason="$5"; is_error="$6"; local_exec_ms="${7:-}"
  if [ "$platform" = Linux ]; then
    python3 -IS - "$TMP" "$request_id" "$status" "$exit_code" "$truncated" "$reason" "$is_error" "$local_exec_ms" >"$TMP/result.json" <<'PYTHON'
import json, pathlib, sys

directory, request, status, code, truncated, reason, error, elapsed = sys.argv[1:]
def stream(name):
    data = (pathlib.Path(directory) / name).read_bytes()
    try:
        return data.decode("utf-8")
    except UnicodeDecodeError:
        return data.decode("latin-1")

result = dict(status=status, exit_code=None if code == "null" else int(code),
              stdout=stream("stdout"), stderr=stream("stderr"),
              truncated=truncated == "true", target="local")
if reason:
    result["reason"] = reason
reply = dict(request_id=request, result=dict(isError=error == "true",
             content=[dict(type="text", text=json.dumps(result))], structuredContent=result))
if elapsed:
    reply["telemetry"] = dict(local_exec_ms=int(elapsed))
json.dump(reply, sys.stdout)
PYTHON
    return
  fi
  osascript -l JavaScript "$TMP/build-result.js" "$request_id" "$status" "$exit_code" "$truncated" "$TMP/stdout" "$TMP/stderr" "$reason" "$is_error" "$local_exec_ms" >"$TMP/result.json"
}

execute_task(){
  name="$(json_get "$TMP/poll-response.json" 'name')"
  request_id="$(json_get "$TMP/poll-response.json" 'request_id')"
  [ -n "$request_id" ] || return 2

  if [ "$name" = "targets" ]; then
    activity '>' 'TARGETS' "$YELLOW" 'tool call targets'
    activity '~' 'RUNNING' "$DARK_YELLOW" "connected-device · request $(printf '%s' "$request_id" | cut -c1-8)"
    start_ms="$(now_ms)"
    write_targets_result "$request_id"
    post_result
    end_ms="$(now_ms)"
    elapsed=$((end_ms-start_ms))
    activity '✓' 'SUCCESS' "$GREEN" "success · ${elapsed} ms"
    return
  fi

  if [ "$name" != "exec" ]; then
    activity '>' 'TOOL' "$YELLOW" "tool call $name"
    write_invalid_result "$request_id" 'INVALID_ARGUMENT'
    post_result
    activity '×' 'FAILED' "$RED" 'INVALID_ARGUMENT'
    return
  fi

  command_text="$(json_get "$TMP/poll-response.json" 'args.command')"
  target="$(json_get "$TMP/poll-response.json" 'args.target')"
  cwd="$(json_get "$TMP/poll-response.json" 'args.cwd')"
  timeout="$(json_get "$TMP/poll-response.json" 'args.timeout')"

  [ -n "$command_text" ] || {
    activity '>' 'EXEC' "$YELLOW" 'empty command'
    write_invalid_result "$request_id" 'INVALID_ARGUMENT'
    post_result
    activity '×' 'FAILED' "$RED" 'INVALID_ARGUMENT'
    return
  }

  command_bytes="$(printf '%s' "$command_text" | wc -c | tr -d ' ')"
  [ "$command_bytes" -le 32768 ] || {
    activity '>' 'EXEC' "$YELLOW" 'command exceeds maximum length'
    write_invalid_result "$request_id" 'INVALID_ARGUMENT'
    post_result
    activity '×' 'FAILED' "$RED" 'INVALID_ARGUMENT'
    return
  }

  [ -z "$target" ] || [ "$target" = "local" ] || {
    activity '>' 'EXEC' "$YELLOW" "$(sanitize_preview "$command_text")"
    write_invalid_result "$request_id" 'INVALID_ARGUMENT'
    post_result
    activity '×' 'FAILED' "$RED" 'INVALID_ARGUMENT'
    return
  }

  [ -n "$cwd" ] || cwd="$(pwd)"
  [ -d "$cwd" ] || {
    activity '>' 'EXEC' "$YELLOW" "$(sanitize_preview "$command_text")"
    : >"$TMP/stdout"; : >"$TMP/stderr"
    write_exec_result "$request_id" 'error' 'null' 'false' 'execution_failed' 'true'
    post_result
    activity '×' 'FAILED' "$RED" 'working directory unavailable'
    return
  }

  [ -n "$timeout" ] || timeout=3
  timeout_valid="$(awk -v t="$timeout" 'BEGIN{if(t+0==t && t>=0.01 && t<=25)print "yes";else print "no"}')"
  [ "$timeout_valid" = "yes" ] || {
    activity '>' 'EXEC' "$YELLOW" "$(sanitize_preview "$command_text")"
    write_invalid_result "$request_id" 'INVALID_ARGUMENT'
    post_result
    activity '×' 'FAILED' "$RED" 'INVALID_ARGUMENT'
    return
  }
  timeout_sec="$(awk -v t="$timeout" 'BEGIN{v=int(t);if(v<t)v++;if(v<1)v=1;print v}')"

  preview="$(sanitize_preview "$command_text")"
  activity '>' 'EXEC' "$YELLOW" "$preview"
  activity '~' 'RUNNING' "$DARK_YELLOW" "connected-device · request $(printf '%s' "$request_id" | cut -c1-8)"

  shell_bin="${SHELL:-$default_shell}"
  [ -x "$shell_bin" ] || shell_bin="$default_shell"
  : >"$TMP/stdout"; : >"$TMP/stderr"; : >"$TMP/stdout.all"; : >"$TMP/stderr.all"
  start_ms="$(now_ms)"
  start_s="$(date '+%s')"
  if [ "$platform" = Linux ]; then
    deadline_ms=$((start_ms + $(awk -v t="$timeout" 'BEGIN{printf "%.0f", t*1000}')))
  fi
  (
    cd "$cwd" || exit 125
    if [ "$platform" = Linux ]; then exec setsid "$shell_bin" -c "$command_text"; fi
    exec "$shell_bin" -c "$command_text"
  ) >"$TMP/stdout.all" 2>"$TMP/stderr.all" &
  CHILD_PID=$!

  timed_out=no
  while kill -0 "$CHILD_PID" >/dev/null 2>&1; do
    if [ "$platform" = Linux ]; then
      [ "$(now_ms)" -lt "$deadline_ms" ] || timed_out=yes
    else
      now_s="$(date '+%s')"
      [ $((now_s-start_s)) -lt "$timeout_sec" ] || timed_out=yes
    fi
    if [ "$timed_out" = yes ]; then
      stop_child
      break
    fi
    sleep 0.1
  done

  if wait "$CHILD_PID"; then exit_code=0; else exit_code=$?; fi
  CHILD_PID=""
  end_ms="$(now_ms)"
  elapsed=$((end_ms-start_ms))

  stdout_size="$(wc -c <"$TMP/stdout.all" | tr -d ' ')"
  stderr_size="$(wc -c <"$TMP/stderr.all" | tr -d ' ')"
  truncated=false
  [ "$stdout_size" -gt 16384 ] && truncated=true
  [ "$stderr_size" -gt 16384 ] && truncated=true
  tail -c 16384 "$TMP/stdout.all" >"$TMP/stdout" 2>/dev/null || cp "$TMP/stdout.all" "$TMP/stdout"
  tail -c 16384 "$TMP/stderr.all" >"$TMP/stderr" 2>/dev/null || cp "$TMP/stderr.all" "$TMP/stderr"

  if [ "$timed_out" = "yes" ]; then
    write_exec_result "$request_id" 'error' 'null' "$truncated" 'timeout' 'true' "$elapsed"
    post_result
    activity '×' 'FAILED' "$RED" "timeout · ${elapsed} ms · stdout ${stdout_size} B · stderr ${stderr_size} B"
    return
  fi

  if [ "$exit_code" -eq 0 ]; then
    write_exec_result "$request_id" 'success' "$exit_code" "$truncated" '' 'false' "$elapsed"
    post_result
    detail="exit 0 · ${elapsed} ms · stdout ${stdout_size} B · stderr ${stderr_size} B"
    [ "$truncated" = "true" ] && detail="$detail · truncated"
    activity '✓' 'SUCCESS' "$GREEN" "$detail"
  else
    write_exec_result "$request_id" 'error' "$exit_code" "$truncated" 'execution_failed' 'true' "$elapsed"
    post_result
    detail="exit $exit_code · ${elapsed} ms · stdout ${stdout_size} B · stderr ${stderr_size} B"
    [ "$truncated" = "true" ] && detail="$detail · truncated"
    activity '×' 'FAILED' "$RED" "$detail · execution_failed"
  fi
}

AUTHORITY="$(authority_label)"
splash "$AUTHORITY"
state_line "$CYAN" 'Local user' "$(id -un)"
state_line "$GRAY" 'Authority' "$AUTHORITY"
state_line "$YELLOW" 'Golden Cloud' 'CONNECTING'
printf '\n'
color_line "$DARK_GRAY" '  Creating a temporary browser pairing request...'

pair_response="$(curl -q -fsS --max-time 10 -H 'Content-Type: application/json' --data '{}' "$PAIR_START")" || die 'pairing service is unavailable'
PAIR_ID="$(printf '%s' "$pair_response" | json_value pair_id)"
PAIR_SECRET="$(printf '%s' "$pair_response" | json_value pair_secret)"
PAIR_URL="$(printf '%s' "$pair_response" | json_value pair_url)"
EXPIRES="$(printf '%s' "$pair_response" | json_value expires_in)"
unset pair_response
[ -n "$PAIR_ID" ] && [ -n "$PAIR_SECRET" ] && [ -n "$PAIR_URL" ] || die 'pairing service returned an invalid response'
case "$PAIR_URL" in
  https://*|http://localhost:*/*|http://127.0.0.1:*/*) ;;
  *) die 'pairing service returned an invalid browser link' ;;
esac

state_line "$YELLOW" 'Browser pairing' 'WAITING FOR AUTHORIZATION'
color_line "$GRAY" '  Opening a browser so you can sign in to Golden and confirm this computer...'
if open_pairing_browser; then
  color_line "$DARK_GRAY" '  If no browser window appears, open this link manually:'
else
  color_line "$YELLOW" '  No browser could be launched automatically. Open this link manually:'
fi
printf '  %s\n' "$PAIR_URL"
color_line "$DARK_GRAY" '  This pairing link is temporary. Do not share it. Keep this terminal open.'

case "$EXPIRES" in ''|*[!0-9]*) EXPIRES=300 ;; esac
deadline=$(( $(date '+%s') + EXPIRES ))
AGENT_TOKEN=""
while [ "$(date '+%s')" -lt "$deadline" ]; do
  printf '{"pair_id":"%s"}' "$PAIR_ID" >"$TMP/pair-status-body.json"
  pair_response="$(printf 'header = "Authorization: Pair %s"\n' "$PAIR_SECRET" |
    curl -q -fsS --max-time 10 --config - -H 'Content-Type: application/json' \
      --data-binary @"$TMP/pair-status-body.json" "$PAIR_STATUS")" || die 'pairing status check failed'
  status="$(printf '%s' "$pair_response" | json_value status)"
  if [ "$status" = "paired" ]; then
    AGENT_TOKEN="$(printf '%s' "$pair_response" | json_value agent_token)"
    [ -n "$AGENT_TOKEN" ] && break
  fi
  sleep 1
done
unset pair_response PAIR_SECRET PAIR_URL
[ -n "$AGENT_TOKEN" ] || die 'pairing expired. Run the command again.'

printf '\n'
state_line "$GREEN" 'Browser pairing' 'AUTHORIZED'
state_line "$YELLOW" 'Golden Cloud' 'CONNECTING SESSION'

first=yes
while :; do
  if [ "$first" = "yes" ]; then wait_ms=0; animate=no; else wait_ms=15000; animate=yes; fi

  if poll_once "$wait_ms" "$animate"; then
    :
  else
    rc=$?
    clear_idle
    code="$(cat "$TMP/poll-http-error" 2>/dev/null || true)"
    detail="$(json_get "$TMP/poll-response.json" 'error')"
    check_session_status "$code" "$detail"
    if [ "$code" = "429" ]; then
      activity '×' 'BUSY' "$YELLOW" 'Another foreground device session is still active for this account.'
      die 'another device session is still active. View your connected computers in My Account at https://mcp.goldenterminal.dev/customer-auth/account#connections, then close the other session and retry.'
    fi
    if [ "$first" = "yes" ]; then
      [ -n "$code" ] && die "could not connect the session (HTTP $code${detail:+ · $detail})"
      die "could not connect the session (transport error $rc)"
    fi
    activity '!' 'RETRY' "$YELLOW" 'Golden Cloud connection interrupted · retrying in 1s'
    sleep 1
    continue
  fi

  status="$(json_get "$TMP/poll-response.json" 'status')"
  if [ "$status" != idle ]; then
    [ -n "$(json_get "$TMP/poll-response.json" 'request_id')" ] &&
      [ -n "$(json_get "$TMP/poll-response.json" 'name')" ] || die 'invalid session response'
  fi
  if [ "$first" = "yes" ]; then
    first=no
    printf '\n'
    state_line "$GREEN" 'Golden Cloud' 'ONLINE'
    state_line "$GREEN" 'Local session' 'ACTIVE'
    state_line "$GREEN" 'Target' 'CONNECTED-DEVICE'
    printf '\n'
    chatgpt_steps
    printf '\n'
    activity_header
    activity '✓' 'SESSION' "$GREEN" 'Foreground runtime connected to Golden Cloud.'
    activity '✓' 'CONTROL' "$GREEN" "Authority $AUTHORITY · Ctrl+C or close this terminal to disconnect."
  fi

  [ "$status" = "idle" ] && continue
  execute_task
done


