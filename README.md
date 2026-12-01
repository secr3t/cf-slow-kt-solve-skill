# cf-slow-kt-solve-skill

**한국어** | [English](README.en.md)

KT 회선에서만 Cloudflare 뒤의 서비스가 느린 문제를 진단하고 고치는 Claude Code skill입니다.

*Claude Code skills that diagnose and fix slow Cloudflare Free-zone hosts on Korea Telecom (AS4766), where traffic enters Cloudflare in the US instead of Seoul.*

## 만든 이유

요즘 1인 개발을 하시는 분들이 많아졌습니다. Cloudflare Free 플랜을 쓰는 분들도 많아졌습니다.
그만큼 "KT에서만 느리다"는 같은 문제를 겪는 분들도 많습니다. 그런데 원인과 해결 방법을 찾기가 참 어렵습니다.
그래서 직접 겪고 해결한 과정을 Claude Code skill로 만들어 배포합니다.

## 문제

| 회선 | Free 존 호스트의 진입 지점 | 요청 1번의 첫 바이트 |
|---|---|---|
| KT 유선 | 미국 LAX | 약 0.45 s |
| KT 유선, 같은 호스트를 pages.dev 대역 IP로 | 서울 ICN | 약 0.04 s |
| LG U+ 망의 데이터센터 VM | 서울 ICN | RTT 약 4 ms |

KT 모바일, SKT는 Free 존 호스트를 측정하지 않았습니다. KT 모바일에서 pages.dev 입구는 ICN으로 확인했습니다.

Cloudflare는 IP 대역에 BGP community를 붙여 광고합니다. RIPE RIS에서 보면 Free 존이 받는 104.21.x / 172.67.x 대역은 `13335:20030`입니다.
KT는 이 대역에 서울에서 연결되지 않습니다. 그래서 KT 사용자의 요청은 미국을 거쳐 돌아옵니다.
pages.dev가 받는 172.66.x 대역(`13335:20000`)은 KT도 서울에서 연결됩니다.
community의 뜻은 Cloudflare가 공개하지 않았습니다. 이 대응은 관찰값입니다.
Cloudflare edge는 Host 이름으로 사이트를 고르므로, 접속 IP만 pages.dev 대역으로 바꾸면 해결됩니다.

작성자의 확인과 비공식 보고로는 Pro·Business 플랜, IPv6, 존 재등록으로 고쳐지지 않습니다. 자세한 내용은 [solve/SKILL.md](skills/solve/SKILL.md)에 있습니다.

## Skill

| Skill | 하는 일 | Cloudflare API 토큰 |
|---|---|---|
| `doctor` | KT 기기(유선, 폰 핫스팟, 폰 브라우저)로 혼자 진단한다. 호스트별 colo와 첫 바이트를 재고, pages.dev IP로 바꿨을 때의 값을 미리 잰다 | 필요 없음 |
| `solve` | 호스트 종류에 맞게 고친다. Pages 사용자 도메인은 DNS only로, API·파일 호스트는 pages.dev 입구(Pages Function 프록시)로. Worker 라우트 호스트는 존 안 DNS only 레코드로 주소를 그대로 두고 고칠 수도 있다(Cloudflare 문서에 없는 동작이라 예고 없이 막힐 수 있다) | 자동 진행에 필요 |

각 skill 폴더의 `SKILL.en.md`는 `SKILL.md`의 영어 번역입니다. Claude Code는 `SKILL.md`만 읽습니다.

## 설치

Claude Code 플러그인으로 설치합니다.

```
/plugin marketplace add secr3t/cf-slow-kt-solve-skill
/plugin install cf-kt@cf-slow-kt-solve-skill
```

또는 skill 폴더를 직접 복사합니다.

```bash
git clone https://github.com/secr3t/cf-slow-kt-solve-skill
cp -R cf-slow-kt-solve-skill/skills/doctor ~/.claude/skills/doctor
cp -R cf-slow-kt-solve-skill/skills/solve ~/.claude/skills/solve
```

수동 설치하면 `/doctor`, `/solve`로 부릅니다. 같은 이름의 skill이 있으면 플러그인으로 설치하십시오.

## 사용

```
/cf-kt:doctor api.example.com assets.example.com
/cf-kt:solve api.example.com
```

"KT에서만 앱이 느려" 같은 요청에도 skill이 선택됩니다.

스크립트만 직접 실행할 수도 있습니다.

```bash
bash skills/doctor/scripts/kt-doctor.sh api.example.com www.example.com
```

출력 언어는 로캘을 따릅니다. 로캘이 `ko`면 한국어, 다른 언어면 영어입니다. 로캘이 없으면 접속 국가가 한국일 때 한국어입니다. `KT_DOCTOR_LANG=ko` 또는 `KT_DOCTOR_LANG=en`으로 정할 수도 있습니다.

```
회선: AS4766 KIXS-AS-KR-KR - Korea Telecom
가정 측정 IP: 172.66.44.226 (community 20000)

host                           dns_ip          community colo  ttfb_s      | whatif ttfb_s
api.example.com                104.21.x.x      20030     LAX   0.44~0.45   | ICN    0.03~0.07
```

## Cloudflare API 토큰

`solve`가 설정을 직접 바꾸려면 `CLOUDFLARE_API_TOKEN` 환경 변수가 필요합니다. 토큰이 없으면 대시보드 절차를 안내만 합니다.

| 권한 | 용도 |
|---|---|
| Account · Cloudflare Pages · Edit | pages.dev 입구 만들기와 배포 |
| Account · Account Settings · Read | wrangler의 계정 찾기 (`CLOUDFLARE_ACCOUNT_ID`를 주면 생략) |
| Zone · Zone · Read | 존과 DNS 레코드 찾기 |
| Zone · DNS · Edit | DNS only 전환, 방법 3의 레코드 교체 |
| Zone · Workers Routes · Edit | 방법 3의 Worker 라우트 만들기 (이미 있으면 필요 없음) |

`wrangler login`의 OAuth 토큰에는 DNS 권한이 없습니다.

## 외부 요청

`doctor` 스크립트는 다음 곳에 요청합니다.

- `1.1.1.1/cdn-cgi/trace`: 내 공인 IP 확인
- `stat.ripe.net`: 내 IP의 ASN(통신사)과 호스트 IP의 community 확인. 내 공인 IP가 RIPE에 전달됩니다.
- 인자로 준 호스트들의 `/cdn-cgi/trace`

## 근거

- 2026-11 KT 유선에서 직접 측정했습니다. LG U+ 값은 LG U+ 망의 데이터센터 VM에서 잰 값입니다(가정 회선 아님).
- community는 RIPE RIS(`stat.ripe.net/data/looking-glass`)에서 관찰했습니다. Cloudflare의 공식 설명은 없습니다.
- 방법 3(존 안 DNS only 레코드 + Worker 라우트)은 [이슈 #1](https://github.com/secr3t/cf-slow-kt-solve-skill/issues/1)의 제보입니다. 2026-12-02에 작성자가 KT 유선에서 재현했습니다.
- Cloudflare 블로그 [Bandwidth Costs Around the World](https://blog.cloudflare.com/bandwidth-costs-around-the-world/) (2016)는 Korea Telecom을 비싼 망 6곳 중 하나로 들고, Free 고객을 그 망들에서 뺐다고 씁니다. 지금의 community 구조를 설명하는 글은 아니므로 배경으로만 읽으십시오.

## 라이선스

MIT

## 개발

```bash
node tests/worker-deny.test.mjs   # 입구 템플릿의 차단 경로 정규화 확인
```
