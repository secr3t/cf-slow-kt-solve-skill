---
name: solve
description: Fix Cloudflare Free-zone hosts that are slow on KT lines because they enter in the US (LAX and others). A static site becomes DNS only; an API or file host gets a pages.dev entry (a Pages Function proxy) so KT enters in Seoul (ICN). Use after the doctor skill shows a Cloudflare host landing outside ICN on KT / Korea Telecom while a pages.dev IP lands in ICN. Automatic changes need a Cloudflare API token (CLOUDFLARE_API_TOKEN).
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
| Zone · DNS · Edit | Method 1: switch to DNS only |

Limit Zone Resources to the target zone. Pass the token only as a shell environment variable.

```bash
export CLOUDFLARE_API_TOKEN=...      # wrangler reads this name too
export CLOUDFLARE_ACCOUNT_ID=...     # optional
```

Caution: do not write the token value into files, commits or the conversation.
Caution: the `wrangler login` (OAuth) token has no DNS permission. Method 1 needs an API token.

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
| An API with many old clients that cannot change the address | Method 2 + (if needed) Method 3 |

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

Cost: zone rules (WAF, cache rules, redirect rules, Page Rules, zone analytics) no longer apply to this host.
Tell the user this cost and get approval before the change.

Caution: a host that is not a Pages custom domain (a Worker or an origin server) gives 522 when it is a DNS-only CNAME to pages.dev (the author tried it; it matches the 522 note in the Pages docs). Use Method 2 for such hosts.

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

## Method 3 (advanced, manual): old clients that cannot change the address

The Cloudflare edge picks the site by host name, not by IP. So if the old host name points to a pages.dev-range IP, old clients also enter in Seoul.
The author did not find a way to put this IP in a record inside the Cloudflare zone. So the author delegated that host's DNS to an external DNS.

1. Serve the old host with a Worker route (`api.example.com/*`). A Worker custom domain cannot share the name with other records, so use a route. The route needs a placeholder record (for example AAAA `100::`, proxied).
2. In an external DNS (a cloud DNS or similar), create a zone for that host name and set its A/AAAA to the values of `dig <entry>.pages.dev`.
3. Add 4 NS records for that host in the Cloudflare zone to delegate it to the external DNS.

Caution: while the delegation is in place, do not delete the placeholder record or the Worker route. This record answers again when you revert.
Risk: the IPs are pinned. If Cloudflare changes the pages.dev IPs, only the old host breaks. Compare with `dig` regularly.
Revert: delete the 4 NS records. The placeholder record answers again.
When all clients have moved to the new address, delete the delegation and the external DNS zone.
This method changes DNS delegation, so get the user's confirmation at each step.

## Methods that do not work (do not try)

| Method | Why |
|---|---|
| Pro / Business plan | Unofficial reports: Pro goes to LAX/SJC, Business to FUK/KIX, ICN only with Enterprise. Cloudflare does not guarantee entry points per plan |
| Argo, Tunnel, Smart Placement | Not measured. They change only the path behind the edge, so the entry point likely stays the same (estimate) |
| IPv6, deleting and re-adding the zone | AAAA records have the same tier. Re-adding gets the same ranges |
| Pages custom domain (proxy on) | Gets a Free-range IP again |
| workers.dev address, Workers custom domain | Same Free range |
| DNS-only CNAME to pages.dev for a Worker or origin host | 522 error (not a Pages custom domain) |

## Measured examples (KT fixed line, 2026-11)

| Target | Before | After |
|---|---|---|
| API cold request | LAX, 0.85–1.35 s | Entry at ICN, 0.05–0.18 s |
| Image and audio first byte | LAX, 0.46–0.69 s | Entry at ICN, 0.04–0.12 s |
| Web first byte (Method 1) | LAX, 1.2–2.0 s | ICN, 0.06–0.23 s |

## Report

Report the changed hosts, the method, the before and after measurements, how to revert, and the remaining limits in a table.
