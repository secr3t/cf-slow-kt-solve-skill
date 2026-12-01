# cf-slow-kt-solve-skill

[한국어](README.md) | **English**

Claude Code skills that diagnose and fix Cloudflare-hosted services that are slow only for Korea Telecom (KT, AS4766) users.

## Why I made this

More and more people build products as solo developers, and many of them use Cloudflare's Free plan.
So many people run into the same problem: "it is slow only on KT". But the cause and the fix are hard to find.
I hit this problem myself and solved it, so I packaged the process as Claude Code skills and published them.

## The problem

| Line | Entry point for a Free-zone host | First byte of one request |
|---|---|---|
| KT fixed line | Los Angeles (LAX) | about 0.45 s |
| KT fixed line, same host forced to a pages.dev IP | Seoul (ICN) | about 0.04 s |
| Data-center VM on the LG U+ network | Seoul (ICN) | RTT about 4 ms |

Free-zone hosts were not measured on KT mobile or SKT. On KT mobile, the pages.dev entry was confirmed to land in ICN.

Cloudflare announces its IP ranges with BGP communities. In RIPE RIS, the ranges that Free zones get (104.21.x / 172.67.x) carry `13335:20030`.
KT does not connect to these ranges in Seoul, so requests from KT users go through the US and back.
The range that pages.dev gets (172.66.x, `13335:20000`) is connected in Seoul, also for KT.
Cloudflare does not publish what these communities mean. The mapping above is observed, not documented.
The Cloudflare edge picks the site by host name, so changing only the IP that clients connect to (to a pages.dev-range IP) fixes it.

In the author's checks and in unofficial reports, the Pro and Business plans, IPv6, and re-adding the zone do not fix it. See [solve/SKILL.en.md](skills/solve/SKILL.en.md) for details.

## Skills

| Skill | What it does | Cloudflare API token |
|---|---|---|
| `doctor` | Diagnose on your own with a KT device (fixed line, phone hotspot, or phone browser). Measures the colo and first-byte time per host, and measures in advance what happens with a pages.dev IP | Not needed |
| `solve` | Fixes each host by its type: a Pages custom domain becomes DNS only; an API or file host gets a pages.dev entry (a Pages Function proxy). A host served by a Worker route can also keep its address with an in-zone DNS-only record (undocumented Cloudflare behavior; it can stop without notice) | Needed for automatic changes |

Claude Code loads `SKILL.md`, which is in Korean. Claude reads it and answers you in your language.
English translations are in [doctor/SKILL.en.md](skills/doctor/SKILL.en.md) and [solve/SKILL.en.md](skills/solve/SKILL.en.md).

## Install

Install as a Claude Code plugin:

```
/plugin marketplace add secr3t/cf-slow-kt-solve-skill
/plugin install cf-kt@cf-slow-kt-solve-skill
```

Or copy the skill folders:

```bash
git clone https://github.com/secr3t/cf-slow-kt-solve-skill
cp -R cf-slow-kt-solve-skill/skills/doctor ~/.claude/skills/doctor
cp -R cf-slow-kt-solve-skill/skills/solve ~/.claude/skills/solve
```

To load the English skill files instead, replace `SKILL.md` after copying:

```bash
mv ~/.claude/skills/doctor/SKILL.en.md ~/.claude/skills/doctor/SKILL.md
mv ~/.claude/skills/solve/SKILL.en.md ~/.claude/skills/solve/SKILL.md
```

A manual install is called as `/doctor` and `/solve`. If you already have skills with these names, use the plugin install.

## Usage

```
/cf-kt:doctor api.example.com assets.example.com
/cf-kt:solve api.example.com
```

A request such as "my app is slow only on KT" also selects the skill.

You can also run the script directly:

```bash
bash skills/doctor/scripts/kt-doctor.sh api.example.com www.example.com
```

```
Line: AS4766 KIXS-AS-KR-KR - Korea Telecom
What-if IP: 172.66.44.226 (community 20000)

host                           dns_ip          community colo  ttfb_s      | whatif ttfb_s
api.example.com                104.21.x.x      20030     LAX   0.44~0.45   | ICN    0.03~0.07

Verdict: api.example.com enters LAX now. With a pages.dev-range IP it enters Seoul (ICN). The solve skill can fix it.
```

`whatif` is the result when the same host is reached through a pages.dev-range IP.

The output language follows your locale: Korean for a `ko` locale, English for any other language. With no locale set, it is Korean when you connect from Korea. Set `KT_DOCTOR_LANG=ko` or `KT_DOCTOR_LANG=en` to choose.

## Cloudflare API token

`solve` needs the `CLOUDFLARE_API_TOKEN` environment variable to change settings itself. Without a token, it only guides you through the dashboard steps.

| Permission | Used for |
|---|---|
| Account · Cloudflare Pages · Edit | Creating and deploying the pages.dev entry |
| Account · Account Settings · Read | Letting wrangler find the account (not needed if you set `CLOUDFLARE_ACCOUNT_ID`) |
| Zone · Zone · Read | Finding the zone and DNS records |
| Zone · DNS · Edit | Switching a record to DNS only, replacing the record in Method 3 |
| Zone · Workers Routes · Edit | Creating the Worker route in Method 3 (not needed if it exists) |

The OAuth token from `wrangler login` has no DNS permission.

## External requests

The `doctor` script sends requests to:

- `1.1.1.1/cdn-cgi/trace`: to get your public IP
- `stat.ripe.net`: to get the ASN (carrier) of your IP and the communities of the host IPs. Your public IP is sent to RIPE.
- `/cdn-cgi/trace` on each host you give it

## Evidence

- Measured directly on a KT fixed line in November 2026. The LG U+ value comes from a data-center VM on the LG U+ network, not a home line.
- The communities were observed in RIPE RIS (`stat.ripe.net/data/looking-glass`). Cloudflare has no official explanation of them.
- Method 3 (in-zone DNS-only record + Worker route) comes from a report in [issue #1](https://github.com/secr3t/cf-slow-kt-solve-skill/issues/1). The author reproduced it on a KT fixed line on 2026-12-02.
- The Cloudflare blog post [Bandwidth Costs Around the World](https://blog.cloudflare.com/bandwidth-costs-around-the-world/) (2016) names Korea Telecom as one of six expensive networks and says Free customers were moved off them. It does not describe today's community structure, so read it as background only.

## License

MIT

## Development

```bash
node tests/worker-deny.test.mjs   # checks path normalization in the entry template's deny list
```
