#!/usr/bin/env bash
# kt-doctor: 이 회선에서 Cloudflare 호스트가 어느 접속 지점(colo)으로 들어가는지, 첫 바이트가 얼마나 걸리는지 잰다.
# 같은 호스트를 pages.dev 대역 IP로 강제한 "가정 측정"도 함께 한다. 그래서 고치기 전에 고친 뒤의 값을 미리 본다.
#
# 사용:   kt-doctor.sh <host> [<host> ...]
# 환경:   N=3                          호스트마다 반복 횟수
#         PAGES_HOST=example.pages.dev 가정 측정에 쓸 IP를 이 pages.dev 호스트에서 얻는다
#         PAGES_IP=172.66.x.x          가정 측정 IP를 직접 정한다 (PAGES_HOST보다 우선)
# 외부 요청: 1.1.1.1(내 IP), stat.ripe.net(내 IP의 ASN, 호스트 IP의 BGP community), 인자로 준 호스트들.
# 필요: bash, curl, dig
set -u

[ $# -ge 1 ] || { echo "사용: $0 <host> [<host> ...]" >&2; exit 2; }
command -v dig >/dev/null || { echo "dig가 필요합니다 (Debian/Ubuntu: apt install dnsutils)" >&2; exit 2; }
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

# 1) 이 회선은 어느 통신사인가
me=$(curl -s -m 5 https://1.1.1.1/cdn-cgi/trace | sed -n 's/^ip=//p')
asn=$(curl -s -m 10 "$RIPE/network-info/data.json?resource=$me" | grep -o '"asns": *\[[^]]*\]' | grep -o '[0-9][0-9]*' | head -1)
holder=$(curl -s -m 10 "$RIPE/as-overview/data.json?resource=AS${asn:-0}" | sed -n 's/.*"holder": *"\([^"]*\)".*/\1/p')
echo "회선: AS${asn:-?} ${holder:-?}"
kt=1
if [ "${asn:-}" != 4766 ]; then
  kt=0
  echo "주의: 이 회선은 KT(AS4766)가 아닙니다. KT 폰의 핫스팟에 연결하거나 KT 유선에서 다시 실행하십시오."
  echo "      VPN, iCloud 비공개 릴레이, 회사 프록시가 켜져 있으면 끄십시오."
fi
echo "가정 측정 IP: ${PAGES_IP:-없음} (community $(community "${PAGES_IP:-}"))"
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

# 3) 판정
echo
[ $kt = 1 ] || echo "(KT 회선이 아니므로 아래 판정은 참고용입니다.)"
measured=0
while IFS='|' read -r host colo wcolo; do
  [ -n "$host" ] || continue
  if [ "$colo" = - ]; then
    echo "판정: $host 는 측정하지 못했습니다. Cloudflare 호스트가 아니거나, /cdn-cgi/trace가 막혔거나, 네트워크 오류입니다."
    continue
  fi
  measured=1
  if [ "$colo" = ICN ]; then
    echo "판정: $host 는 이미 서울(ICN)로 들어갑니다. 이 문제와 관계없습니다."
  elif [ "$wcolo" = ICN ]; then
    echo "판정: $host 는 지금 $colo 로 들어갑니다. pages.dev 대역 IP로 바꾸면 서울(ICN)로 들어갑니다. solve로 고칠 수 있습니다."
  elif [ "$wcolo" = - ]; then
    echo "판정: $host 는 지금 $colo 로 들어갑니다. 가정 측정을 못 했습니다. PAGES_IP=<pages.dev IP>를 주고 다시 실행하십시오."
  else
    echo "판정: $host 는 지금 $colo 로 들어가고, 가정 측정도 $wcolo 입니다. pages.dev 입구로는 고쳐지지 않을 수 있습니다."
  fi
done <<EOF
$report
EOF
[ $measured = 1 ] || echo "측정한 호스트가 하나도 없습니다. 네트워크 연결과 호스트 이름을 확인하십시오."
