---
name: doctor
description: "Diagnose on your own whether a service behind Cloudflare is slow on KT lines (fixed and mobile). Measures the entry point (colo, e.g. LAX/ICN) and first-byte time per host, and measures in advance what happens with a pages.dev-range IP. Use when a site, API or app behind Cloudflare is slow only on KT / Korea Telecom / olleh, when Cloudflare traffic from Korea lands in LAX/SJC/DFW instead of ICN (Seoul), or before running the solve skill. No Cloudflare API token needed."
---

<!-- English translation of SKILL.md. Claude Code loads SKILL.md; to use this version, rename it to SKILL.md. -->

# Cloudflare latency on KT lines: diagnosis (doctor)

## What it checks

Cloudflare announces its IP ranges with BGP communities. Cloudflare does not publish what they mean.
In RIPE RIS, the ranges that Free zones get (104.21.x, most of 172.67.x) carry `13335:20030`.
KT (AS4766) does not take this tier in Seoul. So KT users enter a US edge (LAX and others).
The range that pages.dev gets (172.66.x) carries `13335:20000`. KT takes this range in Seoul (ICN).
The Cloudflare edge picks the site by host name, not by IP.
So when you send the same host to a pages.dev-range IP, you can measure the speed after the fix in advance.

This skill only reads. It does not change Cloudflare settings. It does not use an API token.

## 1. Set up a KT measurement

Use one of these:

| Network to measure | How |
|---|---|
| KT fixed line | Run the script on a computer connected to KT internet |
| KT mobile (with a computer) | Turn off Wi-Fi on a KT phone and turn on its personal hotspot. Connect the computer to the hotspot and run the script |
| KT mobile (phone only) | Follow "Check with a phone only" below |

Caution: a VPN, iCloud Private Relay, a company proxy or a security app's tunnel changes the route. Turn them off before you measure.

## 2. Collect the hosts to measure

If the user gave no hosts, find them in the project:

- The API address of the app or web: search `.env*`, `wrangler.toml` and app config files for `API_BASE`, `BASE_URL` and `https://`.
- The address that serves images, audio or update files (an R2 custom domain, a CDN host).
- The web site address.

A host that is not behind Cloudflare shows `-` in the table. A host that already enters Seoul shows `ICN`. Neither needs a fix.

## 3. Run the script

```bash
bash "${CLAUDE_SKILL_DIR}/scripts/kt-doctor.sh" api.example.com assets.example.com www.example.com
```

The script requests `https://<host>/cdn-cgi/trace` 3 times per host.
It sends the same request again with `curl --resolve <host>:443:<pages.dev IP>` (the what-if test).
It reads the community of each host IP from RIPE RIS.
The output language is Korean for a `ko` locale and English for any other language. With no locale, it is Korean when the connection is from KR. Set `KT_DOCTOR_LANG=ko|en` to choose. When you report, use the user's language.

Example output (KT fixed line, measured 2026-11):

```
Line: AS4766 KIXS-AS-KR-KR - Korea Telecom
What-if IP: 172.66.44.226 (community 20000)

host                           dns_ip          community colo  ttfb_s      | whatif ttfb_s
api.example.com                104.21.x.x      20030     LAX   0.44~0.45   | ICN    0.03~0.07

Verdict: api.example.com enters LAX now. With a pages.dev-range IP it enters Seoul (ICN). The solve skill can fix it.
```

## 4. Read the result

| Result | Meaning | Next step |
|---|---|---|
| The first line is not AS4766 | Not a KT line | Go back to step 1 |
| colo=ICN | Already enters Seoul | Look for another cause (origin server, DB round trips) |
| colo=LAX/SJC/DFW etc., what-if=ICN | The KT detour is the cause | Use the `solve` skill |
| colo abroad, what-if also abroad | The pages.dev range also goes abroad | Check again with traceroute |
| what-if `-` | Could not get a pages.dev IP | Run again with `PAGES_IP=<172.66.x from dig>` |
| colo `-` | Not a Cloudflare host, or the measurement failed | Check the host name and the network |

The first-byte time is for one connection (TCP + TLS + one request).
If the app sends several requests one after another, the delay adds up for each one.
Example: if a login needs 5 requests in sequence, it takes about 2 seconds more through LAX.

## Check with a phone only

1. Turn off Wi-Fi on the KT phone.
2. Open `https://<host>/cdn-cgi/trace` in the phone browser.
3. Read the `colo=` line. If it is not `ICN`, the host enters abroad.
4. To compare, open any pages.dev address (for example `https://example.pages.dev/cdn-cgi/trace`). It should show `ICN`.

After `solve` creates a pages.dev entry, `https://<entry>.pages.dev/__edge` returns `{"colo":"ICN",...}`.
Open this address on a phone to check each carrier.

## Deeper checks (optional)

- Community: find `13335:200xx` in `https://stat.ripe.net/data/looking-glass/data.json?resource=<IP>`. Observed values: 20030 goes to the US from KT, 20020 to Japan/Hong Kong (about 150 ms), 20000 to Seoul.
- Route: `traceroute -n <IP>`. If the Cloudflare hop after the KT backbone is about 7 ms, it is Seoul; about 150 ms is Japan/Hong Kong; about 190 ms is the US.

## Report

Report the result in one table with host, colo, first byte and the what-if result.
Write "not measured" for networks you did not measure (KT mobile, SKT, LG U+).
