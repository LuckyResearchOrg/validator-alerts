# Monad: node alerts

`monad-monitor.sh` watches a Monad validator or full node, on mainnet or testnet. It sends alerts to Telegram (Discord optional) and calls your phone through PagerDuty when something serious happens.

Step-by-step guide (Telegram bot, PagerDuty, guided config, testing): https://services.luckyresearch.org/lucky-research-services/mainet/monad/monitoring-and-alerts

Looking for network-wide data, or Telegram alerts about stake, commission and VDP changes? See [NETWORK-DATA.md](NETWORK-DATA.md). Those are hosted services, separate from this script.

## Example configs

| Server | Example config |
|---|---|
| Mainnet validator | [`examples/mainnet-validator.conf`](examples/mainnet-validator.conf) |
| Testnet validator (Telegram only by default) | [`examples/testnet-validator.conf`](examples/testnet-validator.conf) |
| Full node (no vote check) | [`examples/fullnode.conf`](examples/fullnode.conf) |

## What it checks

| Pages your phone (problem seen on 2 runs in a row, ~4 min) | Telegram only |
|---|---|
| monad-bft or monad-execution stops | monad-rpc stops, local RPC not responding |
| No votes in 5 minutes (validators) | A few blocks behind the public RPC |
| Height stuck, more than 150 blocks behind | Disk ≥ 80% |
| monad-bft or monad-execution writes no log for 5 minutes (hung) | No "Run to block" log lines |
| Disk ≥ 95% | |

Which issues page (`PD_CRITICAL_KEYS`), how long a problem must last (`PD_MIN_RUNS`), thresholds and paths are all configurable.

## RPC

- The script reads the local height from monad-rpc at `http://127.0.0.1:8080`. monad-rpc starts listening on 8080 once statesync has completed, so until then you'll see "Local RPC not responding".
- It compares against the public RPC: `https://rpc.monad.xyz` on mainnet, `https://testnet-rpc.monad.xyz` on testnet (set `PUBLIC_RPC`).
- No monad-rpc on this server? Set `LOCAL_RPC=""` and `SERVICES="monad-bft monad-execution"`. The height checks are skipped and the log checks keep watching the node.
- Block port 8080 at the firewall. The official install guide's firewall rules only open SSH and the consensus ports, and the Monad team recommends keeping RPC closed. On a validator, the delegation program also asks you not to serve external RPC from the validator node.
- Blocking 8080 doesn't affect the script: it only queries monad-rpc on `127.0.0.1`, and UFW always allows loopback traffic. To check, `ufw status numbered` should show no rule for 8080, and `nc -vz -w 5 <server-ip> 8080` from another machine should time out or be refused.

## Quick start

```bash
apt install -y jq curl

curl -fsSL -o /tmp/monad-monitor.sh \
  https://raw.githubusercontent.com/LuckyResearchOrg/validator-alerts/v1.0.2/monad/monad-monitor.sh
less /tmp/monad-monitor.sh               # read it before running anything as root
echo "2157f8a5702afbd653bcb09db0a6030d92ff9bc8e8ffc7540ca7ed35b7831809  /tmp/monad-monitor.sh" | sha256sum -c - \
  && install -m 755 /tmp/monad-monitor.sh /usr/local/bin/monad-monitor.sh   # installs only if it prints OK
```

Config: the guide has guided commands that ask for each value and keep your token and key out of shell history. Or start from an example (first install only, this replaces an existing config):

```bash
EXAMPLE=mainnet-validator.conf           # or testnet-validator.conf, fullnode.conf
install -m 600 /dev/null /etc/monad-monitor.conf          # root-only before any secret goes in
curl -fsSL https://raw.githubusercontent.com/LuckyResearchOrg/validator-alerts/v1.0.2/monad/examples/$EXAMPLE \
  >> /etc/monad-monitor.conf
nano /etc/monad-monitor.conf             # token, chat ID, PagerDuty key
```

Test, then schedule:

```bash
monad-monitor.sh --dry-run               # run every check, send nothing
monad-monitor.sh --test                  # test Telegram
monad-monitor.sh --test-pd               # test PagerDuty (your phone rings)

(crontab -l 2>/dev/null | grep -v 'monad-monitor.sh'; \
 echo '*/2 * * * * nice -n 19 ionice -c3 /usr/local/bin/monad-monitor.sh >/dev/null 2>&1') | crontab -
```

## Commands

```
monad-monitor.sh --dry-run               run all checks and print the result, send nothing, save nothing
monad-monitor.sh --test                  send a test message to Telegram/Discord and show the API answer
monad-monitor.sh --test-pd               send a test page to PagerDuty
monad-monitor.sh --maintenance 30        pause phone paging for 30 minutes (planned upgrade or reboot)
monad-monitor.sh --maintenance off       resume paging early
```

Telegram keeps working during maintenance. Problems that clear are resolved in PagerDuty automatically.

## Config

Every setting and its default is at the top of the script. Anything you set in `/etc/monad-monitor.conf` overrides it. Keep that file `chmod 600` and never commit it: it holds your bot token and PagerDuty key.

## Resource use

Each run takes a second or two and a few MB of RAM, mostly reading 5 minutes of journal through `awk`. When everything is healthy, no request goes to PagerDuty at all. A problem costs one HTTPS request when it starts and one when it clears. The cron line uses `nice -n 19 ionice -c3`, so the node always comes first.

## Updating

```bash
curl -fsSL -o /tmp/monad-monitor.sh \
  https://raw.githubusercontent.com/LuckyResearchOrg/validator-alerts/<new-tag>/monad/monad-monitor.sh
echo "<sha256-from-the-release-notes>  /tmp/monad-monitor.sh" | sha256sum -c - \
  && install -m 755 /tmp/monad-monitor.sh /usr/local/bin/monad-monitor.sh
monad-monitor.sh --dry-run
```

Your config stays as it is. The vote and block checks read journal lines ("vote successful", "Run to block"), so after every Monad upgrade run `--dry-run` once: if votes or blocks show `0` while the node is fine, the log format changed. Please open an issue.

## Uninstall

```bash
(crontab -l | grep -v 'monad-monitor.sh') | crontab -
rm /usr/local/bin/monad-monitor.sh /etc/monad-monitor.conf
rm -rf /var/lib/monad-monitor
```

## Notes

- Read-only: systemd state, local RPC, journal and `df`. It never restarts or changes your node.
- The config file is loaded as bash, so the script refuses to load it unless it is owned by root and writable only by root. If it is readable by other users, the script sets it to `chmod 600` and sends you a warning. That is the only file it ever changes outside its state folder.

MIT license, see [LICENSE](../LICENSE).
