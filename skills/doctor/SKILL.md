---
name: doctor
description: "KT 회선(유선·모바일)에서 Cloudflare 뒤의 서비스가 느린지 혼자 진단한다. 호스트별 진입 지점(colo, 예: LAX/ICN)과 첫 바이트 시간을 재고, pages.dev 대역 IP로 바꿨을 때의 값을 미리 잰다. Use when a site, API or app behind Cloudflare is slow only on KT / Korea Telecom / olleh, when Cloudflare traffic from Korea lands in LAX/SJC/DFW instead of ICN (Seoul), or before running the solve skill. Cloudflare API 토큰이 필요 없다."
---

# KT 회선 Cloudflare 지연 진단 (doctor)

## 무엇을 확인하는가

Cloudflare는 IP 대역에 BGP community를 붙여 광고합니다. Cloudflare는 그 뜻을 공개하지 않았습니다.
RIPE RIS에서 관찰하면 Free 존이 받는 대역(104.21.x, 172.67.x 대부분)은 `13335:20030`입니다.
KT(AS4766)는 이 등급을 서울에서 받지 않습니다. 그래서 KT 사용자는 미국(LAX 등) edge로 들어갑니다.
pages.dev가 받는 대역(172.66.x)은 `13335:20000` 등급입니다. KT도 이 대역은 서울(ICN)에서 받습니다.
Cloudflare edge는 IP가 아니라 Host 이름으로 사이트를 고릅니다.
그래서 같은 호스트를 pages.dev 대역 IP로 보내면 해결 뒤의 속도를 미리 잴 수 있습니다.

이 skill은 읽기만 합니다. Cloudflare 설정을 바꾸지 않습니다. API 토큰도 쓰지 않습니다.

## 1. KT 측정 환경을 만든다

다음 중 하나를 씁니다.

| 측정할 망 | 방법 |
|---|---|
| KT 유선 | KT 인터넷에 연결된 컴퓨터에서 스크립트를 실행한다 |
| KT 모바일 (컴퓨터로) | KT 폰의 Wi-Fi를 끄고 개인용 핫스팟을 켠다. 컴퓨터를 그 핫스팟에 연결하고 스크립트를 실행한다 |
| KT 모바일 (폰만) | 아래 "폰만으로 확인" 절차를 따른다 |

주의: VPN, iCloud 비공개 릴레이, 회사 프록시, 보안 앱의 터널은 경로를 바꿉니다. 측정 전에 끄십시오.

## 2. 잴 호스트를 모은다

사용자가 호스트를 주지 않았으면 프로젝트에서 찾습니다.

- 앱·웹의 API 주소: `.env*`, `wrangler.toml`, 앱 설정 파일에서 `API_BASE`, `BASE_URL`, `https://` 를 찾는다.
- 이미지·음성·업데이트 파일을 받는 주소(R2 사용자 도메인, CDN 호스트).
- 웹 사이트 주소.

Cloudflare 뒤에 없는 호스트는 표에 `-`로 나옵니다. 이미 서울로 들어가는 호스트는 `ICN`으로 나옵니다. 둘 다 고칠 필요가 없습니다.

## 3. 스크립트를 실행한다

```bash
bash "${CLAUDE_SKILL_DIR}/scripts/kt-doctor.sh" api.example.com assets.example.com www.example.com
```

스크립트는 호스트마다 `https://<host>/cdn-cgi/trace`를 3번 요청합니다.
같은 요청을 `curl --resolve <host>:443:<pages.dev IP>`로 다시 합니다(가정 측정).
호스트 IP의 community는 RIPE RIS에서 조회합니다.
출력 언어는 로캘이 `ko`면 한국어, 다른 언어면 영어입니다. 로캘이 없으면 접속 국가가 KR일 때 한국어입니다. `KT_DOCTOR_LANG=ko|en`으로 정할 수 있습니다. 사용자에게 보고할 때는 사용자의 언어로 옮깁니다.

출력 예 (KT 유선, 2026-11 실측):

```
회선: AS4766 KIXS-AS-KR-KR - Korea Telecom
가정 측정 IP: 172.66.44.226 (community 20000)

host                           dns_ip          community colo  ttfb_s      | whatif ttfb_s
api.example.com                104.21.x.x      20030     LAX   0.44~0.45   | ICN    0.03~0.07

판정: api.example.com 는 지금 LAX 로 들어갑니다. pages.dev 대역 IP로 바꾸면 서울(ICN)로 들어갑니다. solve로 고칠 수 있습니다.
```

## 4. 결과를 읽는다

| 결과 | 뜻 | 다음 단계 |
|---|---|---|
| 첫 줄이 AS4766이 아니다 | KT 회선이 아니다 | 1단계로 돌아간다 |
| colo=ICN | 이미 서울로 들어간다 | 다른 원인(원 서버, DB 왕복)을 찾는다 |
| colo=LAX/SJC/DFW 등, 가정=ICN | KT 우회가 원인이다 | `solve` skill을 쓴다 |
| colo 해외, 가정도 해외 | pages.dev 대역도 해외로 간다 | traceroute로 다시 확인한다 |
| 가정 측정 `-` | pages.dev IP를 얻지 못했다 | `PAGES_IP=<dig로 얻은 172.66.x>`를 주고 다시 실행한다 |
| colo `-` | Cloudflare 호스트가 아니거나 측정 실패 | 호스트 이름과 네트워크를 확인한다 |

첫 바이트 시간은 연결 1번(TCP + TLS + 요청 1번)의 값입니다.
앱이 요청을 여러 번 이어서 보내면 지연이 그 횟수만큼 쌓입니다.
예: 로그인에 요청 5번이 이어서 필요하면 LAX에서는 약 2초가 더 걸립니다.

## 폰만으로 확인

1. KT 폰의 Wi-Fi를 끈다.
2. 폰 브라우저로 `https://<host>/cdn-cgi/trace`를 연다.
3. `colo=` 줄을 읽는다. `ICN`이 아니면 해외로 들어간다.
4. 비교를 위해 아무 pages.dev 주소(예: `https://example.pages.dev/cdn-cgi/trace`)를 연다. 여기는 `ICN`이 나와야 한다.

`solve`로 pages.dev 입구를 만들면 `https://<입구>.pages.dev/__edge`가 `{"colo":"ICN",...}`을 돌려줍니다.
이 주소를 폰으로 열어 통신사별로 확인합니다.

## 더 깊이 확인 (선택)

- community 확인: `https://stat.ripe.net/data/looking-glass/data.json?resource=<IP>` 결과에서 `13335:200xx`를 찾는다. 관찰값: 20030은 KT에서 미국, 20020은 일본·홍콩(약 150 ms), 20000은 서울.
- 경로 확인: `traceroute -n <IP>`. KT 백본 다음 Cloudflare 홉이 약 7 ms면 서울, 약 150 ms면 일본·홍콩, 약 190 ms면 미국이다.

## 보고

결과를 표 하나로 보고합니다. 호스트, colo, 첫 바이트, 가정 측정을 넣습니다.
측정하지 않은 망(KT 모바일, SKT, LG U+)은 "측정 안 함"으로 씁니다.
