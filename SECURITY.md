# Security

## Reporting a problem

Please don't open a public issue for a security problem. Use the **Security** tab of this repository and click **Report a vulnerability**, so it can be fixed before details are public.

Only the latest release is supported.

## How the scripts handle your secrets

- Your Telegram bot token, chat ID, Discord webhook URL and PagerDuty key live only in `/etc/celestia-monitor.conf` or `/etc/monad-monitor.conf` on your own server. Nothing is sent to LuckyResearch or any other third party.
- They are sent only to the service they belong to (Telegram, Discord, PagerDuty), over HTTPS with certificate checks, to deliver your alerts.
- They never appear in the process list (`ps`): they reach curl through a pipe, not as command-line arguments.
- The config file is loaded as bash, so the scripts refuse to load it unless it is owned by root and writable only by root.
- The scripts open no ports and run no service. They read local state (systemd, local RPC, journal, disk usage) and never restart or change your node. The Celestia script runs `celestia-appd comet show-validator` locally to get your validator's public key for the missed-block check; private keys are never copied or sent.

## MonadLens Validator Alerts is separate

The scripts in this repository never contact the [MonadLens Validator Alerts](monad/NETWORK-DATA.md) bot or the MonadLens API. That bot is a hosted service run by LuckyResearch Labs. If you subscribe, it stores your Telegram chat ID, the validators and settings you chose, and the last values it saw. `/stop` deletes your subscriptions. It never needs your bot token, PagerDuty key or validator keys.

## Installing safely

- Install from a release tag, not from `main`.
- Check the SHA-256 of the script against the release notes before installing. The install commands in the READMEs do this for you.
- Read the script before running it as root.
