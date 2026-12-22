#!/usr/bin/env python3
"""URnetwork 固定出口健康检查 / 自动切换逻辑。

默认 dry-run：只探测、只判断、只写日志，不做任何切换。
加 --apply 才会真的删当前代理 -> 钉住下一个候选 -> 改配置 -> 重启服务。

判定逻辑（为免费档 ~2-18s 的边缘 TLS 抖动设计，避免误切）：
  - 快速判死：连续 3 次请求得到 502/503（UR 边缘对掉线 provider 的响应）→ 切换
  - 慢死：最近 3 轮（6 次请求）成功率 < 30%，且期间至少 4 次请求 → 切换
  - 单次 timeout / reset / EOF 不切（边缘握手抖动，换 provider 也一样）
  - 冷却：切换后 30 分钟内不切；每小时最多 3 次
  - 候选取 select-results.json 的存活排序，排除当前出口与 1 小时内失败的候选
"""
import argparse, json, os, pathlib, re, subprocess, sys, time, urllib.parse, urllib.request, urllib.error

BASE = pathlib.Path(os.environ.get('UR_LAN_PROXY_DIR') or (pathlib.Path.home() / '.config/ur-lan-proxy'))
STATE_F = BASE / 'auto-exit-state.json'
LOG_F = BASE / 'auto-exit.log'
RES_F = BASE / 'select-results.json'
SEL_F = BASE / 'selected-exit.json'
URL_F = BASE / 'url.txt'
API = 'https://api.bringyour.com'

PROBE_URL = 'https://cp.cloudflare.com/generate_204'
PROBE_TIMEOUT = 25
def conf_value(name, default=''):
    """Read KEY="value" from install.conf (written by install.sh)."""
    try:
        for line in (BASE / 'install.conf').read_text().splitlines():
            line = line.strip()
            if line.startswith(name + '='):
                return line.split('=', 1)[1].strip().strip('"').strip("'")
    except Exception:
        pass
    return default

PORT = conf_value('PORT', '7890')
SING_BOX = conf_value('SING_BOX', '/usr/bin/sing-box')
SERVICE_PROXY = f'http://127.0.0.1:{PORT}'  # actual path users/devices take (through sing-box)
PROBES_PER_ROUND = 2
WINDOW_ROUNDS = 3
LOW_SUCCESS_RATE = 0.30
MIN_REQUESTS_FOR_RATE = 4
DEAD_CONSECUTIVE = 3
COOLDOWN_S = 30 * 60
MAX_SWITCHES_PER_HOUR = 3
MAX_ATTEMPTS_PER_SWITCH = 3
FAILED_CANDIDATE_COOLDOWN_S = 3600


def now():
    return int(time.time())

def log(msg):
    line = f"{time.strftime('%Y-%m-%d %H:%M:%S')} {msg}"
    print(line, flush=True)
    with open(LOG_F, 'a') as f:
        f.write(line + '\n')

def load_state():
    if STATE_F.exists():
        try:
            return json.loads(STATE_F.read_text())
        except Exception:
            pass
    return {'rounds': [], 'switches': [], 'last_switch_ts': 0, 'failed': {}}

def save_state(st):
    st['rounds'] = st.get('rounds', [])[-10:]
    st['switches'] = st.get('switches', [])[-20:]
    STATE_F.write_text(json.dumps(st, ensure_ascii=False, indent=2) + '\n')
    STATE_F.chmod(0o600)

def proxy_url():
    return URL_F.read_text().strip()

def sanitize(text, url):
    try:
        host = urllib.parse.urlparse(url).hostname or ''
        if host:
            text = text.replace(host, '<proxy>')
            text = text.replace(host.split('.')[0], '<token>')
    except Exception:
        pass
    return text[:160]

def probe(url):
    """Returns one probe record: kind ok|dead|timeout|reset|other."""
    cmd = ['curl', '-4', '-sS', '-m', str(PROBE_TIMEOUT), '-x', url,
           '-o', '/dev/null', '-w', '%{http_code} %{time_total}']
    try:
        p = subprocess.run(cmd + [PROBE_URL], capture_output=True, text=True, timeout=PROBE_TIMEOUT + 5)
        out = (p.stdout or '').strip().split()
        code = int(out[0]) if len(out) > 0 and out[0].isdigit() else 0
        sec = float(out[1]) if len(out) > 1 else None
        rc = p.returncode
        err = (p.stderr or '').strip()
    except subprocess.TimeoutExpired:
        code, sec, rc, err = 0, None, 28, 'subprocess timeout'
    if rc == 0 and code == 204:
        kind = 'ok'
    elif code in (502, 503) or re.search(r'\b50[23]\b|CONNECT tunnel failed, response 50[23]', err):
        kind = 'dead'
    elif rc == 28 or 'timed out' in err.lower():
        kind = 'timeout'
    elif rc in (35, 56) or re.search(r'reset|EOF|SSL|TLS', err, re.I):
        kind = 'reset'
    else:
        kind = 'other'
    return {'ts': now(), 'kind': kind, 'code': code, 'rc': rc,
            'sec': round(sec, 2) if sec is not None else None,
            'err': sanitize(err, url)}

def candidate_queue(current_provider):
    """Alive candidates from select-results.json, best first, excluding current."""
    try:
        res = json.loads(RES_F.read_text())
    except Exception:
        return []
    alive = [r for r in res if r.get('exit_ip')]
    def score(r):
        lats = [x for x in (r.get('lat_ms') or []) if x is not None]
        return (min(lats) if lats else 99999, -(r.get('dl_mbps') or 0))
    alive.sort(key=score)
    out = []
    for r in alive:
        if r.get('client_id') == current_provider:
            continue
        out.append({'country': r.get('country'), 'provider_client_id': r.get('client_id'),
                    'city': r.get('city'), 'asn': r.get('asn_org'),
                    'min_lat_ms': min([x for x in (r.get('lat_ms') or []) if x is not None] or [None]) if any(x is not None for x in (r.get('lat_ms') or [])) else None,
                    'dl_mbps': r.get('dl_mbps')})
    return out

def evaluate(st):
    """Return (trigger_reason or None, cooled_down bool)."""
    rounds = st.get('rounds', [])
    probes = [p for r in rounds[-WINDOW_ROUNDS:] for p in r.get('probes', [])]
    # direct probe 502/503 = definite dead provider signal (ignores timeouts)
    consec_dead = 0
    for r in reversed(rounds):
        if r.get('direct_dead'):
            consec_dead += 1
        else:
            break
    reason = None
    if consec_dead >= DEAD_CONSECUTIVE:
        reason = f'dead_signal x{consec_dead}'
    else:
        ok = sum(1 for p in probes if p.get('kind') == 'ok')
        if len(probes) >= MIN_REQUESTS_FOR_RATE and ok / len(probes) < LOW_SUCCESS_RATE:
            reason = f'low_success {ok}/{len(probes)} over last {len(rounds[-WINDOW_ROUNDS:])} rounds'
    cooled = False
    if reason:
        t = now()
        if t - st.get('last_switch_ts', 0) < COOLDOWN_S:
            cooled = True
        if sum(1 for s in st.get('switches', []) if t - s < 3600) >= MAX_SWITCHES_PER_HOUR:
            cooled = True
    return reason, cooled

# ---- switching (only with --apply) --------------------------------------
def api_key():
    return (BASE / 'api-key.txt').read_text().strip()

def api(path, body=None, method='POST'):
    req = urllib.request.Request(API + path, method=method)
    req.add_header('Content-Type', 'application/json')
    req.add_header('Authorization', 'Bearer ' + api_key())
    data = json.dumps(body).encode() if body is not None else None
    try:
        with urllib.request.urlopen(req, data=data, timeout=30) as r:
            return json.loads(r.read().decode())
    except urllib.error.HTTPError as e:
        try:
            return {'_http': e.code, **json.loads(e.read().decode())}
        except Exception:
            return {'_http': e.code}
    except Exception as e:
        return {'_error': str(e)[:160]}

def probe_once(url):
    for _ in range(2):
        p = probe(url)
        if p['kind'] == 'ok':
            return p
    return p

def apply_switch(st, current, reason, queue):
    """Try candidates until one works; writes config/url/selected; restarts service."""
    t0 = now()
    log(f"APPLY-SWITCH start reason={reason} current={current.get('provider_client_id')}")
    # remove current client(s) to free the 1 active slot
    r = api('/network/proxies', None, 'GET')
    for c in (r.get('proxies') or r.get('clients') or []):
        rr = api('/network/remove-client', {'client_id': c.get('client_id')})
        log(f"  removed client {str(c.get('client_id'))[:8]} ok={not (rr.get('error') or rr.get('_http'))}")
    tries = 0
    for cand in queue:
        if tries >= MAX_ATTEMPTS_PER_SWITCH:
            break
        pid = cand['provider_client_id']
        if now() - (st.get('failed') or {}).get(pid, 0) < FAILED_CANDIDATE_COOLDOWN_S:
            continue
        tries += 1
        res = api('/network/auth-client', {'proxy_config': {'initial_device_state': {'location': {'connect_location_id': {'client_id': pid}}}}})
        pcr = res.get('proxy_config_result')
        if res.get('error') or not pcr:
            log(f"  candidate {cand['country']} {pid[:8]} create failed: {str(res.get('error') or res.get('_http'))[:100]}")
            st.setdefault('failed', {})[pid] = now()
            continue
        url = pcr['https_proxy_url']
        pr = probe_once(url)
        if pr['kind'] != 'ok':
            log(f"  candidate {cand['country']} {pid[:8]} probe failed: {pr['kind']} {pr.get('err','')[:80]}")
            api('/network/remove-client', {'client_id': res.get('client_id')})
            st.setdefault('failed', {})[pid] = now()
            continue
        # winner: update config/url/selected
        u = urllib.parse.urlparse(url)
        cfg = json.loads((BASE / 'config.json').read_text())
        out = next(o for o in cfg['outbounds'] if o.get('tag') == 'ur-out')
        out['server'] = u.hostname
        out['server_port'] = u.port
        out.setdefault('tls', {})['server_name'] = u.hostname
        (BASE / 'config.json').write_text(json.dumps(cfg, indent=2) + '\n')
        (BASE / 'config.json').chmod(0o600)
        URL_F.write_text(url + '\n'); URL_F.chmod(0o600)
        sel = {'provider_client_id': pid, 'country': cand.get('country'), 'city': cand.get('city'),
               'asn': cand.get('asn'), 'proxy_id': pcr.get('proxy_id'), 'client_id': res.get('client_id'),
               'proxy_host': pcr.get('proxy_host'), 'https_proxy_port': pcr.get('https_proxy_port'),
               'selected_at': time.strftime('%Y-%m-%d')}
        SEL_F.write_text(json.dumps(sel, ensure_ascii=False, indent=2) + '\n'); SEL_F.chmod(0o600)
        if subprocess.run([SING_BOX, 'check', '-c', str(BASE / 'config.json')], capture_output=True).returncode != 0:
            log('  sing-box check failed after writing config; ABORT')
            return False
        subprocess.run(['systemctl', '--user', 'restart', 'ur-lan-proxy.service'], capture_output=True)
        st.setdefault('switches', []).append(now()); st['last_switch_ts'] = now()
        st['rounds'] = []
        log(f"APPLY-SWITCH ok -> {cand.get('country')} {pid[:8]} ({cand.get('city')}, {cand.get('asn')}) in {now()-t0}s")
        return True
    log('APPLY-SWITCH failed: no candidate worked')
    return False

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--apply', action='store_true', help='really switch (default: dry-run)')
    ap.add_argument('--once', action='store_true', help='run one probe round and exit (default behavior)')
    args = ap.parse_args()

    url = proxy_url()
    st = load_state()
    if subprocess.run(['systemctl', '--user', 'is-active', '--quiet', 'ur-lan-proxy.service']).returncode != 0:
        log('service_down: ur-lan-proxy.service not active; skip provider decision')
        save_state(st)
        print(json.dumps({'service_active': False, 'trigger': None, 'dry_run': not args.apply}))
        return
    # 1) actual path via local sing-box (what LAN devices experience)
    probes = [probe(SERVICE_PROXY) for _ in range(PROBES_PER_ROUND)]
    # 2) one direct probe to the proxy URL: only a 502/503 counts as a definite dead provider
    direct = probe(url)
    direct_dead = direct['kind'] == 'dead'
    st.setdefault('rounds', []).append({'ts': now(), 'probes': probes, 'direct_dead': direct_dead})
    kinds = [p['kind'] for p in probes]
    secs = [p['sec'] for p in probes]
    log(f"round {kinds} secs={secs} direct={direct['kind']}")

    reason, cooled = evaluate(st)
    sel = json.loads(SEL_F.read_text()) if SEL_F.exists() else {}
    queue = candidate_queue(sel.get('provider_client_id'))
    if reason:
        if cooled:
            log(f"would switch ({reason}) but cooling down; not switching")
        else:
            nxt = ', '.join(f"{c['country']}:{c['provider_client_id'][:8]}" for c in queue[:MAX_ATTEMPTS_PER_SWITCH])
            log(f"WOULD-SWITCH reason={reason} candidates=[{nxt}]")
            if args.apply:
                apply_switch(st, sel, reason, queue)
    save_state(st)
    print(json.dumps({'kinds': kinds, 'secs': secs, 'direct': direct['kind'], 'direct_dead': direct_dead, 'trigger': reason, 'dry_run': not args.apply,
                      'candidates': [c['provider_client_id'] for c in queue[:MAX_ATTEMPTS_PER_SWITCH]]}, ensure_ascii=False))

if __name__ == '__main__':
    main()
