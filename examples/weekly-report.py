#!/usr/bin/env python3
# EXAMPLE, not meant to be used as is: it is the weekly report of the original
# server (ia2, linux-ionos). It has its own paths, WordPress sites and schedules.
# Use it as a starting point for another server's: it reads the logs left by the
# baseline scripts and sends a single mail per week with what happened and what
# failed or didn't run.
"""Weekly VPS report: backups and updates from the last 7 days.

Runs nothing: it reads the logs left by the other crons and sends a single mail
with notify-email.sh. Runs Sunday 07:30 UTC, after everything else on Sunday:
full backup 02:30, Docker 03:00, databases 03:30, ecobaires 03:45, WordPress
04:15/04:30/04:45 and operating system 07:00.

Usage: weekly-report.py [--dry-run]    --dry-run prints the mail instead of sending it.
"""
import datetime as dt
import glob
import gzip
import os
import re
import shutil
import socket
import subprocess
import sys

HOME = "/home/lishu"
BACKUPS = f"{HOME}/backups"
NOW = dt.datetime.now(dt.timezone.utc)
TODAY = NOW.date()
SINCE = TODAY - dt.timedelta(days=6)
WEEKDAYS = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]

# What is inside each container that update-all.sh updates.
DOCKER_NOTES = {
    "postgres": "mimediapp, matana, nucci and metabase databases",
}

# (site, logs, frequency, cron schedule in UTC; None = weekly)
WP_SITES = [
    ("karistiberman.com", f"{BACKUPS}/karistiberman-update-*.log", "every day", (4, 30)),
    ("daia.ia2.agency", f"{HOME}/daia/site/backups/update-*.log", "every day", (4, 15)),
    ("csha.org.ar", f"{HOME}/csha/backups/update-*.log", "every day", (4, 45)),
    ("ecobaires.com.ar", f"{BACKUPS}/ecobaires-update-*.log", "Sundays", None),
]

# New sites: don't count the days before their first update as missing.
WP_SITE_START = {
    "csha.org.ar": dt.date(2026, 10, 23),
}

problems = []


def file_date(path):
    m = re.search(r"\d{4}-\d{2}-\d{2}", os.path.basename(path))
    return dt.date.fromisoformat(m.group(0)) if m else None


def in_period(day):
    return day is not None and SINCE <= day <= TODAY


def period_files(pattern):
    """Files from the glob whose date (in the name) falls in the period, oldest to newest."""
    return sorted((p for p in glob.glob(pattern) if in_period(file_date(p))), key=file_date)


def read(path):
    opener = gzip.open if path.endswith(".gz") else open
    with opener(path, "rt", errors="replace") as f:
        return f.read()


def expected_daily_runs(hour, minute, start=None):
    """Expected runs of a daily cron: today's counts only if its time has already passed."""
    ran_today = (NOW.hour, NOW.minute) >= (hour, minute)
    since = max(SINCE, start) if start else SINCE
    return max((TODAY - since).days + (1 if ran_today else 0), 0)


def short(day):
    return day.strftime("%d/%m")


def human(n):
    for unit in ("B", "KB", "MB", "GB"):
        if n < 1024:
            return f"{n:.0f} {unit}" if unit in ("B", "KB") else f"{n:.1f} {unit}"
        n /= 1024
    return f"{n:.1f} TB"


def full_backup_paths():
    """Paths that backup-daily.sh puts in the tar, read from the script itself to avoid drifting out of sync."""
    script = read(f"{HOME}/bin/backup-daily.sh")
    paths = re.findall(r"^(/\S+) \\$", script, re.M)
    return [p.replace(HOME, "~") for p in paths]


def section_full_backup():
    lines = ["FULL SERVER BACKUP (Sundays 02:30)"]
    tars = period_files(f"{BACKUPS}/vps-backup-*.tar.gz")
    if not tars:
        problems.append("The full server backup was not generated this week")
        return lines + ["  ✗ No full backup in the period"]

    tar = tars[-1]
    lines.append(f"  ✓ {short(file_date(tar))}: {human(os.path.getsize(tar))}")

    log = read(f"{BACKUPS}/vps-backup-cron.log").splitlines()
    created = [i for i, line in enumerate(log) if "Backup created:" in line and os.path.basename(tar) in line]
    if created:
        # The log doesn't separate runs: this backup's run is the dumps right before
        # "Backup created" and the [S3] lines right after.
        i = created[-1]
        start = i
        while start > 0 and " dump " in log[start - 1]:
            start -= 1
        end = i + 1
        while end < len(log) and log[end].startswith("[S3]"):
            end += 1
        block = log[start:end]
        ok = [m.groups() for m in (re.search(r"\[OK\] dump (\S+) \((.+)\)", l) for l in block) if m]
        bad = [m.group(1) for m in (re.search(r"dump failed (\S+)", l) for l in block) if m]
        lines.append("    Databases: " + (", ".join(f"{n} ({s})" for n, s in ok) or "none"))
        if bad:
            problems.append(f"Full backup: dump failed for {', '.join(bad)}")
            lines.append(f"    ✗ Failed: {', '.join(bad)}")
        if any("Upload OK" in l for l in block):
            lines.append("    Copy on Amazon S3: OK (kept for 30 days)")
        else:
            problems.append("Full backup: not uploaded to S3")
            lines.append("    ✗ Not uploaded to S3")
    lines.append("    Files: " + ", ".join(full_backup_paths()))
    return lines


def section_daily_backup():
    lines = ["DAILY DATABASE AND FILE BACKUP (every day 03:30)"]
    logs = period_files(f"{BACKUPS}/db/backup-*.log")
    expected = expected_daily_runs(3, 30)
    ok = [p for p in logs if "Backup completed OK" in read(p)]
    bad = [p for p in logs if p not in ok]
    missing = expected - len(logs)

    mark = "✓" if not bad and missing <= 0 else "✗"
    lines.append(f"  {mark} {len(ok)} of {expected} days OK")
    if bad:
        days = ", ".join(short(file_date(p)) for p in bad)
        problems.append(f"Daily backup with errors: {days}")
        lines.append(f"    ✗ With errors: {days}")
    if missing > 0:
        problems.append(f"Daily backup: {missing} day(s) did not run")
        lines.append(f"    ✗ {missing} day(s) did not run")

    if logs:
        last = read(logs[-1]).splitlines()
        items = []
        for current, following in zip(last, last[1:]):
            target = re.search(r"-> (\S+?)\.(?:sql|tar)\.gz", current)
            size = re.search(r"OK \((.+)\)", following)
            if target and size:
                items.append(f"{target.group(1)} ({size.group(1)})")
        lines.append("    Includes: " + ", ".join(items))
        lines.append("    Copy on Amazon S3: kept for 30 days")
    return lines


def section_os():
    lines = ["OPERATING SYSTEM (every day 07:00)"]
    try:
        pretty = re.search(r'^PRETTY_NAME="(.+)"', read("/etc/os-release"), re.M).group(1)
        lines.append(f"  {pretty} · kernel {os.uname().release}")
    except (OSError, AttributeError):
        pass

    changes = []  # (day, text)
    for path in ("/var/log/apt/history.log.1.gz", "/var/log/apt/history.log"):
        try:
            text = read(path)
        except OSError:
            continue
        for block in text.split("\n\n"):
            started = re.search(r"Start-Date: (\d{4}-\d{2}-\d{2})", block)
            if not started or not in_period(dt.date.fromisoformat(started.group(1))):
                continue
            day = dt.date.fromisoformat(started.group(1))
            for action, sign in (("Upgrade", ""), ("Install", "new: "), ("Remove", "removed: "), ("Purge", "removed: ")):
                found = re.search(rf"^{action}: (.+)$", block, re.M)
                if not found:
                    continue
                for pkg, ver in re.findall(r"([^\s,()]+?)(?::[a-z0-9]+)? \(([^)]*)\)", found.group(1)):
                    parts = [v.strip() for v in ver.split(",") if v.strip() != "automatic"]
                    detail = f"{parts[0]} → {parts[1]}" if action == "Upgrade" and len(parts) == 2 else parts[0]
                    changes.append((day, f"{sign}{pkg} {detail}"))

    if changes:
        lines.append(f"  ✓ {len(changes)} package(s) updated:")
        for day, text in changes[:20]:
            lines.append(f"    {short(day)}  {text}")
        if len(changes) > 20:
            lines.append(f"    … and {len(changes) - 20} more (see /var/log/apt/history.log)")
    else:
        lines.append("  ✓ No package updates this week")

    errors = [p for p in period_files(f"{BACKUPS}/system-update-*.log") if re.search(r"^E: ", read(p), re.M)]
    if errors:
        days = ", ".join(short(file_date(p)) for p in errors)
        problems.append(f"OS update with errors: {days}")
        lines.append(f"  ✗ apt reported an error: {days}")

    with open("/proc/uptime") as f:
        boot = NOW - dt.timedelta(seconds=float(f.read().split()[0]))
    if boot.date() >= SINCE:
        lines.append(f"  Reboot: rebooted on {boot:%d/%m %H:%M} UTC")
    else:
        lines.append(f"  Reboot: not needed (up since {boot:%d/%m/%Y})")
    if os.path.exists("/var/run/reboot-required"):
        problems.append("The operating system requires a reboot and has not rebooted yet")
        lines.append("  ✗ Requires a reboot and has not rebooted yet")
    return lines


def section_docker():
    lines = ["DOCKER CONTAINERS (Sundays 03:00)"]
    logs = period_files(f"{BACKUPS}/update-*.log")
    if not logs:
        problems.append("The Docker container update did not run this week")
        return lines + ["  ✗ Did not run this week"], None

    text = read(logs[-1])
    parts = re.split(r"--- Updating: (\S+) ---", text)
    for name, body in zip(parts[1::2], parts[2::2]):
        note = f" ({DOCKER_NOTES[name]})" if name in DOCKER_NOTES else ""
        if f"{name}: ERROR" in body:
            problems.append(f"Docker: update of {name} failed")
            lines.append(f"  ✗ {name}{note}: failed")
        elif re.search(r"Container \S+ (Recreated|Created)", body):
            lines.append(f"  ✓ {name}{note}: updated to a new version")
        else:
            lines.append(f"  ✓ {name}{note}: already on the latest version")

    pruned = re.search(r"Total reclaimed space: ([\d.]+)\s*([KMGT]?B)", text)
    if not pruned:
        return lines, None
    return lines, f"{float(pruned.group(1)):.1f} {pruned.group(2)}"


def site_versions(text):
    after = re.search(r"Versions (?:after|resulting)\n(.+(?:\n(?!==>).+)*)", text)
    if not after:
        return None
    block = after.group(1).strip()
    if block.startswith("PHP:"):  # ecobaires prints them one per line
        pairs = re.findall(r"^(PHP|WordPress):\s+(\S+)", block, re.M)
        return " · ".join(f"{k} {v}" for k, v in pairs)
    return block.splitlines()[0].strip()


def section_wordpress():
    lines = ["WORDPRESS SITES"]
    for site, pattern, freq, schedule in WP_SITES:
        expected = expected_daily_runs(*schedule, WP_SITE_START.get(site)) if schedule else 1
        logs = period_files(pattern)
        if not logs:
            problems.append(f"WordPress {site}: the update did not run this week")
            lines.append(f"  ✗ {site} ({freq}): did not run this week")
            continue

        texts = [(p, read(p)) for p in logs]
        failed = [p for p, t in texts if "[ERROR]" in t or "[OK]" not in t]
        changes = []
        for p, t in texts:
            day = short(file_date(p))
            for name, old, new in re.findall(r"^(\S+)\t(\S+)\t(\S+)\tUpdated$", t, re.M):
                changes.append(f"{name} {old} → {new} ({day})")
            if "WordPress updated successfully" in t:
                changes.append(f"WordPress core ({day})")
            if re.search(r"Container \S+ Recreated", t):
                changes.append(f"Docker PHP/MariaDB image patch ({day})")

        mark = "✗" if failed or len(logs) < expected else "✓"
        lines.append(f"  {mark} {site} ({freq}): {len(logs) - len(failed)} of {expected} run(s) OK")
        if failed:
            days = ", ".join(short(file_date(p)) for p in failed)
            problems.append(f"WordPress {site}: update failed ({days})")
            lines.append(f"      ✗ Failed: {days}")
        elif len(logs) < expected:
            problems.append(f"WordPress {site}: ran {len(logs)} of {expected} times")
        lines.extend(f"      Updated: {c}" for c in changes)
        if not changes:
            lines.append("      No changes: everything was up to date")
        versions = site_versions(texts[-1][1])
        if versions:
            lines.append(f"      Versions: {versions}")
    return lines


def section_disk(pruned):
    usage = shutil.disk_usage("/")
    pct = usage.used * 100 // usage.total
    lines = ["DISK", f"  {human(usage.used)} used of {human(usage.total)} ({pct}%)"]
    if pruned:
        lines.append(
            f"  Cleanup: {pruned} freed by deleting old Docker images "
            "left unused after updating the containers"
        )
    if pct >= 85:
        problems.append(f"Disk at {pct}%")
    return lines


def main():
    docker_lines, pruned = section_docker()
    sections = [
        section_full_backup(),
        section_daily_backup(),
        section_os(),
        docker_lines,
        section_wordpress(),
        section_disk(pruned),
    ]

    argentina = NOW - dt.timedelta(hours=3)
    header = [
        f"Server: ia2 ({socket.gethostname()})",
        f"Date: {WEEKDAYS[NOW.weekday()]} {NOW:%d/%m/%Y %H:%M} UTC ({argentina:%H:%M} Argentina)",
        f"Period: {short(SINCE)} to {short(TODAY)}",
        "",
    ]
    if problems:
        header.append(f"⚠️  {len(problems)} problem(s):")
        header.extend(f"  - {p}" for p in problems)
    else:
        header.append("✓ All OK")

    footer = [
        "Logs: ~/backups/ (update-*, system-update-*, karistiberman-update-*, "
        "ecobaires-update-*, vps-backup-cron.log, db/backup-*) and ~/daia/site/backups/ and ~/csha/backups/",
    ]
    body = "\n\n".join("\n".join(block) for block in [header, *sections, footer])
    status = "OK" if not problems else f"⚠️ {len(problems)} problem(s)"
    subject = f"[VPS] Weekly report {status} — {TODAY:%d/%m/%Y}"

    if "--dry-run" in sys.argv:
        print(f"Subject: {subject}\n\n{body}")
        return
    result = subprocess.run([f"{HOME}/bin/notify-email.sh", subject, body], capture_output=True, text=True)
    print(f"[{NOW:%F %T}] sent: {subject} -> {result.stdout.strip() or result.stderr.strip()}")


if __name__ == "__main__":
    main()
