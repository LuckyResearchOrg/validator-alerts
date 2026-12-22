#!/bin/bash
# ============================================================
# CELESTIA VALIDATOR + FIBRE MONITOR & ALERT
# Version: 1.0.2
# Author: LuckyResearch Labs
# Checks validator and Fibre health. Alerts via Telegram + Discord,
# and pages critical problems through PagerDuty (phone call).
# Run via cron every 2 minutes.
#
# One script for every setup; the config file decides the role:
#   Validator server:          CHECK_NODE=true,  SERVICES="celestia-appd"
#   Separate Fibre server:     CHECK_NODE=false, SERVICES="fibre"
#   Validator + Fibre on one:  CHECK_NODE=true,  SERVICES="celestia-appd fibre"
# With two servers, let each one check the other with TCP_CHECKS, so if
# one machine dies completely, the other one still pages you.
# See the examples/ folder for ready-made config files.
#
# Usage:
#   celestia-monitor.sh                    normal run (cron)
#   celestia-monitor.sh --dry-run          run all checks, print result, send nothing
#   celestia-monitor.sh --test             send a test message to Telegram/Discord
#   celestia-monitor.sh --test-pd          send a test page to PagerDuty
#   celestia-monitor.sh --maintenance 30   pause PagerDuty paging for 30 minutes
#   celestia-monitor.sh --maintenance off  resume PagerDuty paging
#
# Secrets and local values go in /etc/celestia-monitor.conf (owner root, chmod 600).
# The script refuses to load that file if anyone but root can write to it.
# Anything set there overrides the defaults below, so you can replace
# this script on updates without re-entering tokens.
# ============================================================

# ---------------- CONFIG (defaults) ------------------------
# Telegram
TELEGRAM_BOT_TOKEN=""
TELEGRAM_CHAT_ID=""

# Discord (optional, leave empty to disable)
DISCORD_WEBHOOK_URL=""

# PagerDuty Events API v2 integration key (32 chars). Empty = no paging.
PAGERDUTY_ROUTING_KEY=""
# EU accounts use https://events.eu.pagerduty.com/v2/enqueue
PD_EVENTS_URL="https://events.pagerduty.com/v2/enqueue"
# Issue keys that page by phone (regex). Everything else stays on Telegram/Discord.
PD_CRITICAL_KEYS='^(svc_.*|rpc|stall|catching_up|behind|missed|jailed|fibre_port|tcp_.*|diskfull_.*)$'
# A critical problem must be seen on this many runs in a row before paging
# (2 runs = about 4 minutes with a 2-minute cron). Avoids pages for short blips.
PD_MIN_RUNS=2

# Label shown in alerts
NETWORK_LABEL="Celestia"

# true on the validator server, false on a server that only runs Fibre
CHECK_NODE=true

# Node (only used when CHECK_NODE=true)
HOME_DIR="/root/.celestia-app"
BIN="/root/go/bin/celestia-appd"
LOCAL_RPC="http://127.0.0.1:26657"

# Validator operator address (celestiavaloper1...), used for the jailed check.
# Leave empty to skip the jailed check.
VALOPER_ADDRESS=""

# Optional public RPC for a network height reference (leave empty to skip)
PUBLIC_RPC=""
BLOCK_DIFF_THRESHOLD=10

# systemd services that must be active
SERVICES="celestia-appd"

# Fibre (Fibre checks only run when the fibre service is active on this host)
FIBRE_PORT=7980
FIBRE_HOME=""

# Disks to check (space separated mount points)
DISK_PATHS="/"

# TCP endpoints that must accept connections (space separated host:port)
TCP_CHECKS=""

# mTLS certificates to watch for expiry (space separated paths)
CERT_FILES=""
CERT_WARN_DAYS=30

# Kernel log lines that indicate network card problems (leave empty to skip)
NIC_LOG_PATTERN="Tx Unit Hang|Reset adapter|tx timeout|NIC Link is Down"

# Thresholds
DISK_THRESHOLD=80          # percent used: Telegram warning
DISK_CRIT_THRESHOLD=95     # percent used: phone page
MISSED_ABS_THRESHOLD=100   # missed blocks in the current signing window
MISSED_DELTA_THRESHOLD=10  # new missed blocks since the previous run
FIBRE_CONN_THRESHOLD=200   # established connections on the Fibre port
FIBRE_WARN_THRESHOLD=20    # Fibre WARN lines in the last 5 minutes
STALL_SECONDS=60           # block height must advance within this time

# State directory (survives reboots, unlike /tmp)
STATE_DIR="/var/lib/celestia-monitor"

# Local overrides and secrets
CONF_FILE="/etc/celestia-monitor.conf"
# -----------------------------------------------------------

# Files this script creates (state, lock) are readable by root only.
umask 077

MODE="run"
case "$1" in
    --dry-run)     MODE="dry" ;;
    --test)        MODE="test" ;;
    --test-pd)     MODE="testpd" ;;
    --maintenance) MODE="maint" ;;
esac

# The config is loaded as bash code, so it must be owned by root and
# writable by root only. Otherwise anyone who can edit it could run
# commands as root: refuse to load it and stop.
CONF_WARN=""
if [ -e "$CONF_FILE" ]; then
    read -r conf_uid conf_mode < <(stat -L -c '%u %a' "$CONF_FILE" 2>/dev/null)
    if [ "${conf_uid:-x}" != "0" ] || ! [[ "$conf_mode" =~ ^[0-7]+$ ]] || [ $(( 8#$conf_mode & 8#022 )) -ne 0 ]; then
        msg="${CONF_FILE} must be owned by root and writable only by root (now: owner uid ${conf_uid:-?}, mode ${conf_mode:-?}). Not loading it. Fix with: chown root:root ${CONF_FILE} && chmod 600 ${CONF_FILE}"
        echo "celestia-monitor: ${msg}" >&2
        logger -t celestia-monitor -p user.err "$msg" 2>/dev/null
        exit 1
    fi
    if [ $(( 8#$conf_mode & 8#044 )) -ne 0 ]; then
        # Readable by other users: the secrets may have been seen.
        if [ "$MODE" = "dry" ]; then
            CONF_WARN="${CONF_FILE} is readable by other users (mode ${conf_mode}). Run: chmod 600 ${CONF_FILE}"
        elif chmod 600 "$CONF_FILE" 2>/dev/null; then
            CONF_WARN="${CONF_FILE} was readable by other users (mode ${conf_mode}). It is now chmod 600. Consider replacing the tokens in it."
        fi
    fi
    # shellcheck disable=SC1090
    [ -r "$CONF_FILE" ] && . "$CONF_FILE"
fi
# A normal run sends this warning as an alert and --dry-run prints it at the end;
# the other modes print it right away.
if [ -n "$CONF_WARN" ] && [ "$MODE" != "run" ] && [ "$MODE" != "dry" ]; then
    echo "WARNING: ${CONF_WARN}"
fi

mkdir -p "$STATE_DIR"

HOSTNAME=$(hostname)
NOW=$(date +%s)

if [ "$MODE" = "maint" ]; then
    case "$2" in
        off|0)
            rm -f "$STATE_DIR/maint_until"
            echo "Maintenance mode off. PagerDuty paging is active again." ;;
        ''|*[!0-9]*)
            echo "Usage: $0 --maintenance <minutes>|off"
            exit 1 ;;
        ??????*)
            echo "Maintenance can last at most 10080 minutes (7 days)."
            exit 1 ;;
        *)
            if [ "$2" -gt 10080 ]; then
                echo "Maintenance can last at most 10080 minutes (7 days)."
                exit 1
            fi
            printf '%s' $((NOW + $2 * 60)) > "$STATE_DIR/maint_until"
            echo "PagerDuty paging paused for $2 minutes (until $(date -d "@$((NOW + $2 * 60))" '+%H:%M %Z'))."
            echo "Telegram/Discord alerts still work. Resume early with: $0 --maintenance off" ;;
    esac
    exit 0
fi

# Prevent overlapping runs
exec 9>"$STATE_DIR/lock"
flock -n 9 || exit 0

ISSUES=""
KEYS=""
declare -A ISSUE_MSG

# ---------------- ALERT FUNCTIONS --------------------------

TG_RESULT=""

# Escape text for Telegram HTML (names, paths and labels from the config).
# The replacements are quoted so bash 5.2+ does not treat "&" in them as the match.
esc() { local s=${1//&/"&amp;"}; s=${s//</"&lt;"}; printf '%s' "${s//>/"&gt;"}"; }

# The token and the webhook URL are written into a curl config line, so
# they must not contain quotes, backslashes or spaces.
tg_token_ok() { [[ "$TELEGRAM_BOT_TOKEN" =~ ^[0-9]+:[A-Za-z0-9_-]+$ ]]; }
discord_url_ok() { local re='^https://[A-Za-z0-9.:/?=&_%-]+$'; [[ "$DISCORD_WEBHOOK_URL" =~ $re ]]; }

send_telegram() {
    local message="$1"
    if [ -z "$TELEGRAM_BOT_TOKEN" ] || [ "$TELEGRAM_BOT_TOKEN" = "YOUR_BOT_TOKEN_HERE" ] || [ -z "$TELEGRAM_CHAT_ID" ]; then
        TG_RESULT="not configured (TELEGRAM_BOT_TOKEN or TELEGRAM_CHAT_ID is empty in ${CONF_FILE})"
        return 1
    fi
    if ! tg_token_ok; then
        TG_RESULT="failed: TELEGRAM_BOT_TOKEN in ${CONF_FILE} has an unexpected format (expected 123456789:ABC...)"
        return 1
    fi
    local formatted resp
    formatted=$(printf '%b' "$message")
    # The token is passed to curl through a config file on a pipe, so it
    # never shows up in the process list (ps) of other users.
    resp=$(curl -s --max-time 10 -X POST \
        -K <(printf 'url = "https://api.telegram.org/bot%s/sendMessage"\n' "$TELEGRAM_BOT_TOKEN") \
        --data-urlencode "chat_id=${TELEGRAM_CHAT_ID}" \
        --data-urlencode "text=${formatted}" \
        -d "parse_mode=HTML" 2>/dev/null)
    if [ "$(printf '%s' "$resp" | jq -r '.ok' 2>/dev/null)" = "true" ]; then
        TG_RESULT="OK"
        return 0
    fi
    TG_RESULT="failed: $(printf '%s' "$resp" | jq -r '.description // empty' 2>/dev/null)"
    [ "$TG_RESULT" = "failed: " ] && TG_RESULT="failed: no response from api.telegram.org"
    return 1
}

send_discord() {
    local message="$1"
    if [ -z "$DISCORD_WEBHOOK_URL" ] || [ "$DISCORD_WEBHOOK_URL" = "YOUR_DISCORD_WEBHOOK_URL_HERE" ]; then
        return
    fi
    discord_url_ok || return
    local formatted json
    formatted=$(printf '%b' "$message")
    json=$(jq -n --arg content "$formatted" '{content: $content}')
    # The webhook URL is a secret too: keep it out of the process list.
    curl -s --max-time 10 -X POST \
        -K <(printf 'url = "%s"\n' "$DISCORD_WEBHOOK_URL") \
        -H "Content-Type: application/json" \
        -d "$json" > /dev/null 2>&1
}

send_alert() {
    local message="$1"
    send_telegram "$message"
    local discord_msg
    discord_msg=$(printf '%s' "$message" | sed 's/<b>/**/g; s/<\/b>/**/g; s/&lt;/</g; s/&gt;/>/g; s/&amp;/\&/g')
    send_discord "$discord_msg"
}

# ---------------- PAGERDUTY --------------------------------

PD_LAST_CODE=""

pd_enabled() { [ -n "$PAGERDUTY_ROUTING_KEY" ]; }

# Message as plain one-line text (no HTML, no line breaks)
plain() { printf '%b' "$1" | sed 's/<[^>]*>//g; s/&lt;/</g; s/&gt;/>/g; s/&amp;/\&/g' | tr '\n' ' ' | tr -s ' ' | sed 's/^ //; s/ $//'; }

pd_dedup() { printf 'celestia-%s-%s' "$HOSTNAME" "$1"; }

# pd_send trigger <dedup_key> <summary> <component>
# pd_send resolve <dedup_key>
# Returns 0 when PagerDuty accepted the event (HTTP 2xx).
pd_send() {
    local action="$1" dkey="$2" summary="$3" comp="$4" json
    if [ "$action" = "trigger" ]; then
        json=$(PD_RK="$PAGERDUTY_ROUTING_KEY" jq -n \
            --arg dk "$dkey" \
            --arg s "${summary:0:1000}" --arg src "$HOSTNAME" \
            --arg comp "$comp" --arg grp "$NETWORK_LABEL" \
            '{routing_key:env.PD_RK, event_action:"trigger", dedup_key:$dk,
              payload:{summary:$s, source:$src, severity:"critical",
                       component:$comp, group:$grp}}')
    else
        json=$(PD_RK="$PAGERDUTY_ROUTING_KEY" jq -n --arg dk "$dkey" --arg a "$action" \
            '{routing_key:env.PD_RK, event_action:$a, dedup_key:$dk}')
    fi
    # The body holds the routing key, so it goes to curl on stdin, not as an argument.
    PD_LAST_CODE=$(printf '%s' "$json" | curl -s -o /dev/null -w '%{http_code}' --max-time 10 -X POST --url "$PD_EVENTS_URL" \
        -H "Content-Type: application/json" --data-binary @- 2>/dev/null)
    [ "${PD_LAST_CODE:0:1}" = "2" ]
}

in_maintenance() {
    local mu
    mu=$(state_get maint_until)
    is_num "$mu" && [ "$NOW" -lt "$mu" ]
}

# Called on every normal run. Sends at most one HTTPS request per problem
# when it starts and one when it clears; nothing when all is healthy.
pd_process() {
    pd_enabled || return
    local open new_open="" key runs f

    # Reset run counters for problems that are gone
    for f in "$STATE_DIR"/pd_runs_*; do
        [ -e "$f" ] || continue
        key=${f##*/pd_runs_}
        case " $KEYS_SORTED " in *" $key "*) ;; *) rm -f "$f" ;; esac
    done

    open=" $(state_get pd_open) "

    for key in $KEYS_SORTED; do
        [[ "$key" =~ $PD_CRITICAL_KEYS ]] || continue
        runs=$(state_get "pd_runs_$key")
        is_num "$runs" || runs=0
        runs=$((runs + 1))
        state_set "pd_runs_$key" "$runs"

        if [[ "$open" == *" $key "* ]]; then
            new_open="$new_open $key"          # already paged, still open
            continue
        fi
        if [ "$runs" -ge "$PD_MIN_RUNS" ] && ! in_maintenance; then
            if pd_send trigger "$(pd_dedup "$key")" \
                "[${NETWORK_LABEL}] $(plain "${ISSUE_MSG[$key]}") (${HOSTNAME})" "$key"; then
                new_open="$new_open $key"
            fi                                  # on failure: retried next run
        fi
    done

    # Resolve pages whose problem has cleared (also during maintenance)
    for key in $open; do
        case " $new_open " in *" $key "*) continue ;; esac
        if ! pd_send resolve "$(pd_dedup "$key")"; then
            new_open="$new_open $key"          # retry the resolve next run
        fi
    done

    # shellcheck disable=SC2086
    state_set pd_open "$(printf '%s\n' $new_open | sort -u | paste -sd' ' -)"
}

# ---------------- HELPERS ----------------------------------

is_num() { [[ "$1" =~ ^[0-9]+$ ]]; }

state_get() { [ -f "$STATE_DIR/$1" ] && cat "$STATE_DIR/$1"; }

state_set() {
    [ "$MODE" = "dry" ] && return
    printf '%s' "$2" > "$STATE_DIR/$1"
}

# add_issue <stable_key> <message>
# The key identifies the type of problem, so a changing number in the
# message does not trigger a new alert on every run.
add_issue() {
    KEYS="${KEYS} $1"
    ISSUES="${ISSUES}\n$2"
    ISSUE_MSG[$1]="$2"
}

safe_key() { printf '%s' "$1" | tr -c 'A-Za-z0-9' '_'; }

# ---------------- TEST PAGE --------------------------------

if [ "$MODE" = "testpd" ]; then
    if ! pd_enabled; then
        echo "PAGERDUTY_ROUTING_KEY is empty (set it in ${CONF_FILE})."
        exit 1
    fi
    if pd_send trigger "$(pd_dedup "test-$NOW")" \
        "[${NETWORK_LABEL}] Test page from ${HOSTNAME}. Resolve it in the PagerDuty app." "test"; then
        echo "Test page sent (HTTP ${PD_LAST_CODE}). Your phone should ring within a minute."
        echo "Resolve it in the PagerDuty app."
    else
        echo "PagerDuty did not accept the event (HTTP ${PD_LAST_CODE:-no response})."
        echo "Check the routing key, and that this server can reach ${PD_EVENTS_URL}."
        exit 1
    fi
    exit 0
fi

# ---------------- HEALTH CHECKS ----------------------------

# 1. Services
for svc in $SERVICES; do
    status=$(systemctl is-active -- "$svc" 2>/dev/null)
    if [ "$status" != "active" ]; then
        add_issue "svc_$(safe_key "$svc")" "❌ Service <b>$(esc "$svc")</b> is $(esc "${status:-unknown}")"
    fi
done

HEIGHT=0
MISSED="n/a"

if [ "$CHECK_NODE" = "true" ]; then
    # 2. Node status: RPC, catching up, height progress
    STATUS_JSON=$(curl -s --max-time 5 --url "${LOCAL_RPC}/status" 2>/dev/null)
    RPC_HEIGHT=$(echo "$STATUS_JSON" | jq -r '.result.sync_info.latest_block_height // empty' 2>/dev/null)
    CATCHING_UP=$(echo "$STATUS_JSON" | jq -r '.result.sync_info.catching_up // empty' 2>/dev/null)

    if ! is_num "$RPC_HEIGHT"; then
        add_issue "rpc" "⚠️ Local RPC not responding ($(esc "$LOCAL_RPC"))"
    else
        HEIGHT=$RPC_HEIGHT

        if [ "$CATCHING_UP" = "true" ]; then
            add_issue "catching_up" "⏳ Node is <b>catching up</b> (height ${HEIGHT})"
        fi

        PREV_HEIGHT=$(state_get last_height)
        PREV_HEIGHT_TIME=$(state_get last_height_time)
        if is_num "$PREV_HEIGHT" && is_num "$PREV_HEIGHT_TIME"; then
            STUCK_FOR=$((NOW - PREV_HEIGHT_TIME))
            if [ "$HEIGHT" -le "$PREV_HEIGHT" ] && [ "$STUCK_FOR" -ge "$STALL_SECONDS" ]; then
                add_issue "stall" "🧱 <b>Block height stuck</b> at ${HEIGHT} for ${STUCK_FOR}s"
            fi
        fi
        # Only move the timestamp when the height changes, so STUCK_FOR keeps growing
        if [ "$HEIGHT" != "$PREV_HEIGHT" ]; then
            state_set last_height "$HEIGHT"
            state_set last_height_time "$NOW"
        fi

        # Optional comparison with a public RPC
        if [ -n "$PUBLIC_RPC" ]; then
            NET_HEIGHT=$(curl -s --max-time 5 --url "${PUBLIC_RPC}/status" 2>/dev/null \
                | jq -r '.result.sync_info.latest_block_height // empty' 2>/dev/null)
            if is_num "$NET_HEIGHT"; then
                DIFF=$((NET_HEIGHT - HEIGHT))
                [ "$DIFF" -lt 0 ] && DIFF=$((-DIFF))
                if [ "$DIFF" -gt "$BLOCK_DIFF_THRESHOLD" ]; then
                    add_issue "behind" "⏳ <b>Out of sync</b>\n   Local: ${HEIGHT} | Network: ${NET_HEIGHT} | Diff: <b>${DIFF}</b>"
                fi
            fi
        fi
    fi

    # 3. Validator signing: missed blocks and jailed status
    if [ "$HEIGHT" -gt 0 ]; then
        # Consensus pubkey is read once from the local key file and cached
        PUBKEY=$(state_get pubkey)
        if [ -z "$PUBKEY" ]; then
            PUBKEY=$(timeout 20 "$BIN" comet show-validator --home "$HOME_DIR" 2>/dev/null)
            [ -z "$PUBKEY" ] && PUBKEY=$(timeout 20 "$BIN" tendermint show-validator --home "$HOME_DIR" 2>/dev/null)
            [ -n "$PUBKEY" ] && state_set pubkey "$PUBKEY"
        fi

        if [ -n "$PUBKEY" ]; then
            SIGNING_JSON=$(timeout 20 "$BIN" query slashing signing-info "$PUBKEY" \
                --home "$HOME_DIR" --node "$LOCAL_RPC" -o json 2>/dev/null)
            MISSED_RAW=$(echo "$SIGNING_JSON" \
                | jq -r '(.val_signing_info.missed_blocks_counter // .missed_blocks_counter) // empty' 2>/dev/null)
            if is_num "$MISSED_RAW"; then
                MISSED=$MISSED_RAW
                PREV_MISSED=$(state_get last_missed)
                if [ "$MISSED" -ge "$MISSED_ABS_THRESHOLD" ]; then
                    add_issue "missed" "📉 <b>Missed blocks</b>: ${MISSED} in the signing window"
                elif is_num "$PREV_MISSED" && [ $((MISSED - PREV_MISSED)) -ge "$MISSED_DELTA_THRESHOLD" ]; then
                    add_issue "missed" "📉 <b>Missing blocks</b>: +$((MISSED - PREV_MISSED)) since last check (total ${MISSED})"
                fi
                state_set last_missed "$MISSED"
            fi
        fi

        if [ -n "$VALOPER_ADDRESS" ]; then
            JAILED=$(timeout 20 "$BIN" query staking validator "$VALOPER_ADDRESS" \
                --home "$HOME_DIR" --node "$LOCAL_RPC" -o json 2>/dev/null \
                | jq -r '(.validator.jailed // .jailed) | tostring' 2>/dev/null)
            if [ "$JAILED" = "true" ]; then
                add_issue "jailed" "⛔ Validator is <b>JAILED</b>"
            fi
        fi
    fi
fi  # CHECK_NODE

# 4. Fibre: listening port, connection spike, log errors
FIBRE_CONN="n/a"
if ! is_num "$FIBRE_PORT" || [ "$FIBRE_PORT" -lt 1 ] || [ "$FIBRE_PORT" -gt 65535 ]; then
    add_issue "conf_fibre_port" "⚙️ FIBRE_PORT <b>$(esc "$FIBRE_PORT")</b> is not a port number, Fibre checks skipped"
elif systemctl is-active --quiet fibre; then
    if ! ss -Htln "sport = :${FIBRE_PORT}" 2>/dev/null | grep -q .; then
        add_issue "fibre_port" "🔌 Fibre is running but <b>not listening</b> on port ${FIBRE_PORT}"
    fi

    FIBRE_CONN=$(ss -Htn state established "( sport = :${FIBRE_PORT} )" 2>/dev/null | wc -l)
    if [ "$FIBRE_CONN" -ge "$FIBRE_CONN_THRESHOLD" ]; then
        add_issue "fibre_conn" "🌊 Unusual Fibre connections: <b>${FIBRE_CONN}</b> (possible attack)"
    fi

    FIBRE_LOGS=$(journalctl -u fibre --since "5 min ago" --no-pager -o cat 2>/dev/null)
    FIBRE_ERR=$(printf '%s\n' "$FIBRE_LOGS" | grep -c "level=ERROR")
    FIBRE_WARN=$(printf '%s\n' "$FIBRE_LOGS" | grep -c "level=WARN")
    if [ "$FIBRE_ERR" -gt 0 ]; then
        add_issue "fibre_err" "🛑 Fibre logged <b>${FIBRE_ERR} ERROR</b> line(s) in the last 5 min"
    fi
    if [ "$FIBRE_WARN" -ge "$FIBRE_WARN_THRESHOLD" ]; then
        add_issue "fibre_warn" "⚠️ Fibre logged ${FIBRE_WARN} WARN lines in the last 5 min"
    fi
fi

# 5. Disk usage
for path in $DISK_PATHS; do
    use=$(df --output=pcent -- "$path" 2>/dev/null | tail -1 | tr -dc '0-9')
    is_num "$use" || continue
    if [ "$use" -ge "$DISK_CRIT_THRESHOLD" ]; then
        add_issue "diskfull_$(safe_key "$path")" "🔥 Disk <b>$(esc "$path")</b> almost full: <b>${use}%</b>"
    elif [ "$use" -ge "$DISK_THRESHOLD" ]; then
        add_issue "disk_$(safe_key "$path")" "💾 Disk <b>$(esc "$path")</b> at <b>${use}%</b>"
    fi
done

# 6. TCP reachability (Fibre public port, or the node's gRPC/signer through the tunnel)
for target in $TCP_CHECKS; do
    host="${target%:*}"
    port="${target##*:}"
    host="${host#[}"; host="${host%]}"           # allow [IPv6]:port
    if [ "$host" = "$target" ] || ! [[ "$host" =~ ^[A-Za-z0-9._:-]+$ ]] \
        || ! is_num "$port" || [ "$port" -lt 1 ] || [ "$port" -gt 65535 ]; then
        add_issue "conf_tcp_$(safe_key "$target")" "⚙️ TCP_CHECKS entry <b>$(esc "$target")</b> is not host:port, skipped"
        continue
    fi
    # host and port are passed as arguments, never pasted into the command
    if ! timeout 5 bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "$host" "$port" 2>/dev/null; then
        add_issue "tcp_$(safe_key "$target")" "🔗 Cannot connect to <b>$(esc "$target")</b>"
    fi
done

# 7. mTLS certificate expiry
for cert in $CERT_FILES; do
    ckey="cert_$(safe_key "$cert")"
    if [ ! -r "$cert" ]; then
        add_issue "$ckey" "📜 Certificate <b>$(esc "$cert")</b> not found"
    elif ! openssl x509 -checkend $((CERT_WARN_DAYS * 86400)) -noout -in "$cert" >/dev/null 2>&1; then
        exp=$(openssl x509 -enddate -noout -in "$cert" 2>/dev/null | cut -d= -f2)
        add_issue "$ckey" "📜 Certificate <b>$(esc "$cert")</b> expires soon ($(esc "$exp"))"
    fi
done

# 8. Network card errors in the kernel log
if [ -n "$NIC_LOG_PATTERN" ]; then
    NIC_LINES=$(journalctl -k --since "5 min ago" --no-pager -o cat 2>/dev/null | grep -E "$NIC_LOG_PATTERN")
    if [ -n "$NIC_LINES" ]; then
        NIC_COUNT=$(printf '%s\n' "$NIC_LINES" | wc -l)
        NIC_LAST=$(printf '%s\n' "$NIC_LINES" | tail -1 | cut -c1-120 | sed 's/[<>&]//g')
        add_issue "nic_errors" "🖧 <b>Network card errors</b>: ${NIC_COUNT} kernel line(s) in the last 5 min\n   ${NIC_LAST}"
    fi
fi

# ---------------- DECIDE & SEND ----------------------------

# shellcheck disable=SC2086
KEYS_SORTED=$(printf '%s\n' $KEYS | sort -u | paste -sd' ' -)
PREV_KEYS=$(state_get alert_keys)

summary() {
    local out="\n"
    if [ "$CHECK_NODE" = "true" ]; then
        out="${out}\n<b>Height:</b> ${HEIGHT} | <b>Missed:</b> ${MISSED}"
    fi
    if [ -n "$FIBRE_HOME" ] && [ -d "$FIBRE_HOME" ]; then
        local fibre_size
        fibre_size=$(du -sh -- "$FIBRE_HOME" 2>/dev/null | cut -f1)
        out="${out}\n<b>Fibre conns:</b> ${FIBRE_CONN} | <b>Fibre store:</b> ${fibre_size:-n/a}"
    fi
    printf '%s' "$out"
}

HEADER_INFO="<b>Host:</b> $(esc "$HOSTNAME") ($(esc "$NETWORK_LABEL"))\n<b>Time:</b> $(date '+%Y-%m-%d %H:%M:%S %Z')"

if [ "$MODE" = "test" ]; then
    send_alert "🧪 <b>Celestia Monitor Test</b>\n${HEADER_INFO}\n\nAlerts are working.$(summary)"
    echo "Telegram: ${TG_RESULT}"
    [ "$TG_RESULT" = "OK" ] || exit 1
    exit 0
fi

if [ "$MODE" = "dry" ]; then
    echo "=== celestia-monitor 1.0.2 dry run (nothing sent, state not saved) ==="
    echo "Label: ${NETWORK_LABEL} | CHECK_NODE=${CHECK_NODE}"
    if [ -n "$KEYS_SORTED" ]; then
        echo "Issues:"
        for key in $KEYS_SORTED; do
            tag="[telegram]"
            [[ "$key" =~ $PD_CRITICAL_KEYS ]] && tag="[PAGE]    "
            printf '  %s %s\n' "$tag" "$(plain "${ISSUE_MSG[$key]}")"
        done
    else
        echo "No issues found."
    fi
    printf '%b\n' "$(summary)" | sed 's/<[^>]*>//g'
    echo "Previous alert state: ${PREV_KEYS:-OK}"
    [ -n "$CONF_WARN" ] && echo "WARNING: ${CONF_WARN}"
    if [ -n "$TELEGRAM_BOT_TOKEN" ] && [ -n "$TELEGRAM_CHAT_ID" ] && ! tg_token_ok; then
        echo "Telegram: TELEGRAM_BOT_TOKEN has an unexpected format (expected 123456789:ABC...)"
    elif [ -n "$TELEGRAM_BOT_TOKEN" ] && [ -n "$TELEGRAM_CHAT_ID" ]; then
        echo "Telegram: configured (run --test to check delivery)"
    else
        echo "Telegram: NOT configured (TELEGRAM_BOT_TOKEN or TELEGRAM_CHAT_ID empty in ${CONF_FILE})"
    fi
    if [ -n "$DISCORD_WEBHOOK_URL" ] && ! discord_url_ok; then
        echo "Discord: DISCORD_WEBHOOK_URL has an unexpected format, not used"
    fi
    if pd_enabled; then
        pd_state="enabled, pages after ${PD_MIN_RUNS} run(s) in a row"
        in_maintenance && pd_state="${pd_state}, PAUSED (maintenance until $(date -d "@$(state_get maint_until)" '+%H:%M %Z'))"
        echo "PagerDuty: ${pd_state} | open pages: $(state_get pd_open)"
    else
        echo "PagerDuty: disabled (PAGERDUTY_ROUTING_KEY empty)"
    fi
    exit 0
fi

[ -n "$CONF_WARN" ] && send_alert "⚠️ <b>Config permissions fixed</b>\n${HEADER_INFO}\n\n$(esc "$CONF_WARN")"

if [ -n "$KEYS_SORTED" ]; then
    if [ "$KEYS_SORTED" != "$PREV_KEYS" ]; then
        if [ -z "$PREV_KEYS" ]; then
            TITLE="🚨 <b>Celestia Alert</b>"
        else
            TITLE="🔄 <b>Celestia Alert Updated</b>"
        fi
        send_alert "${TITLE}\n${HEADER_INFO}${ISSUES}$(summary)"
    fi
    state_set alert_keys "$KEYS_SORTED"
else
    if [ -n "$PREV_KEYS" ]; then
        send_alert "✅ <b>Celestia Recovered</b>\n${HEADER_INFO}\n\n<b>Status:</b> All checks passing$(summary)"
    fi
    state_set alert_keys ""
fi

pd_process
