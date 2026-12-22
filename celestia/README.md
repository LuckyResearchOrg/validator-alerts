# Celestia: validator and Fibre alerts

`celestia-monitor.sh` watches a Celestia validator and its Fibre server, on mainnet or Mocha. It sends alerts to Telegram (Discord optional) and calls your phone through PagerDuty when something serious happens.

Step-by-step guide (Telegram bot, PagerDuty, guided config, testing): https://services.luckyresearch.org/lucky-research-services/mainet/celestia/monitoring-and-alerts

## Layout

The validator and Fibre run on **separate servers**, and the script runs on both, each with its own config:

| Server | Example config |
|---|---|
| Validator | [`examples/validator.conf`](examples/validator.conf) |
| Fibre server | [`examples/fibre-server.conf`](examples/fibre-server.conf) |

Fibre's address is registered on-chain so clients can reach it. With Fibre on its own server, that public address isn't your validator's.

## What it checks

| Pages your phone (problem seen on 2 runs in a row, ~4 min) | Telegram only |
|---|---|
| A watched service stops (celestia-appd, fibre, your tunnel) | Disk ≥ 80% |
| Local RPC down, height stuck, catching up, behind the network | mTLS certificate expiring within 30 days |
| Missed blocks, validator jailed | Network card errors in the kernel log |
| Fibre not listening on its port (default 7980) | Fibre WARN/ERROR lines, unusual connection count |
| A TCP check fails (the other server is unreachable) | |
| Disk ≥ 95% | |

Which issues page (`PD_CRITICAL_KEYS`), how long a problem must last (`PD_MIN_RUNS`), thresholds and paths are all configurable.

## Two servers watching each other

Each server has a `TCP_CHECKS` entry pointing at the other:

- The validator checks Fibre's public port (`your-fibre-host:7980`). This is the only check that proves Fibre is reachable from outside.
- The Fibre server checks the validator's app gRPC and signer, at the same private addresses Fibre already uses (`--app-grpc-address`, `--signer-grpc-address`).

A machine that dies completely can't alert you itself, but the other one will.

Keep the app gRPC and signer ports on a private network, reachable only from the Fibre host, as the Celestia Fibre docs require. Never open them publicly for this check: it runs from the Fibre host. If both machines are in the same datacenter, consider one more check from a server at another provider.

## Quick start

Run this on the validator **and** on the Fibre server.

```bash
apt install -y jq curl

curl -fsSL -o /tmp/celestia-monitor.sh \
  https://raw.githubusercontent.com/LuckyResearchOrg/validator-alerts/v1.0.2/celestia/celestia-monitor.sh
less /tmp/celestia-monitor.sh            # read it before running anything as root
echo "ccaaff78077d4d985b826023a97d4e2ad1482b6e341e7e035259571d7c5f781a  /tmp/celestia-monitor.sh" | sha256sum -c - \
  && install -m 755 /tmp/celestia-monitor.sh /usr/local/bin/celestia-monitor.sh   # installs only if it prints OK
```

Config: the guide has guided commands that ask for each value and keep your token and key out of shell history. Or start from the example for this server (first install only, this replaces an existing config):

```bash
EXAMPLE=validator.conf                   # on the Fibre server: fibre-server.conf
install -m 600 /dev/null /etc/celestia-monitor.conf       # root-only before any secret goes in
curl -fsSL https://raw.githubusercontent.com/LuckyResearchOrg/validator-alerts/v1.0.2/celestia/examples/$EXAMPLE \
  >> /etc/celestia-monitor.conf
nano /etc/celestia-monitor.conf          # token, chat ID, PagerDuty key, paths, addresses
```

Test, then schedule:

```bash
celestia-monitor.sh --dry-run            # run every check, send nothing
celestia-monitor.sh --test               # test Telegram
celestia-monitor.sh --test-pd            # test PagerDuty (your phone rings)

(crontab -l 2>/dev/null | grep -v 'celestia-monitor.sh'; \
 echo '*/2 * * * * nice -n 19 ionice -c3 /usr/local/bin/celestia-monitor.sh >/dev/null 2>&1') | crontab -
```

## Commands

```
celestia-monitor.sh --dry-run            run all checks and print the result, send nothing, save nothing
celestia-monitor.sh --test               send a test message to Telegram/Discord and show the API answer
celestia-monitor.sh --test-pd            send a test page to PagerDuty
celestia-monitor.sh --maintenance 30     pause phone paging for 30 minutes
celestia-monitor.sh --maintenance off    resume paging early
```

Before a planned upgrade or reboot, pause paging on **both** servers, because the Fibre server also sees the validator go away. Telegram keeps working during maintenance.

## Config

Every setting and its default is at the top of the script. Anything you set in `/etc/celestia-monitor.conf` overrides it. Keep that file `chmod 600` and never commit it: it holds your bot token and PagerDuty key.

On Mocha you may prefer Telegram only (leave `PAGERDUTY_ROUTING_KEY` empty), or quieter paging:

```bash
PD_CRITICAL_KEYS='^(svc_.*|stall|jailed|diskfull_.*)$'
PD_MIN_RUNS=5
```

## Resource use

Each run takes a second or two and a few MB of RAM, mostly the `celestia-appd query` calls. When everything is healthy, no request goes to PagerDuty at all. A problem costs one HTTPS request when it starts and one when it clears. The cron line uses `nice -n 19 ionice -c3`, so the node always comes first.

## Updating

```bash
curl -fsSL -o /tmp/celestia-monitor.sh \
  https://raw.githubusercontent.com/LuckyResearchOrg/validator-alerts/<new-tag>/celestia/celestia-monitor.sh
echo "<sha256-from-the-release-notes>  /tmp/celestia-monitor.sh" | sha256sum -c - \
  && install -m 755 /tmp/celestia-monitor.sh /usr/local/bin/celestia-monitor.sh
celestia-monitor.sh --dry-run
```

Your config stays as it is. After every celestia-app upgrade, run `--dry-run` once: if height or missed blocks show `0` or `n/a` while the node is fine, the output format changed. Please open an issue.

## Uninstall

```bash
(crontab -l | grep -v 'celestia-monitor.sh') | crontab -
rm /usr/local/bin/celestia-monitor.sh /etc/celestia-monitor.conf
rm -rf /var/lib/celestia-monitor
```

## Notes

- Read-only: systemd state, local RPC, journal, `df`, `ss` and `celestia-appd query`. It never restarts or changes your node.
- The config file is loaded as bash, so the script refuses to load it unless it is owned by root and writable only by root. If it is readable by other users, the script sets it to `chmod 600` and sends you a warning. That is the only file it ever changes outside its state folder.
- For mTLS, only the public certificates are read, to warn before they expire. Private keys are never touched.
- The TCP checks only open and close a connection, without a TLS handshake. If the validator logs a handshake error every 2 minutes, keep only the app gRPC check.

MIT license, see [LICENSE](../LICENSE).
