// pages.dev 입구. KT가 서울(ICN)에서 받는 pages.dev 대역 IP(172.66.x)로 요청을 받아 원래 서비스로 넘긴다.
// 넘기는 방식은 wrangler.toml에서 하나를 고른다.
//   A. [[services]] binding = "API": 같은 계정의 Worker를 Service binding으로 부른다.
//      네트워크 홉이 없다. Worker는 cf-connecting-ip로 사용자 IP를 그대로 본다.
//   B. [vars] ORIGIN = "https://api.example.com": 원 호스트로 fetch한다.
//      원 서버는 접속 IP를 Cloudflare 주소로 본다. IP로 판단하는 경로는 DENY_PREFIXES로 막는다.
//      DENY_PREFIXES는 보조 장치다. 원 서버의 인증을 없애지 않는다.
// GET /__edge: 진입 지점(colo)을 돌려준다. 폰으로 열어 통신사별로 확인한다.
export default {
  async fetch(req, env) {
    const u = new URL(req.url);
    if (u.pathname === '/__edge') return Response.json({ colo: req.cf?.colo, country: req.cf?.country });

    // 차단 비교 전에 경로를 정규화한다: 퍼센트 디코딩, 연속 슬래시 합치기, 소문자. "/admin"은 "/admin"과 "/admin/..."만 막는다.
    let p;
    try { p = decodeURIComponent(u.pathname); } catch { return new Response('bad request', { status: 400 }); }
    p = p.replace(/\/{2,}/g, '/').toLowerCase();
    const deny = (env.DENY_PREFIXES || '').split(',').map((s) => s.trim().toLowerCase().replace(/\/+$/, '')).filter(Boolean);
    if (deny.some((d) => p === d || p.startsWith(d + '/'))) return new Response('not found', { status: 404 });

    const res = env.API
      ? await env.API.fetch(req)
      : await fetch(new Request(env.ORIGIN + u.pathname + u.search, req));
    if (res.status === 101) return res; // WebSocket 업그레이드는 그대로 넘긴다
    const h = new Headers(res.headers);
    h.set('x-edge-colo', req.cf?.colo ?? '?');
    return new Response(res.body, { status: res.status, statusText: res.statusText, headers: h });
  },
};
