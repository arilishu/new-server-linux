#!/usr/bin/env python3
"""Security headers table for a list of URLs.

Usage: headers-check.py https://a.com/ https://b.com/login ...
OK = present; -- = missing. Server and X-Powered-By show the value ('-' is better).
HSTS with max-age=0 counts as missing: Cloudflare sends it when the zone has HSTS
"configured" at 0, and it overrides nginx's.
"""
import subprocess, sys

COLS = [("HSTS", "strict-transport-security"), ("CSP", "content-security-policy"),
        ("XFO", "x-frame-options"), ("XCTO", "x-content-type-options"),
        ("Ref", "referrer-policy"), ("Perm", "permissions-policy"),
        ("Server", "server"), ("XPB", "x-powered-by")]

def headers(url):
    raw = subprocess.run(["curl", "-s", "-m", "20", "-o", "/dev/null", "-D", "-", url],
                         capture_output=True).stdout.decode("latin-1")
    # Last response (a 103 Early Hints may come before it).
    block = [b for b in raw.replace("\r\n", "\n").split("\n\n") if b.strip()][-1:] or [""]
    lines = block[0].split("\n")
    status = lines[0].split(" ")[1] if " " in lines[0] else "?"
    h = {}
    for l in lines[1:]:
        if ":" in l:
            k, v = l.split(":", 1)
            h.setdefault(k.strip().lower(), v.strip())
    return status, h

print(f"{'URL':50}" + " ".join(f"{c:8}" for c, _ in COLS))
for url in sys.argv[1:]:
    status, h = headers(url)
    cells = []
    for name, key in COLS:
        v = h.get(key)
        if key in ("server", "x-powered-by"):
            cells.append((v or "-")[:8])
        elif key == "strict-transport-security" and v and "max-age=0" in v:
            cells.append("max0")
        elif key == "x-frame-options" and not v and "frame-ancestors" in h.get("content-security-policy", ""):
            cells.append("csp")
        else:
            cells.append("OK" if v else "--")
    print(f"{(status + ' ' + url)[:50]:50}" + " ".join(f"{c:8}" for c in cells))
