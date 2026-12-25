# validator-alerts

Small bash scripts that watch a **Celestia** validator and its Fibre server, or a **Monad** node. They send alerts to **Telegram** (Discord optional) and **call your phone through PagerDuty** when something serious happens.

No agents, no exporters, no extra daemons. One script per chain, run by cron every 2 minutes, configured by one file in `/etc`.

| Chain | Script | Overview | Step-by-step guide |
|---|---|---|---|
| Celestia | `celestia/celestia-monitor.sh` | [celestia/README.md](celestia/README.md) | [services.luckyresearch.org](https://services.luckyresearch.org/lucky-research-services/mainet/celestia/monitoring-and-alerts) |
| Monad | `monad/monad-monitor.sh` | [monad/README.md](monad/README.md) | [services.luckyresearch.org](https://services.luckyresearch.org/lucky-research-services/mainet/monad/monitoring-and-alerts) |

## Public Monad services

| Service | What it helps you do | Start here |
|---|---|---|
| MonadLens Explorer | Look up blocks, transactions, addresses and validators, and compare validators | [monadlens.luckyresearch.org](https://monadlens.luckyresearch.org/?network=mainnet) |
| MonadLens Validator Alerts | Hear about stake, commission and status changes on Telegram | [@MonadLensAlertsBot](https://t.me/MonadLensAlertsBot) |
| Public API and network data | Use validator and network history in your own tools | [Public API](https://monadlens.luckyresearch.org/developers) |
| Monad Monitor | Get a phone call when your own node is in trouble | [monad/README.md](monad/README.md) |

### If you run a validator

**Hear about a problem while you can still act on it.** `monad-monitor.sh` runs on your node and checks services, votes, sync and disk every 2 minutes. If consensus stops or votes disappear, your phone rings through PagerDuty. The [Monitoring page](https://monadlens.luckyresearch.org/monitor?network=mainnet) on MonadLens prepares a config template for your node, and you add your tokens on the server, never on the website. See [monad/README.md](monad/README.md).

**Know when delegators move.** [@MonadLensAlertsBot](https://t.me/MonadLensAlertsBot) messages you on Telegram when your stake, active status, consensus set or VDP participation changes, so you don't have to keep checking a dashboard. See the [setup steps](monad/NETWORK-DATA.md#get-validator-alerts-on-telegram).

**Check that your blocks are landing.** Block trail on your validator's MonadLens page shows your latest finalized block, how long ago it was, and up to 100 recent ones.

**Choose where to host with real numbers.** [Network Live](https://monadlens.luckyresearch.org/network-stats?network=mainnet) shows how validators are spread across countries and hosting providers. The [VDP guide](https://monadlens.luckyresearch.org/validators/program?network=mainnet) sums up the delegation program's requirements and links to the official rules. [Validator Resources](https://monadlens.luckyresearch.org/validator-resources?network=mainnet) keeps the official node docs, upgrade instructions and other teams' tools in one place.

### If you delegate MON

**Compare before you choose.** The [validator list](https://monadlens.luckyresearch.org/validators?network=mainnet) puts commission, stake, status, VDP participation and location side by side. Open a validator to see its latest finalized blocks, its block production over the last 24 hours and its recorded history, not only today's numbers.

**Don't miss a change afterwards.** Subscribe to up to 3 validators and get a Telegram message if one raises its commission or drops out of the active set. You don't need to connect a wallet.

LuckyResearch Labs also runs a Monad validator, so use the data to compare for yourself. Nothing here is a recommendation to stake with anyone.

### If you build on Monad

**Skip running your own collector.** The [public API](https://monadlens.luckyresearch.org/developers) returns validators, stake, commission changes, epochs and network history as JSON, for mainnet and testnet. There is no API key, and browsers can call it directly.

**Know when not to trust a number.** One request tells you whether each data source is current, so your dashboard or script can stop instead of showing old data. See the [ready-to-use commands](monad/NETWORK-DATA.md#read-network-data).

MonadLens Explorer, the bot and the data service are free hosted services, and their source code is not published. The bot is a pilot with room for 100 subscribers. Only the scripts in this repository are open source (MIT). These are independent projects, not official Monad Foundation services.

## Common to both scripts

- Requirements: Ubuntu 22.04/24.04 (or similar), root, `curl`, `jq`, cron.
- They only read (systemd state, local RPC, journal, disk usage). They never restart or change your node.
- Telegram for everything, PagerDuty (Events API v2) for problems that threaten uptime, after they show up on 2 runs in a row. Pages resolve by themselves when the problem clears.
- Secrets live in a config file in `/etc`, readable by root only. Updating the script never touches it. Never commit that file anywhere.
- Install from a release tag, check its SHA-256 against the release notes, and read the script before you run it as root.
- Your bot token, webhook URL and PagerDuty key never appear in the process list (`ps`): they are passed to curl through a pipe, not as arguments.
- The config file must be owned by root and writable only by root, or the script won't load it (it is sourced as bash). See [SECURITY.md](SECURITY.md).

```
<script> --dry-run            run all checks and print the result, send nothing, save nothing
<script> --test               send a test message to Telegram/Discord and show the API answer
<script> --test-pd            send a test page to PagerDuty
<script> --maintenance 30     pause phone paging for 30 minutes (planned upgrade or reboot)
<script> --maintenance off    resume paging early
```

Give your Telegram bot a neutral name (not the name of a project) and disable joining groups in @BotFather.

Issues and pull requests are welcome.

## License

MIT, see [LICENSE](LICENSE). Built by LuckyResearch Labs.
