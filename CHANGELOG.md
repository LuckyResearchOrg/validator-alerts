# Changelog

## v1.0.1

- The Telegram bot token, Discord webhook URL and PagerDuty routing key are no longer passed to `curl` or `jq` as command-line arguments, so other users on the server can't see them in `ps` while an alert is being sent. Nothing else changed: config files from v1.0.0 work as they are.
- Install instructions now check the script's SHA-256 before installing.

SHA-256:

```
41febcb6f69acbf3b8283c3e50946cc812b73407f1b08bbca27bafb422fc4f39  celestia/celestia-monitor.sh
748383fe3b95b1dc2cc044cbab2e82f9109db922bb35ea15a7b176c0ea9d13cd  monad/monad-monitor.sh
```

## v1.0.0

- First public release.
