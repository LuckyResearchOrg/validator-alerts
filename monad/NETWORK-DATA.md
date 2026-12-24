# Monad network data and MonadLens Validator Alerts

MonadLens publishes network-wide Monad data, for mainnet and testnet, that you can read from a terminal, a script or your own dashboard. It also has a free Telegram bot, **MonadLens Validator Alerts**, that tells you when a validator's stake, commission or status changes.

Prefer to look things up in the browser? Open [MonadLens Explorer](https://monadlens.luckyresearch.org/?network=mainnet).

You don't need an API key, a wallet or a Monad node for either one, and there is nothing to install.

> [!NOTE]
> **These are hosted services, not open-source tools.** LuckyResearch Labs runs the Monad Data Collector and the bot. Their source code is not published. Both are independent projects, not official Monad Foundation services.

## Which alerts do you need?

They answer different questions, so many operators will want both.

| | `monad-monitor.sh` | MonadLens Validator Alerts |
|---|---|---|
| Watches | Your own server: services, votes, sync, disk | Public validator data: stake, commission, active status, consensus set, VDP participation |
| Runs on | Your node, from cron every 2 minutes | Our server, on snapshots taken about every 5 minutes |
| Sends to | Your own Telegram bot, and PagerDuty for phone calls | `@MonadLensAlertsBot` on Telegram |
| Good for | Knowing your node is in trouble | Following stake and status changes, for your validator or any other |
| Source code | Open source (MIT) | Not published |

MonadLens Validator Alerts is **not an uptime monitor**. Keep `monad-monitor.sh` for that: see [monad/README.md](README.md).

## Read network data

You need `curl` and `jq` (`apt install -y jq curl`). Set these once per terminal session:

```bash
API=https://monadlens.luckyresearch.org/api/v1
DATA=https://monad-data.luckyresearch.org/v1
NET=mainnet        # or testnet
```

`$API` is the REST API, with paging and time ranges. `$DATA` holds the full JSON files the API is built on, which is handy when you want every validator in one request.

### Network overview

```bash
curl -fsS "$API/network/stats?network=$NET" | jq '.data'
```

Returns the number of validators, active validators, total and active stake, how many report sync status, VDP participation and stake concentration.

### Stake concentration

```bash
curl -fsS "$API/network/decentralization?network=$NET" | jq '.data'
```

`overOneThird` is the smallest number of validators that together hold more than one third of active stake. It counts validators, not operators, and one operator can run several.

### Countries and providers

```bash
# top 10 countries by active stake
curl -fsS "$API/network/geography?network=$NET" \
  | jq -r '.data.countries[:10][] | [.name, .active, "\(.sharePct)%"] | @tsv'

# top 10 hosting providers
curl -fsS "$API/network/geography?network=$NET" \
  | jq -r '.data.providers[:10][] | [.name, .active, "\(.sharePct)%"] | @tsv'
```

Locations are estimated from IP addresses and can be wrong. The same country can also appear under two spellings.

### Latest activity sample

```bash
curl -fsS "$API/network/activity?network=$NET&days=1&limit=1" \
  | jq '.data[0] | {stamp, height, tps, blockSeconds}'
```

Each sample covers five consecutive blocks, so treat `tps` as a snapshot, not an average for the network.

### Current epoch

```bash
curl -fsS "$API/epochs?network=$NET&limit=1" | jq '.data[0] | {epoch, firstSeen: .stamp}'
```

### All validators

```bash
# every validator, ordered by stake
curl -fsS "$DATA/$NET/validators.json" \
  | jq -r '.data[] | [.id, .name, .stakeMON, "\(.commissionPct)%", .active] | @tsv'

# save the full list as CSV
curl -fsS "$DATA/$NET/validators.json" \
  | jq -r '["id","name","nodeId","stakeMON","commissionPct","active","consensus","vdp","inSync"],
           (.data[] | [.id, .name, .nodeId, .stakeMON, .commissionPct, .active, .consensus, .vdp, .inSync])
           | @csv' > "validators-$NET.csv"

# active validators reported as not in sync
curl -fsS "$DATA/$NET/validators.json" \
  | jq -r '.data[] | select(.active and .inSync == false) | [.id, .name] | @tsv'
```

### One validator

Use the validator index or the 66-character node ID, not a staking address.

```bash
ID="<validator-id>"      # replace with an index or node ID
curl -fsS "$API/validators/$ID?network=$NET" | jq '.data'

# blocks, transactions and timeouts per hour, last 24 hours
curl -fsS "$API/validators/$ID/performance?network=$NET&days=1&limit=24" \
  | jq -r '.data[] | [.stamp, .blocks, .transactions, .timeouts // "-"] | @tsv'

# changes recorded for this validator
curl -fsS "$API/validators/$ID/changes?network=$NET&days=30&limit=20" \
  | jq '.data[] | {stamp, fields: .events[0].fields}'
```

### Latest changes across the network

```bash
# latest 20 changes of any kind
curl -fsS "$DATA/$NET/changes.json" \
  | jq -r '.data[:20][] | [(.ts | todate), .name, (.fields | keys | join(","))] | @tsv'

# commission changes only
curl -fsS "$DATA/$NET/changes.json" \
  | jq -r '.data[] | select(.fields.commissionPct)
           | [(.ts | todate), .name, "\(.fields.commissionPct.from)% -> \(.fields.commissionPct.to)%"] | @tsv'
```

`changes.json` holds the latest 500 changes. Stake moves often, so on a busy day that can be less than a full day of history.

The full endpoint list, with a playground to try each one, is at [monadlens.luckyresearch.org/developers](https://monadlens.luckyresearch.org/developers).

## Check the data sources

Check this first if a number looks old, and before you rely on the data in a script.

```bash
curl -fsS "$API/status?network=$NET" \
  | jq -r '.data[] | [.source, .state, .latest, "every \(.intervalMinutes) min"] | @tsv'
```

Healthy output looks like this:

```
validators	current	2026-12-24T07:50:07Z	every 5 min
rpc	current	2026-12-24T07:55:08Z	every 5 min
epochs	current	2026-12-24T07:50:17Z	every 15 min
performance	current	2026-12-24T06:00:00Z	every 60 min
```

| Source | Comes from | Marked stale after |
|---|---|---|
| `validators` | Monad Infra validator snapshots | 20 minutes |
| `rpc` | Public Monad RPC, five-block samples | 20 minutes |
| `epochs` | gmonads.com | 1 hour |
| `performance` | gmonads.com, completed hours only | 4 hours |

| State | Meaning |
|---|---|
| `current` | Working and up to date |
| `error` | The last attempt failed, but the data is still recent enough to use |
| `stale` | No new data for longer than the limit above |
| `waiting` | Nothing collected yet |
| `paused` | Collection is paused, and the files keep their last good values |

In a script, stop when a source is not current:

```bash
if curl -fsS "$API/status?network=$NET" | jq -e 'all(.data[]; .state == "current")' >/dev/null; then
  echo "All sources are current"
else
  echo "A source is not current, or the API did not answer" >&2
fi
```

## Good to know

* The collector runs every 5 minutes, and API answers can be cached for up to 90 seconds. Polling more often than every 5 minutes returns the same data.
* The API allows 120 requests per minute per IP address, and 600 per minute in total. If you get `429`, wait for the number of seconds in the `Retry-After` header.
* Stake amounts are exact decimal strings in MON, so nothing is lost to rounding. Convert them with `tonumber` only for sorting or display.
* `null` means the source did not report a value. It never means zero.
* History starts on 23 December 2026, apart from a few earlier hours of block production. Gaps are left as gaps, not filled in.
* A change is found by comparing two snapshots. Its time is the time of the snapshot, not the exact on-chain time.

## Get validator alerts on Telegram

1. Open [the validator list on MonadLens](https://monadlens.luckyresearch.org/validators?network=mainnet), pick mainnet or testnet, and open a validator.
2. Select **Subscribe to alerts** and choose what you want to hear about.
3. For stake, set the smallest change worth a message. The default is 10,000 MON per snapshot, and 0 means any change.
4. Select **Connect Telegram**. [@MonadLensAlertsBot](https://t.me/MonadLensAlertsBot) opens. Press **Start**.
5. Check the validator and settings in the bot's message, then press **Confirm alerts**. Nothing is active until you confirm.

You can choose from:

| Alert | On by default |
|---|---|
| Stake changes | Yes, from 10,000 MON |
| Commission changes | Yes |
| Active status | Yes |
| Consensus set | Yes |
| VDP participation | Yes |
| Sync status | No |
| Daily snapshot (UTC) | No |

### What it looks like in Telegram

After you press **Start**, the bot shows the validator and the settings you picked, and waits for you to confirm. The values below are examples:

```
Confirm alert settings
Mainnet · Example Validator (#123)
02ab34cd56…7890abcd
Stake ≥ 10,000 MON, Commission, Active, Consensus set, VDP participation

Replaces settings for this validator. We store your chat ID and preferences. /stop removes all.

[ Confirm alerts ]  [ Cancel ]
```

When something changes, you get a message like this one:

```
MonadLens | Validator Alerts
Mainnet · Example Validator (#123)
Stake: 75,000,000 MON → 75,250,000 MON (+250,000 MON)
Commission: 10% → 5%
Monad Infra snapshot · 2026-12-24 07:50 UTC
LuckyResearch Labs

[ View validator ]  [ Manage alerts ]
```

These messages come from `@MonadLensAlertsBot`. Alerts from `monad-monitor.sh` come from your own bot and look different.

### Manage or stop

| Send | What it does |
|---|---|
| `/manage` | Shows your subscriptions, with buttons to edit or unsubscribe |
| `/stop` | Deletes all your subscriptions and any alerts still waiting to be sent |

### Limits

* The bot is a **free pilot** with room for 100 subscribers, and up to 3 validators each.
* It works in private chats only, not in groups.
* Alerts are based on snapshots. A change that is reversed between two snapshots can be missed, and alerts pause while the validator data is more than 20 minutes old.
* The stake minimum applies to each snapshot. Many small delegations that each stay under it won't trigger a message.
* In rare cases the same alert can arrive twice.
* A VDP alert reports what the public data shows. It is not an official notice from the delegation program.

### Privacy

The bot stores your Telegram chat ID, the validators and settings you chose, and the last values it saw for them. It doesn't ask for a wallet, phone number or email. `/stop` deletes your subscriptions.

We will never ask you for a bot token, private key or seed phrase. The only bot for this service is `@MonadLensAlertsBot`, so open it from the MonadLens site or the link on this page.
