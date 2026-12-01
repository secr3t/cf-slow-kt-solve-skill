---
name: solve
description: KT 회선에서 Cloudflare Free 존 호스트가 미국(LAX 등)으로 들어가 느린 문제를 고친다. 정적 사이트는 DNS only로 바꾸고, API·파일 호스트는 pages.dev 입구(Pages Function 프록시)를 만들어 KT가 서울(ICN)에서 들어오게 한다. Worker 라우트로 서비스하는 호스트는 존 안 DNS only 레코드로 주소를 그대로 두고 고칠 수 있다. Use after the doctor skill shows a Cloudflare host landing outside ICN on KT / Korea Telecom while a pages.dev IP lands in ICN. 자동 진행에는 Cloudflare API 토큰(CLOUDFLARE_API_TOKEN)이 필요하다.
---

# KT 회선 Cloudflare 지연 해결 (solve)

## 원인 요약

Free 존 호스트는 DNS에서 104.21.x / 172.67.x IP를 받습니다. RIPE RIS에서 보면 이 대역의 BGP community는 `13335:20030`입니다.
KT(AS4766)는 이 대역에 미국에서만 연결됩니다. 그래서 요청 1번마다 파일은 약 0.4~0.6초, API는 약 0.8~1.2초가 더 걸렸습니다(KT 유선 실측, 호스트마다 다름).
pages.dev 대역(172.66.x, `13335:20000`)은 KT도 서울(ICN)에서 연결됩니다.
community의 뜻은 Cloudflare가 공개하지 않았습니다. 위 대응은 관찰값입니다.
진입 지점은 Worker 코드가 실행되기 전에 정해집니다. 그래서 Worker 코드나 존 설정으로는 고칠 수 없습니다.
해결은 하나입니다. 사용자가 접속하는 IP를 pages.dev 대역으로 바꿉니다.

시작 전에 `doctor` skill로 대상 호스트를 잽니다. 가정 측정이 `ICN`이 아니면 이 skill로 고쳐지지 않습니다.

## 0. Cloudflare API 토큰 (자동 진행에 필요)

이 skill이 Cloudflare 설정을 직접 바꾸려면 API 토큰이 있어야 합니다.
토큰이 없으면 아래 절차를 대시보드에서 손으로 하도록 안내만 합니다.

만드는 곳: Cloudflare 대시보드 → My Profile → API Tokens → Create Token → Custom token.

| 권한 | 쓰는 곳 |
|---|---|
| Account · Cloudflare Pages · Edit | 방법 2: 입구 프로젝트 만들기와 배포 |
| Account · Account Settings · Read | wrangler가 계정 ID를 찾을 때 (`CLOUDFLARE_ACCOUNT_ID`를 주면 없어도 된다) |
| Zone · Zone · Read | 호스트의 존과 DNS 레코드 찾기 |
| Zone · DNS · Edit | 방법 1·3: DNS 레코드 바꾸기 |
| Zone · Workers Routes · Edit | 방법 3: Worker 라우트 만들기 (라우트가 이미 있으면 없어도 된다) |

Zone Resources는 대상 존 하나로 좁힙니다. 토큰은 셸 환경 변수로만 넘깁니다.

```bash
export CLOUDFLARE_API_TOKEN=...      # wrangler도 이 이름을 읽는다
export CLOUDFLARE_ACCOUNT_ID=...     # 선택
```

주의: 토큰 값을 파일, 커밋, 대화에 쓰지 마십시오.
주의: `wrangler login`(OAuth) 토큰에는 DNS 권한이 없습니다. 방법 1과 방법 3에는 API 토큰이 필요합니다.

토큰 확인 (존 조회가 되면 충분합니다):

```bash
curl -s -H "Authorization: Bearer $CLOUDFLARE_API_TOKEN" \
  "https://api.cloudflare.com/client/v4/zones?name=example.com" | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d["success"],[z["id"] for z in d["result"]])'
```

## 1. 호스트의 종류를 정한다

토큰이 있으면 DNS 레코드를 읽어 판단합니다.

```bash
ZONE_ID=$(curl -s -H "Authorization: Bearer $CLOUDFLARE_API_TOKEN" "https://api.cloudflare.com/client/v4/zones?name=example.com" | python3 -c 'import sys,json;print(json.load(sys.stdin)["result"][0]["id"])')
curl -s -H "Authorization: Bearer $CLOUDFLARE_API_TOKEN" \
  "https://api.cloudflare.com/client/v4/zones/$ZONE_ID/dns_records?name=www.example.com" | python3 -c 'import sys,json;[print(r["id"],r["type"],r["content"],"proxied="+str(r["proxied"])) for r in json.load(sys.stdin)["result"]]'
```

| 호스트 | 방법 |
|---|---|
| Pages 프로젝트의 사용자 도메인 (CNAME → `<project>.pages.dev`, Pages의 Custom domains에 Active) | 방법 1: DNS only |
| API (Worker 라우트·사용자 도메인, 또는 원 서버 프록시), R2 사용자 도메인, 그 밖의 프록시 호스트 | 방법 2: pages.dev 입구 |
| Worker 라우트로 서비스하고, 주소를 바꿀 수 없는 클라이언트가 많은 호스트 (apex는 A 레코드만, 제보 기준) | 방법 3: 존 안 DNS only 레코드 + Worker 라우트 (문서에 없는 동작) |

## 방법 1: DNS only (Pages 사용자 도메인)

DNS 레코드의 프록시(주황 구름)를 끕니다. 그러면 클라이언트는 `<project>.pages.dev`의 IP(172.66.x)로 접속합니다.
하위 도메인은 CNAME 응답이 그대로 나가고, apex는 CNAME 평탄화로 IP가 나갑니다.
인증서는 Pages가 사용자 도메인에 따로 발급합니다([Pages 사용자 도메인 문서](https://developers.cloudflare.com/pages/configuration/custom-domains/)).

조건: 그 호스트가 Pages 프로젝트의 Custom domains에 추가되어 Active여야 합니다. 추가하지 않고 CNAME만 두면 522가 납니다.

바꾸기 전에 점검합니다. `dig +short <project>.pages.dev`로 172.66.x IP 하나를 얻어 넣습니다.

```bash
curl -sI --resolve www.example.com:443:172.66.x.x https://www.example.com/ | head -1      # 200 (또는 기존과 같은 상태)
curl -s  --resolve www.example.com:443:172.66.x.x https://www.example.com/ | shasum       # 지금 응답과 같은지 비교
curl -s -o /dev/null -w '%{ssl_verify_result}\n' --resolve www.example.com:443:172.66.x.x https://www.example.com/   # 0이면 인증서 정상
```

대가: 존 규칙(WAF, 캐시 규칙, 리다이렉트 규칙, Page Rules, 존 분석)이 이 호스트에 더는 걸리지 않습니다. (Worker 라우트 호스트는 다릅니다. 방법 3의 PoC에서는 존 WAF 규칙 1개가 그대로 걸렸습니다. Pages 사용자 도메인에서는 확인하지 않았습니다.)
이 대가를 사용자에게 알리고 승인을 받은 뒤에 바꿉니다.

주의: Pages 사용자 도메인이 아니고 Worker 라우트도 없는 호스트(원 서버만 있는 호스트 등)를 DNS only로 pages.dev에 연결하면 동작하지 않습니다. CNAME이면 522, A 레코드면 "DNS points to prohibited IP"(오류 1000)가 납니다(작성자 PoC, 2026-12-02). Worker 라우트가 있는 호스트는 방법 3을 봅니다. 그 밖의 호스트는 방법 2를 씁니다.

```bash
# RECORD_ID는 1단계에서 읽은 값
curl -s -X PATCH -H "Authorization: Bearer $CLOUDFLARE_API_TOKEN" -H "Content-Type: application/json" \
  "https://api.cloudflare.com/client/v4/zones/$ZONE_ID/dns_records/$RECORD_ID" --data '{"proxied":false}'
```

확인: `dig +short www.example.com`의 마지막 줄이 172.66.x다. `doctor`를 다시 실행해 `colo=ICN`을 본다. `curl -sI http://www.example.com/`이 https로 301을 돌려주는지 본다. DNS TTL 때문에 몇 분 걸릴 수 있습니다.
되돌리기: 같은 요청을 `{"proxied":true}`로 보낸다.

## 방법 2: pages.dev 입구 (API·파일 호스트)

새 Pages 프로젝트 `<name>.pages.dev`를 입구로 만듭니다. 입구는 받은 요청을 원래 서비스로 넘깁니다.
클라이언트(앱, 웹)의 기본 주소를 이 입구로 바꿉니다. 옛 호스트는 그대로 둡니다.

### 2-1. 파일을 준비한다

이 skill의 템플릿을 프로젝트의 `edge/` 폴더로 복사합니다. 그다음 `edge/wrangler.toml`을 고칩니다.

```bash
cp -R "${CLAUDE_SKILL_DIR}/templates/edge" edge
```

- `name`: 입구 이름. 주소는 `https://<name>.pages.dev`가 됩니다.
- 같은 Cloudflare 계정의 Worker가 API이면 방식 A(`[[services]]`)를 씁니다. 사용자 IP가 그대로 전달됩니다.
- 그 밖에는 방식 B(`ORIGIN`)를 씁니다. 원 서버는 모든 요청을 Cloudflare IP에서 온 것으로 봅니다.
- 방식 B에서 IP로 막는 관리자 경로가 있으면 `DENY_PREFIXES`에 넣습니다. 템플릿은 대소문자, 연속 슬래시, 퍼센트 인코딩을 정규화한 뒤 비교합니다. 그래도 원 서버의 인증을 대신하지 않습니다.

### 2-2. 프로젝트를 만들고 배포한다

주의: `--force`를 빼지 마십시오. wrangler 4.x(4.169.1에서 확인)는 `--force`가 없으면 새 프로젝트를 Workers로 만듭니다. 그러면 workers.dev 대역을 받아 KT가 다시 미국으로 갑니다. `--force`는 도움말에 나오지 않는 숨은 옵션이고 버전에 따라 바뀔 수 있습니다. 대시보드에서 만드는 경우는 확인하지 못했습니다. 어느 방법으로 만들든 아래 확인을 반드시 합니다.

```bash
npx -y wrangler@4 pages project create example-edge --production-branch main --force
npx -y wrangler@4 pages project list | grep example-edge     # Pages 프로젝트 목록에 있어야 한다
```

배포는 저장소 밖의 임시 복사본에서 합니다. 저장소의 Node 설정(Yarn PnP 등)이 wrangler 번들러를 깨거나, wrangler가 저장소에 Workers 설정을 만들 수 있기 때문입니다.

```bash
E=$(mktemp -d) && cp -R edge/. "$E" && (cd "$E" && npx -y wrangler@4 pages deploy site --project-name example-edge --branch main --commit-dirty=true); rm -rf "$E"
```

첫 배포 직후 1~2분은 522가 날 수 있습니다. 기다린 뒤 확인합니다.

```bash
dig +short example-edge.pages.dev                       # 172.66.x 여야 한다
curl -s https://example-edge.pages.dev/__edge          # {"colo":"ICN",...} (KT 회선에서)
curl -s -o /dev/null -w '%{http_code}\n' https://example-edge.pages.dev/<원래 API 경로>
```

그다음 `doctor`로 `example-edge.pages.dev`를 잽니다. 옛 호스트와 첫 바이트를 비교합니다.

### 2-3. 클라이언트 주소를 바꾼다

- 앱: API 기본 주소 설정(`API_BASE` 등)을 입구 주소로 바꾼다. OTA·원격 설정이 있으면 그 경로로 배포한다.
- 웹: 빌드 변수를 바꾸고 배포한다. 원 서버의 CORS 허용 목록은 페이지의 출처를 기준으로 하므로 보통 바꿀 필요가 없다.
- 운영 클라이언트의 주소 변경은 사용자 승인을 받은 뒤에 배포한다.

### 2-4. 알려야 할 한계

- pages.dev 호스트에는 존 규칙(WAF, Rate limiting)이 걸리지 않는다. 필요한 검사는 원 서비스에 둔다.
- 방식 B는 원 서버의 IP별 제한이 모든 사용자에 대해 하나로 묶인다.
- 옛 도메인에 묶인 쿠키(`Domain=api.example.com`)는 입구 주소에서 쓰이지 않는다. 쿠키 인증을 쓰는 웹은 확인한다.
- 원 서버가 돌려주는 리다이렉트 `Location`은 옛 호스트 이름 그대로다.
- `wrangler.toml`을 쓰면 vars와 바인딩은 대시보드에서 고칠 수 없다. 파일이 기준이 된다.
- Pages 프로젝트에 사용자 도메인을 붙이고 프록시를 켜면 다시 Free 대역 IP를 받는다. 브랜드 주소가 필요하면 사용자 도메인을 붙인 뒤 방법 1(DNS only)을 적용한다.
- 측정하지 않은 통신사(SKT, LG U+, KT 모바일)는 폰으로 `/__edge`를 열어 확인한다.

## 방법 3 (고급): 주소를 그대로 두고 고치기 (존 안 DNS only 레코드 + Worker 라우트)

Cloudflare edge는 IP가 아니라 Host 이름으로 존과 Worker 라우트를 고릅니다. 그래서 호스트 이름이 pages.dev 대역 IP를 가리키게 하면, 클라이언트 주소를 바꾸지 않아도 서울로 들어옵니다.
이 방법은 [이슈 #1](https://github.com/secr3t/cf-slow-kt-solve-skill/issues/1)의 제보(2026-12-01)입니다. 작성자가 2026-12-02에 재현했습니다(KT 유선, Free 존의 하위 도메인, IPv4).

주의: Cloudflare [Workers routes 문서](https://developers.cloudflare.com/workers/configuration/routing/routes/)는 라우트 호스트에 프록시 켠 레코드를 요구합니다. 이 방법은 문서에 없는 동작에 기댑니다. Cloudflare가 예고 없이 막을 수 있습니다.
주의: 막히거나, Worker 라우트나 대상 Pages 프로젝트가 지워지면 이 호스트의 모든 요청이 실패합니다(522, 오류 1000). 느려지는 것이 아니라 장애입니다. 바꾸기 전에 업타임 알림을 걸고, 가능하면 새 이름에서 먼저 시험합니다.
주의: 운영 DNS를 바꿉니다. 단계마다 사용자 승인을 받습니다.

조건: 그 호스트의 모든 요청에 Worker 라우트가 응답해야 합니다. 라우트 패턴은 호스트 전체(`api.example.com/*`)를 덮어야 합니다. 작성자 PoC에서 라우트가 없으면 CNAME은 522, A 레코드는 오류 1000이 났습니다. edge가 이 레코드를 원 서버로 쓰는 것으로 보입니다(추정).

1. 호스트를 Worker 라우트로 서비스한다. 제보에 따르면 Workers 사용자 도메인이 붙은 이름에는 A/AAAA를 둘 수 없고, NS 위임은 error 81062로 막힌다. 사용자 도메인이면 먼저 라우트로 바꾼다. 이 전환도 운영 변경이며 작성자는 시험하지 않았다. 사용자 도메인을 지우면 그 DNS 레코드도 지워지므로, 라우트와 자리용 레코드(AAAA `100::`, 프록시 켬)를 만들 때까지 호스트가 끊긴다.
2. Worker가 원 서버로 요청을 넘기면(`fetch(request)`, `passThroughOnException()` 등), 5단계 전에 원 서버를 다른 이름(예: `origin.example.com`)으로 만들고 Worker가 그 이름을 부르도록 배포한다. 작성자 PoC에서 `fetch(request)`로 같은 호스트에 보내면 원 서버가 아니라 Worker 자신의 응답이 돌아왔다(요청이 edge로 돌아와 Worker가 다시 실행된 것으로 보인다).
3. 바꾸기 전에 그 이름의 모든 레코드를 저장소 밖의 파일로 저장한다. 되돌릴 때 쓴다.

```bash
curl -s -H "Authorization: Bearer $CLOUDFLARE_API_TOKEN" \
  "https://api.cloudflare.com/client/v4/zones/$ZONE_ID/dns_records?name=api.example.com" > dns-backup.json
```

4. 바꾸기 전에 점검한다. 방법 1의 `curl --resolve` 3줄을 이 호스트의 실제 API 경로에 실행한다. 상태 코드, 응답, `ssl_verify_result=0`을 본다. AAAA를 쓰거나 CNAME을 쓰면 IPv6 회선에서도 `curl -6 --resolve "api.example.com:443:[<dig AAAA 값>]"`로 점검한다. IPv6 점검을 못 하면 A 레코드만 쓴다.
5. 그 이름의 모든 레코드(A, AAAA, CNAME)를 DNS only(`"proxied":false`) 레코드로 바꾼다. CNAME은 같은 이름의 다른 레코드와 함께 둘 수 없다. 둘 중 하나를 고른다.
   - CNAME → 내 Pages 프로젝트의 `<project>.pages.dev` (하위 도메인에 권장). IP를 고정하지 않으므로 pages.dev IP가 바뀌어도 따라갈 것으로 본다(IP 변경은 시험하지 못했다). apex에는 쓰지 않는다.
   - A/AAAA → `dig <project>.pages.dev`의 값. IP를 고정한다. apex는 제보자가 A/AAAA로만 확인했다.

주의: 지우기와 만들기 사이에는 이 이름에 레코드가 없습니다. 아래를 한 번에 실행하고, 실패하면 바로 되돌립니다.

```bash
# dns-backup.json의 레코드를 모두 지우고 DNS only CNAME을 만든다
for id in $(python3 -c 'import json;[print(r["id"]) for r in json.load(open("dns-backup.json"))["result"]]'); do
  curl -sf -o /dev/null -X DELETE -H "Authorization: Bearer $CLOUDFLARE_API_TOKEN" \
    "https://api.cloudflare.com/client/v4/zones/$ZONE_ID/dns_records/$id" || echo "DELETE 실패: $id"
done
curl -sf -X POST -H "Authorization: Bearer $CLOUDFLARE_API_TOKEN" -H "Content-Type: application/json" \
  "https://api.cloudflare.com/client/v4/zones/$ZONE_ID/dns_records" \
  --data '{"type":"CNAME","name":"api.example.com","content":"example-edge.pages.dev","proxied":false,"ttl":60}' \
  || echo "POST 실패: dns-backup.json의 레코드를 바로 다시 만드십시오"
```

확인: `dig +short api.example.com`의 마지막 줄이 `dig +short <project>.pages.dev`의 값과 같다(2026-12 기준 172.66.x). `doctor`를 다시 실행해 `colo=ICN`을 본다. 실제 API 경로의 응답과 상태 코드를 본다.
되돌리기: DNS only 레코드를 지우고, `dns-backup.json`의 레코드(type, name, content, proxied, ttl)를 다시 만든다.

작성자 PoC 결과 (2026-12-02, KT 유선, Free 존 하위 도메인, IPv4):

| 레코드 (Worker 라우트 있음) | 진입 | 첫 바이트 |
|---|---|---|
| AAAA `100::`, 프록시 켬 | LAX | 0.44~0.47 s |
| DNS only A → pages.dev IP | ICN | 0.02~0.07 s |
| DNS only CNAME → `<project>.pages.dev` | ICN (10/10) | 0.06~0.29 s (DoH 조회 포함, 10회 중 6회 0.09 s 미만) |

- 호스트 이름에 거는 존 WAF 사용자 규칙 1개는 두 경로(Free IP, pages.dev IP)에서 똑같이 적용되었다. 다른 존 규칙(Always Use HTTPS, 캐시, 리다이렉트, Rate limiting)은 시험하지 않았다.
- 인증서는 Universal SSL(`*.example.com`)로 검증을 통과했다.
- 짧은 POST 본문이 Worker까지 그대로 왔다. `cf-connecting-ip` 헤더도 있었다(값은 확인하지 않았다).

확인하지 않은 것:
- apex: 제보자는 A/AAAA로 동작을 확인했다. 작성자는 시험하지 않았다.
- IPv6(AAAA 경로), 장기 안정성.
- SKT, LG U+, KT 모바일: 제보자는 Globalping으로 SK브로드밴드와 LG U+도 ICN임을 확인했다. 작성자는 측정하지 않았다. 폰으로 확인하는 방법은 `doctor`에 있다.
- 두 단계 이상 하위 도메인(`a.b.example.com`): Universal SSL은 보통 한 단계만 덮는다(일반 규칙, 시험하지 않음).

A/AAAA를 고르면 IP를 고정합니다. Cloudflare가 pages.dev IP를 바꾸면 이 호스트만 끊깁니다. 주기적으로 `dig`로 비교하십시오.
제보: Worker 안에서 DoH로 `*.pages.dev`를 조회하면 가끔 `188.114.96.x`, `2a06:98c1:…` 같은 내부 주소가 돌아옵니다. 감시를 Worker로 만들면 이 값은 거릅니다.

### 대안: 외부 DNS 위임 (작성자가 처음 쓴 방법)

존 안 레코드를 쓸 수 없을 때만 씁니다. apex에는 쓸 수 없습니다.

1. 옛 호스트를 Worker 라우트로 서비스하고, 자리용 레코드(예: AAAA `100::`, 프록시 켬)를 둔다.
2. 외부 DNS(클라우드 DNS 등)에 그 호스트 이름의 존을 만들고 A/AAAA를 `dig <입구>.pages.dev`의 값과 같게 넣는다.
3. Cloudflare 존에 그 호스트의 NS 레코드 4개를 넣어 외부 DNS로 위임한다.

주의: 위임하는 동안 자리용 레코드와 Worker 라우트를 지우지 마십시오. 되돌릴 때 이 레코드가 다시 응답합니다.
위험: IP를 고정합니다. 위의 A/AAAA와 같은 위험입니다.
되돌리기: NS 레코드 4개를 지웁니다. 자리용 레코드가 다시 응답합니다.

## 효과가 없는 방법 (시도하지 않는다)

| 방법 | 이유 |
|---|---|
| Pro / Business 플랜 | 비공식 보고: Pro는 LAX·SJC, Business는 FUK·KIX, ICN은 Enterprise. Cloudflare는 플랜별 진입 지점을 보장하지 않는다 |
| Argo, Tunnel, Smart Placement | 측정하지 않음. edge 뒤 구간만 바꾸므로 진입 지점은 그대로일 것으로 본다(추정) |
| IPv6, 존 삭제 후 재등록 | AAAA도 같은 등급이다. 재등록해도 같은 대역에서 받는다 |
| Pages 사용자 도메인 (프록시 켬) | Free 대역 IP를 다시 받는다 |
| workers.dev 주소, Workers 사용자 도메인 | 같은 Free 대역이다 |
| Worker 라우트가 없는 호스트를 DNS only로 pages.dev에 연결 | CNAME은 522, A는 오류 1000 (추정: edge가 그 레코드를 원 서버로 쓴다). Pages 사용자 도메인이면 방법 1 |

## 실측 예 (KT 유선, 2026-11)

| 대상 | 전 | 후 |
|---|---|---|
| API 콜드 요청 | LAX, 0.85~1.35 s | 입구 ICN, 0.05~0.18 s |
| 이미지·음성 첫 바이트 | LAX, 0.46~0.69 s | 입구 ICN, 0.04~0.12 s |
| 웹 첫 바이트 (방법 1) | LAX, 1.2~2.0 s | ICN, 0.06~0.23 s |
| Worker 라우트 호스트 (방법 3, 2026-12 PoC) | LAX, 0.44~0.47 s | ICN, 0.02~0.07 s |

## 보고

바꾼 호스트, 방법, 전후 측정값, 되돌리는 방법, 남은 한계를 표로 보고합니다.
