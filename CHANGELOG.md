# Changelog

## v1.0.2

Hardening, no change in what is checked or when alerts are sent.

- The config file is loaded only if it is owned by root and writable only by root. Otherwise the script stops with a message that says how to fix it (also written to the system journal). If the file is readable by other users, the script sets it to `chmod 600` and sends one warning.
- The Telegram bot token and Discord webhook URL are checked for the expected format before use, so a stray quote or line break can't change the curl command.
- `TCP_CHECKS` entries must be `host:port` (or `[IPv6]:port`). They are passed to the connection test as arguments, not pasted into a command. Bad entries and a bad `FIBRE_PORT` are reported on Telegram and never page.
- URLs and paths from the config can no longer be read as command options (`--url`, `--`).
- Names, labels and paths from the config are escaped in Telegram messages, so a `&` or `<` in them no longer makes Telegram reject the alert.
- State files are created readable by root only. Maintenance mode is limited to 7 days.
- After updating, run `--dry-run` once. If it says the config "must be owned by root", run the `chown`/`chmod` command it shows.

SHA-256:

```
ccaaff78077d4d985b826023a97d4e2ad1482b6e341e7e035259571d7c5f781a  celestia/celestia-monitor.sh
2157f8a5702afbd653bcb09db0a6030d92ff9bc8e8ffc7540ca7ed35b7831809  monad/monad-monitor.sh
```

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
