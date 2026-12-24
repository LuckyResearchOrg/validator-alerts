# validator-alerts

Small bash scripts that watch a **Celestia** validator and its Fibre server, or a **Monad** node. They send alerts to **Telegram** (Discord optional) and **call your phone through PagerDuty** when something serious happens.

No agents, no exporters, no extra daemons. One script per chain, run by cron every 2 minutes, configured by one file in `/etc`.

| Chain | Script | Overview | Step-by-step guide |
|---|---|---|---|
| Celestia | `celestia/celestia-monitor.sh` | [celestia/README.md](celestia/README.md) | [services.luckyresearch.org](https://services.luckyresearch.org/lucky-research-services/mainet/celestia/monitoring-and-alerts) |
| Monad | `monad/monad-monitor.sh` | [monad/README.md](monad/README.md) | [services.luckyresearch.org](https://services.luckyresearch.org/lucky-research-services/mainet/monad/monitoring-and-alerts) |

## Monad network data and community alerts

Two free hosted services from LuckyResearch Labs work alongside the Monad script. There is nothing to install, and [monad/NETWORK-DATA.md](monad/NETWORK-DATA.md) has the commands and setup steps.

- **Network data**: read validators, stake, commission, epochs and network activity for mainnet and testnet with `curl`, and check whether each data source is up to date. The data comes from our Monad Data Collector.
- **MonadLens Validator Alerts**: a Telegram bot, [@MonadLensAlertsBot](https://t.me/MonadLensAlertsBot), that messages you when a validator's stake, commission or status changes. It is not an uptime monitor, so keep `monad-monitor.sh` for your own node.

The source code of these two services is not published and is not part of this repository. The MIT license covers only what is in this repository.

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
