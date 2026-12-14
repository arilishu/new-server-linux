# Playbook: new server with the security and performance baseline

Step by step to bring an **Ubuntu 24.04 LTS** VPS to the same level as the original
server (`linux-ionos`, ia2). Each step says what to do, why, and how to verify it.
At the end, `scripts/baseline-check.sh` checks everything at once.

**How the server ends up:**

- From the internet only the web (80/443) is visible, and only through Cloudflare.
- Everything administrative (SSH, databases, panels) comes in through Tailscale.
- Automated tasks send mail **only when something fails**.
- There are daily backups both on and off the server.

The configuration files are in `configs/`, the scripts in `scripts/` and the
crontab in `crontab.example`. Each server's values (interface, SSH port, sites,
backups) go in a single file, `~/.config/server-baseline/baseline.env`, built by
copying `baseline.env.example`.

> **Before touching the firewall or SSH: have the provider's web console open**
> (IONOS, Hetzner, etc.). If something goes wrong, it's the only way in.

---

## 0. What you need before starting

- **VPS** with Ubuntu 24.04 LTS and access to its web console.
- **Cloudflare** with the zones (domains) that will point at the server. Create an
  **API token** (My Profile → API Tokens) with:
  - Zone → DNS → Edit
  - Zone → Zone Settings → Edit
  - Zone → Cache Purge → Purge
  - Zone Resources: All zones
- **Tailscale**: an account, with the Mac (or whichever machine you administer
  from) already in.
- **Resend**: a verified **subdomain** for sending alerts (e.g.
  `mailing.example.com`; verify the subdomain, not the root domain) and an API key
  with **send-only** permission, limited to that domain.
- **S3** (or another rclone-compatible destination) for the off-server backup
  copy. See step 11 for which permissions to grant it.

---

## 1. User, time and swap

```bash
# As root, once:
adduser USERNAME && usermod -aG sudo USERNAME
mkdir -p /home/USERNAME/.ssh && cp ~/.ssh/authorized_keys /home/USERNAME/.ssh/
chown -R USERNAME: /home/USERNAME/.ssh && chmod 700 /home/USERNAME/.ssh && chmod 600 /home/USERNAME/.ssh/authorized_keys
# Let the user use sudo without a password (the cron scripts need it):
echo 'USERNAME ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/90-USERNAME && chmod 440 /etc/sudoers.d/90-USERNAME

timedatectl set-timezone Etc/UTC     # all cron jobs and logs in UTC
hostnamectl set-hostname NAME

# Swap (if the provider doesn't include it): about half the RAM, at least 4 GB.
# Keeps a memory spike (a Next build, a WordPress import) from killing processes.
fallocate -l 8G /swapfile && chmod 600 /swapfile && mkswap /swapfile && swapon /swapfile
echo '/swapfile none swap sw 0 0' >> /etc/fstab
```

Log in as `USERNAME` in another terminal **before** continuing. From here on,
everything is done with that user.

**Verify:** `sudo -n true && echo ok`, `timedatectl | grep 'Time zone'` and `swapon --show`.

## 2. Hardened SSH

```bash
git clone <repo> ~/server-baseline && cd ~/server-baseline
SSH_PORT=2234 envsubst '${SSH_PORT}' < configs/ssh/99-hardening.conf | sudo tee /etc/ssh/sshd_config.d/99-hardening.conf
sudo sshd -t && sudo systemctl reload ssh
```

What it configures: non-standard port, no root, public key only,
`MaxAuthTries 3` and no X11.

**Note:** sshd uses the **first** occurrence of each option, and reads
`sshd_config.d/*.conf` before the rest of `sshd_config`. That's why everything goes
in that file instead of editing the main one. On the original server, an old line
(`PermitRootLogin prohibit-password`) beat the one saying `no` for months.

**Always verify** with `sudo sshd -T | grep -E '^(port|permitrootlogin|passwordauthentication|maxauthtries)'`
and not by reading the files. Test logging in on the new port **without closing the
current session**.

**Post-quantum key exchange:** OpenSSH ≥ 9.0 already prefers
`sntrup761x25519-sha512` (hybrid) by default, and ≥ 9.9 `mlkem768x25519-sha256`.
Nothing to configure; `baseline-check.sh` verifies it is the first of
`kexalgorithms`. **Don't** remove the classic algorithms: an old client without the
hybrid gets locked out, and with SSH only over Tailscale the other way in is the
provider's console.

## 3. Base firewall (ufw)

```bash
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow 2234/tcp          # temporary SSH: closed in step 4
sudo ufw allow 'Nginx Full'      # temporary 80/443: restricted to Cloudflare in step 9
sudo ufw enable
```

Sessions that are already open survive the `enable`, because ufw accepts
`ESTABLISHED` traffic before any rule.

## 4. Tailscale and SSH only over Tailscale

```bash
curl -fsSL https://tailscale.com/install.sh | sh
sudo tailscale up        # open the link and authorize the machine in the account
tailscale ip -4          # write it down: goes in TAILSCALE_IP of baseline.env
```

Test logging in from the Mac over Tailscale
(`ssh -p 2234 USERNAME@NAME.<tailnet>.ts.net`). Only once that works, close
public SSH:

```bash
sudo ufw allow in on tailscale0 to any port 2234 proto tcp comment 'SSH only via Tailscale'
sudo ufw delete allow 2234/tcp
```

In Tailscale, disable **key expiry** for this machine (Machines → … → Disable
key expiry). Otherwise it drops after 180 days and the server is left with no way in.

**Plan B** if Tailscale goes down: get in through the provider's web console and run
`sudo systemctl restart tailscaled`. In an emergency, `sudo ufw allow 2234/tcp`
(and close it afterwards).

## 5. Repo, configuration and mail alerts

```bash
mkdir -p ~/.config/server-baseline ~/.config/notify
cp ~/server-baseline/baseline.env.example ~/.config/server-baseline/baseline.env
cp ~/server-baseline/backup-targets.example.sh ~/.config/server-baseline/backup-targets.sh
chmod 600 ~/.config/server-baseline/*
# Fill in baseline.env: public interface (`ip -br a`), SSH port, Tailscale IP, sites.

cat > ~/.config/notify/resend.env <<'EOF'
RESEND_API_KEY=re_...
NOTIFY_FROM=noreply@mailing.example.com
NOTIFY_TO=yo@example.com
EOF
chmod 600 ~/.config/notify/resend.env
~/server-baseline/scripts/notify-email.sh "Test" "If this arrives, notifications work."
```

All scripts send alerts through `notify-email.sh` (Resend). **No local mail server
is installed**: if some tool "wants to send mail", turn off its own mailer and wrap
it in a script that calls `notify-email.sh` only when there is something to report
(see `rkhunter-report.sh`).

## 6. System updates

- **Daily security patches**: `unattended-upgrades` comes installed on Ubuntu.
  Confirm with `sudo cp configs/apt/20auto-upgrades /etc/apt/apt.conf.d/` and
  `systemctl is-enabled unattended-upgrades`. It uses the default origins
  (-security and ESM) and doesn't reboot on its own.
- **Full upgrade and reboot**: `scripts/system-update.sh` runs every day.
  It reboots if there is a new kernel. **Looking at `/var/run/reboot-required` is
  not enough**: on the original server that file wasn't being created, and a new
  kernel went 9 days without being loaded. That's why the script also compares
  `uname -r` with the newest kernel in `/boot`. With `AUTO_REBOOT="no"` it only
  alerts.
- **Major** versions (Ubuntu 26.04, PHP 8.4, MariaDB 12) don't update on their
  own. They are a separate decision, tested beforehand and done after the first
  point release (`.1`/`.2`).

## 7. fail2ban, auditd, rkhunter and AppArmor

```bash
sudo apt install -y fail2ban
sudo cp configs/fail2ban/jail.local /etc/fail2ban/jail.local && sudo systemctl restart fail2ban

# rkhunter pulls in postfix as a dependency, and its installer opens a dialog that,
# without a terminal (in a script or in the background), hangs apt forever. That's
# why the answers are given beforehand:
echo "postfix postfix/main_mailer_type select No configuration" | sudo debconf-set-selections
echo "postfix postfix/mailname string $(hostname -f)" | sudo debconf-set-selections
sudo DEBIAN_FRONTEND=noninteractive apt install -y auditd audispd-plugins rkhunter < /dev/null
sudo systemctl disable --now postfix

sudo cp configs/audit/hardening.rules /etc/audit/rules.d/ && sudo augenrules --load
sudo auditctl -l | wc -l          # 20

configs/rkhunter/settings.sh      # do this AFTER installing all the server's software
sudo rkhunter --check --sk --rwo  # no output = clean; if there are false positives, see settings.sh
```

- **fail2ban**: bans for 24 h on the fifth failed attempt within 10 minutes. The
  `recidive` jail bans repeat offenders for 7 days, on all ports.
- **auditd**: logs changes to users, sudoers, SSH, cron, firewall and kernel
  modules, and privilege escalations. **It does not audit every executed program
  (`execve`)**: with Docker it produces an unmanageable volume. To search events:
  `sudo ausearch -k identity` (or `sshd`, `cron`, `firewall`, `privesc`).
- **rkhunter**: `APT_AUTOGEN="true"` is mandatory. Without it, every `apt upgrade`
  fills the mail with false positives. Before accepting a change with `--propupd`,
  verify with `sudo dpkg -V <package>` (no output = the file is the package's).
- **AppArmor** is active on Ubuntu. Verify with `sudo aa-enabled`.

## 8. Docker

```bash
sudo apt install -y docker.io docker-compose-v2
sudo usermod -aG docker USERNAME        # log in again for the group to take effect
sudo cp configs/docker/daemon.json /etc/docker/daemon.json && sudo systemctl restart docker

# Docker bypasses ufw: cut off any container port from the internet.
sudo cp /etc/ufw/after.rules /etc/ufw/after.rules.bak
PUBLIC_IFACE=ens6 envsubst '${PUBLIC_IFACE}' < configs/ufw/after.rules.docker-user | sudo tee -a /etc/ufw/after.rules
sudo ufw reload
sudo iptables -L DOCKER-USER -v -n     # must show the DROP on the public interface
```

- `daemon.json` does two things. It rotates container logs (10 MB × 3); without
  that, a container with lots of logs fills the disk. And it uses `/24` networks
  inside `10.0.0.0/8`, so Docker doesn't run out of subnets when there are many
  Compose projects.
- **The underlying problem**: a `ports: "5432:5432"` publishes the port with
  Docker's own iptables rules, and **ufw doesn't filter it** even if `ufw status`
  doesn't show it. On the original server that's how Postgres, the Supabase pooler
  and Kong ended up open to the internet. The `DOCKER-USER` rule drops every new
  connection that comes in on the public interface to any container, including
  future ones.
- Consequence: **a Docker service that has to be public goes behind nginx**. And
  it's a good idea to publish ports on `127.0.0.1:` anyway, so it doesn't depend on
  a single barrier.
- Databases are accessed from outside only over Tailscale (`IP_TAILSCALE:port`).

## 9. nginx behind Cloudflare

```bash
sudo apt install -y nginx certbot python3-certbot-dns-cloudflare
sudo sed -i 's/# server_tokens off;/server_tokens off;/' /etc/nginx/nginx.conf
# Ubuntu's nginx.conf still accepts TLS 1.0 and 1.1:
sudo sed -i 's/^\(\s*\)ssl_protocols .*/\1ssl_protocols TLSv1.2 TLSv1.3;/' /etc/nginx/nginx.conf
sudo cp configs/nginx/sites/000-default-reject /etc/nginx/sites-available/
sudo ln -sf /etc/nginx/sites-available/000-default-reject /etc/nginx/sites-enabled/
sudo rm -f /etc/nginx/sites-enabled/default

# Cloudflare token for certbot (and for the scripts that call the API):
printf 'dns_cloudflare_api_token = %s\n' 'TOKEN' | sudo tee /etc/letsencrypt/cloudflare.ini >/dev/null
sudo chmod 600 /etc/letsencrypt/cloudflare.ini

# Cloudflare ranges: real_ip in nginx + 80/443 ONLY from Cloudflare.
~/server-baseline/scripts/cloudflare-ips-update.sh
sudo ufw allow in on tailscale0 to any port 80,443 proto tcp comment 'web via Tailscale (origin debugging)'
sudo ufw delete allow 'Nginx Full'
```

**How it ends up:**

- **Only Cloudflare reaches nginx.** Hitting the server's IP directly gets no
  response, so Cloudflare's WAF can't be bypassed.
  `cloudflare-ips-update.sh` runs every week: it adds or removes only the ranges
  that changed, validates the list before touching anything and never leaves it
  empty.
- **Real visitor IP**: `conf.d/cloudflare-realip.conf` makes `$remote_addr` the
  client's IP on all sites (rate limits, logs, WordPress). It only trusts the
  `CF-Connecting-IP` header on connections coming from Cloudflare's ranges, so it
  can't be spoofed.
  **Never** read `CF-Connecting-IP` by hand in a `map` or in the app: on a host that
  doesn't go through Cloudflare, anyone can send it and pick their IP.
- **Default server** (`000-default-reject`): an unknown Host or SNI is dropped
  (444, or the TLS handshake rejected). Without this, nginx uses the first site in
  alphabetical order as the default, and the raw IP serves that site.

**Rules for every new domain or subdomain:**

1. **Proxied DNS record** (orange cloud). A DNS-only one doesn't work: the origin
   doesn't answer anyone else.
2. **A single subdomain level**: `app-cliente.example.com`, not
   `app.cliente.example.com`. Cloudflare's free certificate (Universal SSL) doesn't
   cover third levels.
3. **Certificates always via DNS-01**, never `certbot --nginx`. With port 80
   closed, HTTP-01 can't renew. Also, `--nginx` picks the first server block that
   matches and may install the certificate on another site (on the original it
   broke TLS for all the sites under a wildcard). Options:
   ```bash
   # Domain wildcard (covers all its one-level subdomains):
   sudo certbot certonly --dns-cloudflare --dns-cloudflare-credentials /etc/letsencrypt/cloudflare.ini \
        --dns-cloudflare-propagation-seconds 30 --cert-name example-wildcard -d '*.example.com'
   # Or one per site:
   sudo certbot certonly --dns-cloudflare --dns-cloudflare-credentials /etc/letsencrypt/cloudflare.ini \
        --dns-cloudflare-propagation-seconds 30 -d example.com -d www.example.com
   sudo certbot renew --dry-run
   ```
4. Start from `configs/nginx/sites/app.example.conf` or `wordpress.example.conf`.

**Temp dirs owned by the worker.** The worker user (`user` in `nginx.conf`, usually
`www-data`) must own `/var/lib/nginx` and its subtrees. When a proxied response is
larger than the in-memory proxy buffers, nginx spills it to a temp file under
`/var/lib/nginx/proxy/<x>/<yy>/`; if the worker can't write there it returns **502/520,
only on large responses and intermittently** (small ones stay in memory). On the
original these dirs were `nobody:root 0700` while the worker ran as `www-data`, so
large images/PDFs failed at random through Cloudflare but worked when hitting nginx
directly. Fix: `sudo chown -R www-data:root /var/lib/nginx && sudo systemctl reload nginx`.
`baseline-check.sh` checks this.

**Per-zone settings in Cloudflare** (dashboard, or API with the same token):

- **SSL/TLS → Overview**: **Full (strict)** mode.
- **SSL/TLS → Edge Certificates**:
  - **Always Use HTTPS**: On.
  - **HSTS**: Enable, Max-Age 6 months, No-Sniff On, **Preload Off**.
    **Apply to subdomains** On *only if* no subdomain works over http alone (e.g.
    a webmail on an old hosting).
  - Note: "HSTS configured with max-age=0" **overrides** nginx's HSTS and cancels
    it. On the original this happened across an entire zone without anyone
    noticing.
- **Rocket Loader**: Off on apps with their own CSP (it clashes with it).
- Via API: `PATCH /zones/<id>/settings/security_header`. Purge a URL:
  `POST /zones/<id>/purge_cache` with `{"files":["https://..."]}`. Prefer targeted
  URLs over `purge_everything`.

**Verify:** `sudo ufw status` (`# cloudflare` rules, no `Nginx Full`), a site
responds through its domain, and `curl -m5 https://PUBLIC_IP` from outside times
out.

## 10. HTTP security headers

```bash
sudo cp configs/nginx/conf.d/security-headers.conf /etc/nginx/conf.d/
sudo cp configs/nginx/snippets/security-headers.conf /etc/nginx/snippets/
sudo nginx -t && sudo systemctl reload nginx
```

All sites inherit this, new ones included:

| Header | Default value | Why this value |
|---|---|---|
| Strict-Transport-Security | `max-age=31536000` | In zones with HSTS in Cloudflare, Cloudflare's takes precedence |
| X-Content-Type-Options | `nosniff` | |
| X-Frame-Options | `SAMEORIGIN` | Not `DENY`: some apps show their PDFs in their own iframe, and Elementor uses same-origin iframes |
| Referrer-Policy | `strict-origin-when-cross-origin` | |
| Permissions-Policy | `camera=(), microphone=(), geolocation=()` | Per-host exceptions in the `map`. `payment` is left alone: Google/Apple Pay inside PayPal, Mercado Pago or Rebill |
| Content-Security-Policy | `upgrade-insecure-requests; frame-ancestors 'self'; base-uri 'self'` | No `object-src 'none'`: WordPress's "File" block shows PDFs with `<object>` |
| X-Powered-By | hidden | |
| Server | `nginx` without version; behind Cloudflare, `cloudflare` | |

- Each header is added **only if the app doesn't send it** (a `map` over
  `$upstream_http_*`). That way it isn't duplicated and doesn't override a stricter
  one from the app.
- **nginx gotcha**: a `server` or `location` with **any** `add_header` loses all the
  inherited ones. There you have to put
  `include snippets/security-headers.conf;`.
- The base CSP **doesn't restrict where scripts come from**. That's done per app,
  first in `Content-Security-Policy-Report-Only`, watching the console, and only
  then for real.
- **Own apps**:
  - session cookies `Secure; HttpOnly; SameSite=Lax` (or `Strict`);
  - Next with `poweredByHeader: false`;
  - no secrets or tokens in URLs.

**Verify:**

- `scripts/headers-check.py https://site/ ...`
- **Always in a browser**:
  `NODE_PATH=~/tools/node_modules node scripts/browser-check.js https://site/ ...`.
  curl doesn't see console errors. On the original, `nosniff` exposed an admin that
  was serving its JavaScript as 404 `text/plain`.

## 11. Backups

```bash
sudo apt install -y rclone
rclone config            # create the remote (e.g. "awsbackup", type s3)
# Fill in ~/.config/server-baseline/backup-targets.sh and S3_REMOTE in baseline.env
~/server-baseline/scripts/backup.sh && ls ~/backups/db/$(date -u +%F)/
```

- **What is backed up**:
  - all databases (Postgres with `pg_dumpall`, MariaDB with `mariadb-dump`);
  - everything that **can't be regenerated**: `.env`, own certificates and keys,
    uploads, code that isn't in git.
  - Left out: `node_modules`, `.next`, `.venv`, caches, and the raw database files
    (`db-data`: copied hot they're useless).
- **How**:
  - one folder per day, with a `sha256` of each file and 7 days kept locally;
  - copy to S3 with 30 days;
  - a MariaDB dump without the `Dump completed` line is discarded, because it was
    cut short.
- **S3 permissions**: preferably an IAM key that can **only write** to the bucket,
  with expiry handled by a bucket lifecycle rule (`S3_RETENTION_DAYS=0`). And if
  possible, Object Lock. With a key that can also delete (as on the original),
  whoever takes over the server can delete the backups.
- WordPress sites also make their own dump **before** each update (step 12).
- **Restore** (test it at least once on each new server):
  ```bash
  sha256sum -c file.sql.gz.sha256
  zcat main.sql.gz | docker exec -i my-postgres psql -U postgres
  zcat site-mariadb.sql.gz | docker exec -i site-db sh -c 'mariadb -uroot -p"$MARIADB_ROOT_PASSWORD"'
  tar -xzf site.tar.gz -C /home/USERNAME/
  ```

## 12. Apps and WordPress

**Own apps (Node/Next/Python with pm2):**

- They listen on `127.0.0.1` and nginx publishes them. Template in
  `configs/pm2/ecosystem.config.example.js`.
- Exception: Next 16 with rewrites in the proxy/middleware breaks with
  `-H 127.0.0.1` (500, `EPROTO`). There it stays on `0.0.0.0` and ufw covers it.
- `pm2 startup` (once) + `pm2 save` after every process change.
- Logs in the project folder, with `time: true` and logrotate
  (`configs/logrotate/app-logs.example`).
- Changing `args` or `out_file` requires `pm2 delete` + `pm2 start` + `pm2 save`;
  `restart` doesn't pick them up.
- **Next.js in production**:
  - `rm -rf .next` before every build: a build on top of another leaves old chunks
    and the page comes out unstyled;
  - in `standalone` mode, copy `.next/static` (and `public`) into
    `.next/standalone/` and restart. Otherwise the JS returns 404.
- If the app has a health check, close it off from the outside
  (`location = /health { return 404; }`) and query it over loopback.
- `.env` with `chmod 600`, out of git, and in the backups.

**WordPress (Docker):**

- One folder per site with `configs/wordpress/`:
  - `docker-compose.yml` (from `.example`) + `docker-compose.override.yml`;
  - `php-security.ini`, `apache-security.conf`, `apache-override.conf`;
  - `.env` with `chmod 600`;
  - the `quiet-auto-update-emails.php` mu-plugin in `wp-content/mu-plugins/`.
- **Hardening it brings**:
  - `DISALLOW_FILE_EDIT`;
  - no PHP execution in uploads;
  - XML-RPC, `readme.html` and `.sql`/`.bak`/`.log` files blocked;
  - `session.upload_progress` off;
  - `expose_php` off;
  - uploads up to 3 MB;
  - per-container memory cap;
  - the real IP arrives via `X-Real-IP`.
- In the admin panel:
  - rename the `admin` user;
  - 2FA for administrators;
  - "Discourage search engines" on test sites.
- **Daily update**: `scripts/wp-update.sh /path/to/site` with a `wp-update.env` in
  the folder. It does a pre-update dump, applies image patches, core, plugins and
  themes (except custom ones), translations and a health check. If it fails, it
  alerts with the command to roll back. Stagger the schedules of the sites.
- **Premium themes and plugins** that only update from wp-admin (ThemeREX,
  Slider Revolution, etc.) aren't covered by the automatic update: you need a
  dedicated alert for when a new version comes out.

## 13. Scheduled tasks, reboots and weekly report

- Load `crontab.example` (changing `R` and `USERNAME`) with `crontab -e`.
- Criterion for **all** tasks: they leave a log with retention and send mail **only
  if they fail** (or if you need to know right away, like a reboot).
- Watch the **exit code**: that of a `{ ...; echo done; }` block is the `echo`'s,
  not that of the command that matters. On the original, a cron `curl` returned 503
  for two months (66 runs) without anyone noticing.
- **Weekly report**: a single mail with backups, packages, containers, WordPress and
  disk, built by reading the logs (example in `examples/weekly-report.py`). It has
  to flag as a problem both what failed and what **didn't run**.
- **Planned reboot**: `scripts/pre-reboot-snapshot.sh && sudo reboot`. 3 minutes
  after boot, `post-reboot-check.sh` compares against the snapshot and sends the
  result (containers, pm2, ufw, `DOCKER-USER`, ports, Tailscale, sites).

## 14. Final verification

```bash
~/server-baseline/scripts/baseline-check.sh
```

It must end with **0 failures**. Warnings are reviewed one by one; some are
acceptable, such as apps on `0.0.0.0` covered by ufw or a new kernel waiting for
the morning reboot.

From outside the server (the Mac, without Tailscale):

- `nc -vz PUBLIC_IP 2234` → timeout
- `curl -m5 https://PUBLIC_IP` → timeout
- `nc -vz PUBLIC_IP 5432` → timeout

Plus [securityheaders.com](https://securityheaders.com) for each domain.

---

## Performance: what's been learned so far

**WordPress:**

- **Page cache** (WP-Optimize, WP Super Cache): cart, checkout and "my account"
  are excluded automatically. If a change doesn't show up, clear the plugin's cache
  and, if needed, purge the URL in Cloudflare.
- **Opcache**: the official image's default (128 MB / 4000 files) fills up with
  WooCommerce + Elementor + a premium theme (~18k files). Measure with
  `opcache_get_status()` and, if it's full, mount `php-performance.ini`.
- **WebP images**: generate `foo.jpg.webp` on upload and serve it at the same URL
  with rules in `uploads/.htaccess` (based on `Accept`). That way it works in all
  browsers, Safari included. Avoid solutions that rewrite the HTML (they leave
  Safari without WebP) or that send images to an external service.
- **Extra scripts**: remove reCAPTCHA from pages without a form, and mediaelement
  if there's no audio or video. Watch out for forms in popups or footers: those do
  need reCAPTCHA.
- **Google tags**: don't load the same GA4 twice (Site Kit + Tag Manager). On the
  original, removing a duplicate container saved ~470 KB per page.
- **`mem_limit`** per container according to the site, so one doesn't take all the
  RAM from the others.

**Apps:**

- Next: `rm -rf .next` on every build and `max_memory_restart` in pm2.

**Server:**

- `gzip on` in nginx (Cloudflare compresses too).
- Swap.
- Rotated Docker logs.
- Weekly `docker image prune`.

---

## Pending improvements (not on the original server)

- S3 key that can only write, plus lifecycle and Object Lock on the bucket (step 11).
- Full CSP per app (`script-src`/`style-src`), starting in Report-Only.
- 2FA on the WordPress sites.
- Generic weekly report, configurable via `baseline.env`.
- **Post-quantum TLS from Cloudflare to the origin** (X25519MLKEM768). Cloudflare
  already uses it with browsers, but the Cloudflare → nginx leg stays classical as
  long as the server has OpenSSL < 3.5 (Ubuntu 24.04 ships 3.0). With Ubuntu 26.04
  (OpenSSL 3.5): set `ssl_ecdh_curve X25519MLKEM768:X25519:prime256v1;` in
  `nginx.conf` and verify with `openssl s_client -groups X25519MLKEM768`.
  Decided on 2026-12-03 to do nothing before that migration: the risk is
  "harvest now, decrypt later" on a leg between datacenters, and certificates/signatures
  aren't the problem (they can't be broken retroactively).
