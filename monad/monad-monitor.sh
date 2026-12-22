#!/bin/bash
# ============================================================
# MONAD NODE MONITOR & ALERT
# Version: 1.0.2
# Author: LuckyResearch Labs
# Checks node health. Alerts via Telegram + Discord, and pages
# critical problems through PagerDuty (phone call).
# The vote and block checks read monad-bft / monad-execution journal
# lines ("vote successful", "Run to block"); re-check with --dry-run
# after every Monad upgrade in case the log format changes.
# Run via cron every 2 minutes.
#
# Usage:
#   monad-monitor.sh                    normal run (cron)
#   monad-monitor.sh --dry-run          run all checks, print result, send nothing
#   monad-monitor.sh --test             send a test message to Telegram/Discord
#   monad-monitor.sh --test-pd          send a test page to PagerDuty
#   monad-monitor.sh --maintenance 30   pause PagerDuty paging for 30 minutes
#   monad-monitor.sh --maintenance off  resume PagerDuty paging
#
# Secrets and local values go in /etc/monad-monitor.conf (owner root, chmod 600).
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
PD_CRITICAL_KEYS='^(svc_monad_bft|svc_monad_execution|stall|behind_far|no_votes|bft_silent|exec_silent|diskfull_.*)$'
# A critical problem must be seen on this many runs in a row before paging
# (2 runs = about 4 minutes with a 2-minute cron). Avoids pages for short blips.
PD_MIN_RUNS=2

# Label shown in alerts
NETWORK_LABEL="Monad"

# Local RPC. monad-rpc listens on port 8080 once statesync has completed
# (until then this check reports "Local RPC not responding" on Telegram).
# 127.0.0.1 rather than localhost, so curl never tries ::1 first.
# Set to "" if monad-rpc is not run on this server (the block height checks
# are then skipped; the log checks still run).
LOCAL_RPC="http://127.0.0.1:8080"

# Public RPC for network reference (leave empty to skip)
# Mainnet: https://rpc.monad.xyz   Testnet: https://testnet-rpc.monad.xyz
PUBLIC_RPC="https://rpc.monad.xyz"

# Services to check
SERVICES="monad-bft monad-execution monad-rpc"

# true on a validator: alert when the node stops voting.
# Set to false on a full node (full nodes never log votes).
CHECK_VOTES=true

# Alert when monad-bft or monad-execution writes no log line at all
# in the last 5 minutes while the service is "active" (node hung).
CHECK_LOG_SILENCE=true

# Thresholds
BLOCK_DIFF_THRESHOLD=3     # blocks behind the public RPC: Telegram warning
BLOCK_DIFF_CRIT=150        # blocks behind: phone page (about 1 minute)
STALL_SECONDS=60           # local block height must advance within this time
DISK_PATHS="/"             # mount points to check (space separated)
DISK_THRESHOLD=80          # percent used: Telegram warning
DISK_CRIT_THRESHOLD=95     # percent used: phone page

# State directory (survives reboots, unlike /tmp)
STATE_DIR="/var/lib/monad-monitor"

# Local overrides and secrets
CONF_FILE="/etc/monad-monitor.conf"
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
        echo "monad-monitor: ${msg}" >&2
        logger -t monad-monitor -p user.err "$msg" 2>/dev/null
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

# ---------------- HELPERS ----------------------------------

is_num() { [[ "$1" =~ ^[0-9]+$ ]]; }

state_get() { [ -f "$STATE_DIR/$1" ] && cat "$STATE_DIR/$1"; }

state_set() {
    [ "$MODE" = "dry" ] && return
    printf '%s' "$2" > "$STATE_DIR/$1"
}

# add_issue <stable_key> <message>
add_issue() {
    KEYS="${KEYS} $1"
    ISSUES="${ISSUES}\n$2"
    ISSUE_MSG[$1]="$2"
}

safe_key() { printf '%s' "$1" | tr -c 'A-Za-z0-9' '_'; }

# Message as plain one-line text (no HTML, no line breaks)
plain() { printf '%b' "$1" | sed 's/<[^>]*>//g; s/&lt;/</g; s/&gt;/>/g; s/&amp;/\&/g' | tr '\n' ' ' | tr -s ' ' | sed 's/^ //; s/ $//'; }

# ---------------- PAGERDUTY --------------------------------

PD_LAST_CODE=""

pd_enabled() { [ -n "$PAGERDUTY_ROUTING_KEY" ]; }

pd_dedup() { printf 'monad-%s-%s' "$HOSTNAME" "$1"; }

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
            new_open="$new_open $key"
            continue
        fi
        if [ "$runs" -ge "$PD_MIN_RUNS" ] && ! in_maintenance; then
            if pd_send trigger "$(pd_dedup "$key")" \
                "[${NETWORK_LABEL}] $(plain "${ISSUE_MSG[$key]}") (${HOSTNAME})" "$key"; then
                new_open="$new_open $key"
            fi
        fi
    done

    for key in $open; do
        case " $new_open " in *" $key "*) continue ;; esac
        if ! pd_send resolve "$(pd_dedup "$key")"; then
            new_open="$new_open $key"
        fi
    done

    # shellcheck disable=SC2086
    state_set pd_open "$(printf '%s\n' $new_open | sort -u | paste -sd' ' -)"
}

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

# eth_blockNumber -> decimal (0 when unavailable). Pure bash, no python.
get_block() {
    local hex
    hex=$(curl -s --max-time 5 -X POST --url "$1" \
        -H "Content-Type: application/json" \
        -d '{"jsonrpc":"2.0","method":"eth_blockNumber","params":[],"id":1}' 2>/dev/null \
        | jq -r '.result // empty' 2>/dev/null)
    if [[ "$hex" =~ ^0x[0-9a-fA-F]+$ ]]; then
        printf '%d' "$hex"
    else
        echo 0
    fi
}

# 1. Services
for svc in $SERVICES; do
    status=$(systemctl is-active -- "$svc" 2>/dev/null)
    if [ "$status" != "active" ]; then
        add_issue "svc_$(safe_key "$svc")" "❌ Service <b>$(esc "$svc")</b> is $(esc "${status:-unknown}")"
    fi
done

# 2. Block height: RPC alive, height advancing, distance to the network
LOCAL_BLOCK=0
NETWORK_BLOCK=0
DIFF="n/a"
[ -n "$LOCAL_RPC" ] && LOCAL_BLOCK=$(get_block "$LOCAL_RPC")

if [ -z "$LOCAL_RPC" ]; then
    :   # RPC checks disabled on this server
elif [ "$LOCAL_BLOCK" -eq 0 ]; then
    add_issue "rpc" "⚠️ Local RPC not responding ($(esc "$LOCAL_RPC"))"
else
    PREV_BLOCK=$(state_get last_block)
    PREV_BLOCK_TIME=$(state_get last_block_time)
    if is_num "$PREV_BLOCK" && is_num "$PREV_BLOCK_TIME"; then
        STUCK_FOR=$((NOW - PREV_BLOCK_TIME))
        if [ "$LOCAL_BLOCK" -le "$PREV_BLOCK" ] && [ "$STUCK_FOR" -ge "$STALL_SECONDS" ]; then
            add_issue "stall" "🧱 <b>Block height stuck</b> at ${LOCAL_BLOCK} for ${STUCK_FOR}s"
        fi
    fi
    if [ "$LOCAL_BLOCK" != "$PREV_BLOCK" ]; then
        state_set last_block "$LOCAL_BLOCK"
        state_set last_block_time "$NOW"
    fi

    if [ -n "$PUBLIC_RPC" ]; then
        NETWORK_BLOCK=$(get_block "$PUBLIC_RPC")
        if [ "$NETWORK_BLOCK" -gt 0 ]; then
            DIFF=$((NETWORK_BLOCK - LOCAL_BLOCK))
            [ "$DIFF" -lt 0 ] && DIFF=0     # local ahead of the public RPC is fine
            if [ "$DIFF" -gt "$BLOCK_DIFF_CRIT" ]; then
                add_issue "behind_far" "⏳ <b>Far out of sync</b>: ${DIFF} blocks behind\n   Local: ${LOCAL_BLOCK} | Network: ${NETWORK_BLOCK}"
            elif [ "$DIFF" -gt "$BLOCK_DIFF_THRESHOLD" ]; then
                add_issue "behind" "⏳ <b>Out of sync</b>: ${DIFF} blocks behind\n   Local: ${LOCAL_BLOCK} | Network: ${NETWORK_BLOCK}"
            fi
        fi
    fi
fi

# 3. Logs: consensus participation and signs of a hung process.
#    awk counts while streaming, so the logs are never held in memory.
VOTES=0; BFT_LINES=0; EXPECTED=0; EXEC_LINES=0
if systemctl is-active --quiet monad-bft; then
    read -r BFT_LINES VOTES < <(journalctl -u monad-bft --since "5 min ago" --no-pager -o cat 2>/dev/null \
        | awk '/vote successful/{v++} END{print NR+0, v+0}')
    if [ "$CHECK_LOG_SILENCE" = "true" ] && [ "${BFT_LINES:-0}" -eq 0 ]; then
        add_issue "bft_silent" "🔇 <b>monad-bft</b> is active but wrote no log in 5 min (possibly hung)"
    fi
fi
if systemctl is-active --quiet monad-execution; then
    read -r EXEC_LINES EXPECTED < <(journalctl -u monad-execution --since "5 min ago" --no-pager -o cat 2>/dev/null \
        | awk '/Run to block/{b++} END{print NR+0, b+0}')
    if [ "$CHECK_LOG_SILENCE" = "true" ] && [ "${EXEC_LINES:-0}" -eq 0 ]; then
        add_issue "exec_silent" "🔇 <b>monad-execution</b> is active but wrote no log in 5 min (possibly hung)"
    fi
fi

PARTICIPATION=0
DENOM=$EXPECTED
[ "$DENOM" -lt 1 ] && DENOM=1
if [ "$VOTES" -gt 0 ]; then
    PARTICIPATION=$(( VOTES * 100 / DENOM ))
    [ "$PARTICIPATION" -gt 100 ] && PARTICIPATION=100
fi
if systemctl is-active --quiet monad-execution && [ "${EXEC_LINES:-0}" -gt 0 ] && [ "$EXPECTED" -eq 0 ]; then
    add_issue "no_blocks" "🧱 monad-execution logged no <b>Run to block</b> line in 5 min"
fi
if [ "$CHECK_VOTES" = "true" ] && [ "$VOTES" -eq 0 ] && [ "$EXPECTED" -gt 10 ]; then
    add_issue "no_votes" "🗳️ <b>No votes in last 5 min</b> (possible proposing timeout)\n   Blocks processed: ${EXPECTED}, Votes: ${VOTES}"
fi

# 4. Disk usage
for path in $DISK_PATHS; do
    use=$(df --output=pcent -- "$path" 2>/dev/null | tail -1 | tr -dc '0-9')
    is_num "$use" || continue
    if [ "$use" -ge "$DISK_CRIT_THRESHOLD" ]; then
        add_issue "diskfull_$(safe_key "$path")" "🔥 Disk <b>$(esc "$path")</b> almost full: <b>${use}%</b>"
    elif [ "$use" -ge "$DISK_THRESHOLD" ]; then
        add_issue "disk_$(safe_key "$path")" "💾 Disk <b>$(esc "$path")</b> at <b>${use}%</b>"
    fi
done

# ---------------- DECIDE & SEND ----------------------------

# shellcheck disable=SC2086
KEYS_SORTED=$(printf '%s\n' $KEYS | sort -u | paste -sd' ' -)
PREV_KEYS=$(state_get alert_keys)

summary() {
    local out="\n"
    if [ -n "$LOCAL_RPC" ]; then
        out="${out}\n<b>Block:</b> local ${LOCAL_BLOCK} | network ${NETWORK_BLOCK} | behind ${DIFF}"
    else
        out="${out}\n<b>Blocks executed (5m):</b> ${EXPECTED} (RPC check off)"
    fi
    if [ "$CHECK_VOTES" = "true" ]; then
        out="${out}\n<b>Participation (5m):</b> ${PARTICIPATION}% (${VOTES}/${EXPECTED} votes)"
    fi
    printf '%s' "$out"
}

HEADER_INFO="<b>Host:</b> $(esc "$HOSTNAME") ($(esc "$NETWORK_LABEL"))\n<b>Time:</b> $(date '+%Y-%m-%d %H:%M:%S %Z')"

if [ "$MODE" = "test" ]; then
    send_alert "🧪 <b>Monad Monitor Test</b>\n${HEADER_INFO}\n\nAlerts are working.$(summary)"
    echo "Telegram: ${TG_RESULT}"
    [ "$TG_RESULT" = "OK" ] || exit 1
    exit 0
fi

if [ "$MODE" = "dry" ]; then
    echo "=== monad-monitor 1.0.2 dry run (nothing sent, state not saved) ==="
    echo "Label: ${NETWORK_LABEL} | CHECK_VOTES=${CHECK_VOTES}"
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
    echo "Log lines (5m): monad-bft ${BFT_LINES} | monad-execution ${EXEC_LINES}"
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
            TITLE="🚨 <b>Monad Node Alert</b>"
        else
            TITLE="🔄 <b>Monad Node Alert Updated</b>"
        fi
        send_alert "${TITLE}\n${HEADER_INFO}${ISSUES}$(summary)"
    fi
    state_set alert_keys "$KEYS_SORTED"
else
    if [ -n "$PREV_KEYS" ]; then
        send_alert "✅ <b>Monad Node Recovered</b>\n${HEADER_INFO}\n\n<b>Status:</b> All services active, node in sync$(summary)"
    fi
    state_set alert_keys ""
fi

pd_process
