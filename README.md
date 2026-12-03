# server-baseline

The security, operations and performance baseline for ia2's servers, ready to
apply to a new VPS (Ubuntu 24.04 LTS) and to audit an existing one.

- **[PLAYBOOK.md](PLAYBOOK.md)**: the step-by-step in order, with the reasoning
  behind each decision and how to verify it. Start here.
- **`scripts/baseline-check.sh`**: checks a server against the baseline and lists
  what passes and what doesn't. Changes nothing.

## What's in here

| Folder / file | What it is |
|---|---|
| `configs/` | Configuration files exactly as they go on the server (ssh, fail2ban, apt, ufw, docker, auditd, rkhunter, nginx, WordPress, pm2, logrotate). Each one says at the top where it goes and how to install it. |
| `scripts/` | The automated tasks: backup, OS and Docker updates, daily WordPress update, Cloudflare ranges, rkhunter, planned reboot, mail alerts, and the checks. |
| `baseline.env.example` | Per-server settings (interface, SSH port, Tailscale, sites, backups). Goes to `~/.config/server-baseline/baseline.env`. |
| `backup-targets.example.sh` | What `backup.sh` backs up. Goes to `~/.config/server-baseline/backup-targets.sh`. |
| `crontab.example` | Schedules for all the tasks. |
| `examples/` | Server-specific things, as reference (the original's weekly report). |

The scripts run **from the repo** (cron points at
`~/server-baseline/scripts/...`), so a `git pull` updates them. Everything that
changes from one server to another lives in `baseline.env`; secrets (Resend,
Cloudflare, S3) stay in `chmod 600` files outside the repo.

## Checks

```bash
scripts/baseline-check.sh                      # the whole baseline
scripts/headers-check.py https://site/ ...    # security headers table
NODE_PATH=~/tools/node_modules node scripts/browser-check.js https://site/ ...   # browser errors
```

## Origin

Comes from the `linux-ionos` server (ia2), hardened between August and November
2026. The history of each decision is in that server's `~/SECURITY-HARDENING.md`;
the inventory of what runs there, in its `~/CLAUDE.md`. This repo is the reusable
part: if something new is learned on any server, it goes here.
