---
name: solve
description: Fix Cloudflare Free-zone hosts that are slow on KT lines because they enter in the US (LAX and others). A static site becomes DNS only; an API or file host gets a pages.dev entry (a Pages Function proxy) so KT enters in Seoul (ICN). A host served by a Worker route can keep its address with an in-zone DNS-only record. Use after the doctor skill shows a Cloudflare host landing outside ICN on KT / Korea Telecom while a pages.dev IP lands in ICN. Automatic changes need a Cloudflare API token (CLOUDFLARE_API_TOKEN).
---

<!-- English translation of SKILL.md. Claude Code loads SKILL.md; to use this version, rename it to SKILL.md. -->

# Cloudflare latency on KT lines: fix (solve)

## Cause in short

A Free-zone host gets 104.21.x / 172.67.x IPs from DNS. In RIPE RIS, the BGP community of these ranges is `13335:20030`.
KT (AS4766) connects to these ranges only in the US. So each request took about 0.4–0.6 s more for files and about 0.8–1.2 s more for APIs (measured on a KT fixed line; it differs per host).
KT connects to the pages.dev range (172.66.x, `13335:20000`) in Seoul (ICN).
Cloudflare does not publish what the communities mean. The mapping above is observed.
The entry point is decided before any Worker code runs. So Worker code or zone settings cannot fix it.
There is one fix: change the IP that users connect to into the pages.dev range.

Before you start, measure the target hosts with the `doctor` skill. If the what-if result is not `ICN`, this skill will not fix it.

## 0. Cloudflare API token (needed for automatic changes)

This skill needs an API token to change Cloudflare settings itself.
Without a token, it only guides the user through the steps below in the dashboard.

Where to create it: Cloudflare dashboard → My Profile → API Tokens → Create Token → Custom token.

| Permission | Used for |
|---|---|
| Account · Cloudflare Pages · Edit | Method 2: create and deploy the entry project |
| Account · Account Settings · Read | Letting wrangler find the account ID (not needed if you set `CLOUDFLARE_ACCOUNT_ID`) |
| Zone · Zone · Read | Finding the host's zone and DNS records |
| Zone · DNS · Edit | Methods 1 and 3: change DNS records |
| Zone · Workers Routes · Edit | Method 3: create the Worker route (not needed if the route exists) |

Limit Zone Resources to the target zone. Pass the token only as a shell environment variable.

```bash
export CLOUDFLARE_API_TOKEN=...      # wrangler reads this name too
export CLOUDFLARE_ACCOUNT_ID=...     # optional
```

Caution: do not write the token value into files, commits or the conversation.
Caution: the `wrangler login` (OAuth) token has no DNS permission. Methods 1 and 3 need an API token.

Check the token (a working zone lookup is enough):

```bash
curl -s -H "Authorization: Bearer $CLOUDFLARE_API_TOKEN" \
  "https://api.cloudflare.com/client/v4/zones?name=example.com" | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d["success"],[z["id"] for z in d["result"]])'
```

## 1. Decide the host type

With a token, read the DNS record to decide.

```bash
ZONE_ID=$(curl -s -H "Authorization: Bearer $CLOUDFLARE_API_TOKEN" "https://api.cloudflare.com/client/v4/zones?name=example.com" | python3 -c 'import sys,json;print(json.load(sys.stdin)["result"][0]["id"])')
curl -s -H "Authorization: Bearer $CLOUDFLARE_API_TOKEN" \
  "https://api.cloudflare.com/client/v4/zones/$ZONE_ID/dns_records?name=www.example.com" | python3 -c 'import sys,json;[print(r["id"],r["type"],r["content"],"proxied="+str(r["proxied"])) for r in json.load(sys.stdin)["result"]]'
```

| Host | Method |
|---|---|
| A custom domain of a Pages project (CNAME → `<project>.pages.dev`, Active under the project's Custom domains) | Method 1: DNS only |
| An API (Worker route or custom domain, or a proxied origin server), an R2 custom domain, any other proxied host | Method 2: pages.dev entry |
| A host served by a Worker route, with many clients that cannot change the address (apex: A records only, per the report) | Method 3: in-zone DNS-only record + Worker route (undocumented behavior) |

## Method 1: DNS only (Pages custom domain)

Turn off the proxy (orange cloud) on the DNS record. Clients then connect to the IP of `<project>.pages.dev` (172.66.x).
A subdomain returns the CNAME as is; the apex returns IPs through CNAME flattening.
Pages issues its own certificate for the custom domain ([Pages custom domains docs](https://developers.cloudflare.com/pages/configuration/custom-domains/)).

Condition: the host must be added under the Pages project's Custom domains and be Active. A CNAME alone without adding it gives 522.

Check before the change. Get one 172.66.x IP with `dig +short <project>.pages.dev` and put it in:

```bash
curl -sI --resolve www.example.com:443:172.66.x.x https://www.example.com/ | head -1      # 200 (or the same status as now)
curl -s  --resolve www.example.com:443:172.66.x.x https://www.example.com/ | shasum       # compare with the current response
curl -s -o /dev/null -w '%{ssl_verify_result}\n' --resolve www.example.com:443:172.66.x.x https://www.example.com/   # 0 means the certificate is valid
```

Cost: zone rules (WAF, cache rules, redirect rules, Page Rules, zone analytics) no longer apply to this host. (A Worker route host is different. In the Method 3 PoC, one zone WAF rule still applied. This was not checked for Pages custom domains.)
Tell the user this cost and get approval before the change.

Caution: a host that is not a Pages custom domain and has no Worker route (for example, a host with only an origin server) does not work when you point it DNS only at pages.dev. A CNAME gives 522, and an A record gives "DNS points to prohibited IP" (error 1000) (author's PoC, 2026-12-02). For a host with a Worker route, see Method 3. For other hosts, use Method 2.

```bash
# RECORD_ID is the value you read in step 1
curl -s -X PATCH -H "Authorization: Bearer $CLOUDFLARE_API_TOKEN" -H "Content-Type: application/json" \
  "https://api.cloudflare.com/client/v4/zones/$ZONE_ID/dns_records/$RECORD_ID" --data '{"proxied":false}'
```

Check: the last line of `dig +short www.example.com` is 172.66.x. Run `doctor` again and see `colo=ICN`. See that `curl -sI http://www.example.com/` returns a 301 to https. DNS TTL can delay this by a few minutes.
Revert: send the same request with `{"proxied":true}`.

## Method 2: pages.dev entry (API and file hosts)

Create a new Pages project `<name>.pages.dev` as the entry. The entry passes each request to the original service.
Change the base address of the clients (app, web) to this entry. Keep the old host as it is.

### 2-1. Prepare the files

Copy the skill's template into the project's `edge/` folder. Then edit `edge/wrangler.toml`.

```bash
cp -R "${CLAUDE_SKILL_DIR}/templates/edge" edge
```

- `name`: the entry name. The address becomes `https://<name>.pages.dev`.
- If the API is a Worker in the same Cloudflare account, use mode A (`[[services]]`). The user IP passes through as is.
- Otherwise use mode B (`ORIGIN`). The origin server sees every request as coming from a Cloudflare IP.
- In mode B, put admin paths that are protected by IP into `DENY_PREFIXES`. The template normalizes case, repeated slashes and percent-encoding before it compares. It still does not replace authentication on the origin server.

### 2-2. Create and deploy the project

Caution: do not drop `--force`. Without `--force`, wrangler 4.x (checked in 4.169.1) creates the new project as a Worker. It then gets the workers.dev range, and KT goes to the US again. `--force` is a hidden option that the help does not show, and it can change between versions. Creating the project in the dashboard was not checked. Whichever way you create it, do the checks below.

```bash
npx -y wrangler@4 pages project create example-edge --production-branch main --force
npx -y wrangler@4 pages project list | grep example-edge     # must be in the Pages project list
```

Deploy from a temporary copy outside the repository. The repository's Node setup (Yarn PnP and others) can break the wrangler bundler, or wrangler can write Workers config into the repository.

```bash
E=$(mktemp -d) && cp -R edge/. "$E" && (cd "$E" && npx -y wrangler@4 pages deploy site --project-name example-edge --branch main --commit-dirty=true); rm -rf "$E"
```

Right after the first deploy, you can get 522 for 1–2 minutes. Wait, then check.

```bash
dig +short example-edge.pages.dev                       # must be 172.66.x
curl -s https://example-edge.pages.dev/__edge          # {"colo":"ICN",...} (from a KT line)
curl -s -o /dev/null -w '%{http_code}\n' https://example-edge.pages.dev/<original API path>
```

Then measure `example-edge.pages.dev` with `doctor`. Compare its first byte with the old host.

### 2-3. Change the client address

- App: change the API base address setting (`API_BASE` and similar) to the entry address. If you have OTA or remote config, ship it that way.
- Web: change the build variable and deploy. The origin's CORS allow list is based on the page origin, so it usually needs no change.
- Ship an address change to production clients only after the user approves.

### 2-4. Limits to tell the user

- The pages.dev host gets no zone rules (WAF, Rate limiting). Keep the needed checks in the original service.
- In mode B, the origin's per-IP limits become one shared limit for all users.
- Cookies bound to the old domain (`Domain=api.example.com`) are not used on the entry address. Check web apps that use cookie auth.
- A redirect `Location` from the origin keeps the old host name.
- With `wrangler.toml`, vars and bindings cannot be edited in the dashboard. The file is the source of truth.
- If you add a custom domain to the Pages project with the proxy on, it gets a Free-range IP again. If you need a branded address, add the custom domain and then apply Method 1 (DNS only).
- For carriers not measured (SKT, LG U+, KT mobile), open `/__edge` on a phone to check.

## Method 3 (advanced): keep the address (in-zone DNS-only record + Worker route)

The Cloudflare edge picks the zone and the Worker route by host name, not by IP. So if the host name points to a pages.dev-range IP, clients enter in Seoul without changing their address.
This method comes from a report in [issue #1](https://github.com/secr3t/cf-slow-kt-solve-skill/issues/1) (2026-12-01). The author reproduced it on 2026-12-02 (KT fixed line, a subdomain of a Free zone, IPv4).

Caution: the Cloudflare [Workers routes docs](https://developers.cloudflare.com/workers/configuration/routing/routes/) require a proxied record for a route host. This method relies on undocumented behavior. Cloudflare can stop it without notice.
Caution: if it stops, or if the Worker route or the target Pages project is deleted, every request to the host fails (522, error 1000). This is an outage, not a slowdown. Before the change, set an uptime alert, and if you can, try it on a new name first.
Caution: this changes production DNS. Get the user's approval at each step.

Condition: a Worker route must answer every request to the host. The route pattern must cover the whole host (`api.example.com/*`). In the author's PoC, without a route a CNAME gave 522 and an A record gave error 1000. The edge appears to use this record as the origin (estimate).

1. Serve the host with a Worker route. The reporter says a name with a Workers custom domain cannot have A/AAAA records, and NS delegation fails with error 81062. If it is a custom domain, change it to a route first. This change is also a production change, and the author did not test it. Removing the custom domain removes its DNS record, so the host is down until the route and a placeholder record (AAAA `100::`, proxied) exist.
2. If the Worker passes requests to an origin server (`fetch(request)`, `passThroughOnException()` and similar), before step 5 create the origin under another name (for example `origin.example.com`) and deploy the Worker so that it calls that name. In the author's PoC, `fetch(request)` to the same host returned the Worker's own response, not the origin's (the request appears to go back to the edge and run the Worker again).
3. Before the change, save every record of this name to a file outside the repository. You need it to revert.

```bash
curl -s -H "Authorization: Bearer $CLOUDFLARE_API_TOKEN" \
  "https://api.cloudflare.com/client/v4/zones/$ZONE_ID/dns_records?name=api.example.com" > dns-backup.json
```

4. Before the change, run the three `curl --resolve` lines from Method 1 against a real API path of this host. Check the status code, the response and `ssl_verify_result=0`. If you use AAAA or a CNAME, also check from an IPv6 line with `curl -6 --resolve "api.example.com:443:[<dig AAAA value>]"`. If you cannot check IPv6, use A records only.
5. Replace every record of this name (A, AAAA, CNAME) with DNS-only (`"proxied":false`) records. A CNAME cannot share its name with other records. Choose one:
   - CNAME → `<project>.pages.dev` of your own Pages project (recommended for a subdomain). It does not pin IPs, so it should follow pages.dev IP changes (an IP change was not tested). Do not use it for an apex.
   - A/AAAA → the values of `dig <project>.pages.dev`. This pins the IPs. The reporter confirmed the apex only with A/AAAA.

Caution: between the deletes and the create, this name has no record. Run the block below in one go, and revert at once if it fails.

```bash
# Delete every record in dns-backup.json, then create a DNS-only CNAME
for id in $(python3 -c 'import json;[print(r["id"]) for r in json.load(open("dns-backup.json"))["result"]]'); do
  curl -sf -o /dev/null -X DELETE -H "Authorization: Bearer $CLOUDFLARE_API_TOKEN" \
    "https://api.cloudflare.com/client/v4/zones/$ZONE_ID/dns_records/$id" || echo "DELETE failed: $id"
done
curl -sf -X POST -H "Authorization: Bearer $CLOUDFLARE_API_TOKEN" -H "Content-Type: application/json" \
  "https://api.cloudflare.com/client/v4/zones/$ZONE_ID/dns_records" \
  --data '{"type":"CNAME","name":"api.example.com","content":"example-edge.pages.dev","proxied":false,"ttl":60}' \
  || echo "POST failed: re-create the records in dns-backup.json now"
```

Check: the last line of `dig +short api.example.com` matches `dig +short <project>.pages.dev` (172.66.x as of 2026-12). Run `doctor` again and see `colo=ICN`. Check the response and status code of a real API path.
Revert: delete the DNS-only record, and re-create the records in `dns-backup.json` (type, name, content, proxied, ttl).

Author's PoC result (2026-12-02, KT fixed line, subdomain of a Free zone, IPv4):

| Record (Worker route present) | Entry | First byte |
|---|---|---|
| AAAA `100::`, proxied | LAX | 0.44–0.47 s |
| DNS-only A → pages.dev IP | ICN | 0.02–0.07 s |
| DNS-only CNAME → `<project>.pages.dev` | ICN (10/10) | 0.06–0.29 s (includes the DoH lookup; 6 of 10 under 0.09 s) |

- One zone WAF custom rule on the host name applied the same way on both paths (Free IP and pages.dev IP). Other zone rules (Always Use HTTPS, cache, redirect, rate limiting) were not tested.
- The certificate was Universal SSL (`*.example.com`) and passed verification.
- A short POST body reached the Worker unchanged. The `cf-connecting-ip` header was present (its value was not checked).

Not checked:
- Apex: the reporter confirmed it with A/AAAA. The author did not test it.
- IPv6 (the AAAA path) and long-term stability.
- SKT, LG U+, KT mobile: the reporter saw ICN from SK Broadband and LG U+ with Globalping. The author did not measure them. `doctor` shows how to check with a phone.
- Subdomains two or more levels deep (`a.b.example.com`): Universal SSL usually covers one level only (general rule, not tested).

If you choose A/AAAA, the IPs are pinned. If Cloudflare changes the pages.dev IPs, only this host breaks. Compare with `dig` regularly.
Reported: a DoH lookup of `*.pages.dev` from inside a Worker sometimes returns internal addresses such as `188.114.96.x` or `2a06:98c1:…`. If you build the monitor as a Worker, filter these values out.

### Alternative: external DNS delegation (the author's first method)

Use it only when you cannot use an in-zone record. It does not work for an apex.

1. Serve the old host with a Worker route, and keep a placeholder record (for example AAAA `100::`, proxied).
2. In an external DNS (a cloud DNS or similar), create a zone for that host name and set its A/AAAA to the values of `dig <entry>.pages.dev`.
3. Add 4 NS records for that host in the Cloudflare zone to delegate it to the external DNS.

Caution: while the delegation is in place, do not delete the placeholder record or the Worker route. This record answers again when you revert.
Risk: the IPs are pinned. This is the same risk as A/AAAA above.
Revert: delete the 4 NS records. The placeholder record answers again.

## Methods that do not work (do not try)

| Method | Why |
|---|---|
| Pro / Business plan | Unofficial reports: Pro goes to LAX/SJC, Business to FUK/KIX, ICN only with Enterprise. Cloudflare does not guarantee entry points per plan |
| Argo, Tunnel, Smart Placement | Not measured. They change only the path behind the edge, so the entry point likely stays the same (estimate) |
| IPv6, deleting and re-adding the zone | AAAA records have the same tier. Re-adding gets the same ranges |
| Pages custom domain (proxy on) | Gets a Free-range IP again |
| workers.dev address, Workers custom domain | Same Free range |
| Pointing a host without a Worker route DNS only at pages.dev | CNAME gives 522, A gives error 1000 (estimate: the edge uses that record as the origin). For a Pages custom domain, use Method 1 |

## Measured examples (KT fixed line, 2026-11)

| Target | Before | After |
|---|---|---|
| API cold request | LAX, 0.85–1.35 s | Entry at ICN, 0.05–0.18 s |
| Image and audio first byte | LAX, 0.46–0.69 s | Entry at ICN, 0.04–0.12 s |
| Web first byte (Method 1) | LAX, 1.2–2.0 s | ICN, 0.06–0.23 s |
| Worker route host (Method 3, 2026-12 PoC) | LAX, 0.44–0.47 s | ICN, 0.02–0.07 s |

## Report

Report the changed hosts, the method, the before and after measurements, how to revert, and the remaining limits in a table.
