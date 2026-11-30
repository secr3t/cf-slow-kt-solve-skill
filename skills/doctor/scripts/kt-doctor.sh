#!/usr/bin/env bash
# kt-doctor: 이 회선에서 Cloudflare 호스트가 어느 접속 지점(colo)으로 들어가는지, 첫 바이트가 얼마나 걸리는지 잰다.
# 같은 호스트를 pages.dev 대역 IP로 강제한 "가정 측정"도 함께 한다. 그래서 고치기 전에 고친 뒤의 값을 미리 본다.
# Measures which Cloudflare colo each host enters from this line, and the same host forced to a pages.dev IP (what-if).
#
# 사용 / Usage: kt-doctor.sh <host> [<host> ...]
# 환경 / Env:   N=3                          호스트마다 반복 횟수 / tries per host
#               PAGES_HOST=example.pages.dev 가정 측정 IP를 얻을 호스트 / host to take the what-if IP from
#               PAGES_IP=172.66.x.x          가정 측정 IP (PAGES_HOST보다 우선) / what-if IP (wins over PAGES_HOST)
#               KT_DOCTOR_LANG=ko|en         출력 언어 / output language
# 출력 언어: KT_DOCTOR_LANG → 로캘(LC_ALL, LC_MESSAGES, LANG)이 ko면 한국어, 다른 언어면 영어
#            → 로캘이 없거나 C/POSIX면 접속 국가(1.1.1.1 trace의 loc)가 KR일 때 한국어, 아니면 영어.
# 외부 요청: 1.1.1.1(내 IP), stat.ripe.net(내 IP의 ASN, 호스트 IP의 BGP community), 인자로 준 호스트들.
# 필요 / Requires: bash, curl, dig
set -u

lang_of() { case $1 in ko*) echo ko ;; ""|C|C.*|POSIX) echo "" ;; *) echo en ;; esac; }
L=${KT_DOCTOR_LANG:-$(lang_of "${LC_ALL:-${LC_MESSAGES:-${LANG:-}}}")}
# msg <한국어> <English>
msg() { if [ "${L:-en}" = ko ]; then printf '%s\n' "$1"; else printf '%s\n' "$2"; fi; }

[ $# -ge 1 ] || { msg "사용: $0 <host> [<host> ...]" "Usage: $0 <host> [<host> ...]" >&2; exit 2; }
command -v dig >/dev/null || { msg "dig가 필요합니다 (Debian/Ubuntu: apt install dnsutils)" "dig is required (Debian/Ubuntu: apt install dnsutils)" >&2; exit 2; }
N=${N:-3}
PAGES_IP=${PAGES_IP:-$(dig +short "${PAGES_HOST:-example.pages.dev}" A | grep -E '^[0-9.]+$' | head -1)}
RIPE=https://stat.ripe.net/data

# community <ip> → RIPE RIS에서 가장 많이 보인 Cloudflare 등급 community (예: 20030). 못 찾으면 "?"
community() {
  [ -n "$1" ] || { echo -; return; }
  local c
  c=$(curl -s -m 20 "$RIPE/looking-glass/data.json?resource=$1" | grep -o '13335:200[0-9][0-9]' | sort | uniq -c | sort -rn | head -1 | sed 's/.*13335://')
  echo "${c:-?}"
}

# probe <host> [ip] → "colo remote_ip 최소초 최대초" (측정 실패면 "- - - -")
probe() {
  local host=$1 ip=${2:-} out colo="" rip="-" times=""
  local res=()
  [ -n "$ip" ] && res=(--resolve "$host:443:$ip")
  for _ in $(seq "$N"); do
    out=$(curl -s -m 10 ${res[@]+"${res[@]}"} -w '\n@@ %{time_starttransfer} %{remote_ip}' "https://$host/cdn-cgi/trace") || continue
    colo=$(printf '%s\n' "$out" | sed -n 's/^colo=//p')
    [ -n "$colo" ] || continue
    times="$times $(printf '%s\n' "$out" | sed -n 's/^@@ \([0-9.]*\) .*/\1/p')"
    rip=$(printf '%s\n' "$out" | sed -n 's/^@@ [0-9.]* //p')
  done
  [ -n "$times" ] || { echo "- - - -"; return; }
  set -- $(printf '%s\n' $times | sort -n)
  eval "local last=\${$#}"
  printf '%s %s %.2f %.2f\n' "$colo" "$rip" "$1" "$last"
}
span() { [ "$1" = - ] && echo - || echo "$1~$2"; }

# 1) 이 회선은 어느 통신사인가 / which carrier is this line
trace=$(curl -s -m 5 https://1.1.1.1/cdn-cgi/trace)
me=$(printf '%s\n' "$trace" | sed -n 's/^ip=//p')
if [ -z "$L" ]; then
  if [ "$(printf '%s\n' "$trace" | sed -n 's/^loc=//p')" = KR ]; then L=ko; else L=en; fi
fi
asn=$(curl -s -m 10 "$RIPE/network-info/data.json?resource=$me" | grep -o '"asns": *\[[^]]*\]' | grep -o '[0-9][0-9]*' | head -1)
holder=$(curl -s -m 10 "$RIPE/as-overview/data.json?resource=AS${asn:-0}" | sed -n 's/.*"holder": *"\([^"]*\)".*/\1/p')
msg "회선: AS${asn:-?} ${holder:-?}" "Line: AS${asn:-?} ${holder:-?}"
kt=1
if [ "${asn:-}" != 4766 ]; then
  kt=0
  msg "주의: 이 회선은 KT(AS4766)가 아닙니다. KT 폰의 핫스팟에 연결하거나 KT 유선에서 다시 실행하십시오." \
      "Warning: this line is not KT (AS4766). Connect to a KT phone's hotspot or a KT fixed line and run again."
  msg "      VPN, iCloud 비공개 릴레이, 회사 프록시가 켜져 있으면 끄십시오." \
      "         Turn off any VPN, iCloud Private Relay or company proxy."
fi
pc=$(community "${PAGES_IP:-}")
msg "가정 측정 IP: ${PAGES_IP:-없음} (community $pc)" "What-if IP: ${PAGES_IP:-none} (community $pc)"
echo

# 2) 호스트별 측정. community는 Cloudflare 등급: 20030 = Free 존 대역, 20000 = pages.dev 대역 (RIPE RIS 관찰값)
fmt='%-30s %-15s %-9s %-5s %-11s | %-6s %-11s\n'
printf "$fmt" host dns_ip community colo ttfb_s whatif ttfb_s
report=""
for arg in "$@"; do
  host=${arg#*://}; host=${host%%/*}; host=${host%%:*}
  dns=$(dig +short "$host" A | grep -E '^[0-9.]+$' | head -1)
  set -- $(probe "$host"); colo=$1 t1=$3 t2=$4
  if [ "$colo" = - ]; then set -- - - - -
  elif [ -n "${PAGES_IP:-}" ]; then set -- $(probe "$host" "$PAGES_IP")
  else set -- - - - -; fi
  wcolo=$1 w1=$3 w2=$4
  comm=-; [ "$colo" != - ] && comm=$(community "$dns")
  printf "$fmt" "$host" "${dns:--}" "$comm" "$colo" "$(span "$t1" "$t2")" "$wcolo" "$(span "$w1" "$w2")"
  report="$report$host|$colo|$wcolo
"
done

# 3) 판정 / verdict
echo
[ $kt = 1 ] || msg "(KT 회선이 아니므로 아래 판정은 참고용입니다.)" "(This line is not KT, so treat the verdicts below as reference only.)"
measured=0
while IFS='|' read -r host colo wcolo; do
  [ -n "$host" ] || continue
  if [ "$colo" = - ]; then
    msg "판정: $host 는 측정하지 못했습니다. Cloudflare 호스트가 아니거나, /cdn-cgi/trace가 막혔거나, 네트워크 오류입니다." \
        "Verdict: $host could not be measured. It is not on Cloudflare, /cdn-cgi/trace is blocked, or the network failed."
    continue
  fi
  measured=1
  if [ "$colo" = ICN ]; then
    msg "판정: $host 는 이미 서울(ICN)로 들어갑니다. 이 문제와 관계없습니다." \
        "Verdict: $host already enters Seoul (ICN). This problem does not apply."
  elif [ "$wcolo" = ICN ]; then
    msg "판정: $host 는 지금 $colo 로 들어갑니다. pages.dev 대역 IP로 바꾸면 서울(ICN)로 들어갑니다. solve로 고칠 수 있습니다." \
        "Verdict: $host enters $colo now. With a pages.dev-range IP it enters Seoul (ICN). The solve skill can fix it."
  elif [ "$wcolo" = - ]; then
    msg "판정: $host 는 지금 $colo 로 들어갑니다. 가정 측정을 못 했습니다. PAGES_IP=<pages.dev IP>를 주고 다시 실행하십시오." \
        "Verdict: $host enters $colo now. The what-if test did not run. Set PAGES_IP=<pages.dev IP> and run again."
  else
    msg "판정: $host 는 지금 $colo 로 들어가고, 가정 측정도 $wcolo 입니다. pages.dev 입구로는 고쳐지지 않을 수 있습니다." \
        "Verdict: $host enters $colo now, and the what-if test also enters $wcolo. A pages.dev entry may not fix it."
  fi
done <<EOF
$report
EOF
[ $measured = 1 ] || msg "측정한 호스트가 하나도 없습니다. 네트워크 연결과 호스트 이름을 확인하십시오." \
                         "No host was measured. Check the network connection and the host names."
