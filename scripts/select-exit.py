#!/usr/bin/env python3
"""Benchmark pinned URnetwork providers (JP/KR/TW/SG) and save results.

Usage: select-exit.py [--top-per-country N] [--countries JP,KR,TW,SG] [--pace 13]
Creates a pinned proxy per candidate via the URnetwork API, measures it with curl,
removes it, and saves results to select-results.json (best first).
Location ids for the countries are looked up from the public /network/provider-locations API.
Never prints tokens/keys.
"""
import argparse, json, os, pathlib, subprocess, sys, time, urllib.request, urllib.error

BASE = pathlib.Path(os.environ.get('UR_LAN_PROXY_DIR') or (pathlib.Path.home() / '.config/ur-lan-proxy'))
API = 'https://api.bringyour.com'

def key():
    return (BASE / 'api-key.txt').read_text().strip()

def api(path, body=None, method='POST', timeout=30):
    req = urllib.request.Request(API + path, method=method)
    req.add_header('Content-Type', 'application/json')
    req.add_header('Authorization', 'Bearer ' + key())
    data = json.dumps(body).encode() if body is not None else None
    try:
        with urllib.request.urlopen(req, data=data, timeout=timeout) as r:
            return json.loads(r.read().decode())
    except urllib.error.HTTPError as e:
        try:
            return {'_http': e.code, **json.loads(e.read().decode())}
        except Exception:
            return {'_http': e.code}
    except Exception as e:
        return {'_error': str(e)[:200]}

def country_locations():
    """country code (upper) -> location_id from the public provider-locations list."""
    r = api('/network/provider-locations', None, 'GET')
    out = {}
    for loc in (r.get('locations') or []):
        cc = (loc.get('country_code') or '').upper()
        if loc.get('location_type') == 'country' and cc and loc.get('location_id'):
            out[cc] = loc['location_id']
    return out

def active_clients():
    r = api('/network/proxies', None, 'GET')
    return r.get('proxies') or r.get('clients') or []

def remove_client(cid):
    for _ in range(3):
        r = api('/network/remove-client', {'client_id': cid})
        if not r.get('error') and not r.get('_http'):
            return True
        time.sleep(2)
    return False

def balance():
    """Return today's traffic balance display line; never raises."""
    try:
        r = api('/subscription/balance', None, 'GET')
        if not isinstance(r, dict) or r.get('_http') or r.get('_error') or r.get('error'):
            return 'balance: unknown'
        start = r.get('start_balance_byte_count')
        rem = r.get('balance_byte_count')
        if start is None or rem is None:
            return 'balance: unknown'
        start_gib = float(start) / (1024 ** 3)
        rem_gib = float(rem) / (1024 ** 3)
        label = r.get('plan_label') or 'Unknown'
        return f'balance: {rem_gib:.2f} / {start_gib:.2f} GiB left ({label})'
    except Exception:
        return 'balance: unknown'

def curl(url, target, max_time, extra=()):
    cmd = ['curl', '-4', '-sS', '-m', str(max_time), '-x', url,
           '-w', '\n__STATS__ %{http_code} %{time_total} %{size_download} %{speed_download}']
    cmd += list(extra) + [target]
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=max_time + 6)
    except subprocess.TimeoutExpired:
        return None, 'timeout'
    out = p.stdout or ''
    if '__STATS__' not in out:
        return None, (p.stderr or 'no output').strip()[:160]
    body, stats = out.rsplit('\n__STATS__ ', 1)
    parts = stats.split()
    try:
        code = int(parts[0]); total = float(parts[1]); size = float(parts[2]); speed = float(parts[3])
    except Exception:
        return None, 'bad stats: ' + stats[:80]
    return {'body': body, 'code': code, 'total': total, 'size': size, 'speed': speed}, None

def probe(url):
    rec = {}
    st, err = curl(url, 'https://api.bringyour.com/my-ip-info', 18)
    if err or st['code'] != 200:
        rec['error'] = err or f"HTTP {st['code']}"
        return rec
    try:
        d = json.loads(st['body'])
        info = d.get('info', {})
        loc = info.get('location', {})
        rec['exit_ip'] = info.get('ip')
        rec['city'] = loc.get('city')
        rec['country'] = (loc.get('country') or {}).get('code')
        rec['asn_org'] = (info.get('asn') or {}).get('organization')
        rec['connected'] = d.get('connected_to_network')
    except Exception as e:
        rec['error'] = 'parse: ' + str(e)[:120]
        return rec
    # latency: 2 tries
    lats = []
    for _ in range(2):
        st, err = curl(url, 'https://www.gstatic.com/generate_204', 12)
        if not err and st['code'] == 204:
            lats.append(round(st['total'] * 1000))
        else:
            lats.append(None)
    rec['lat_ms'] = lats
    # 3 MB download
    st, err = curl(url, 'https://speed.cloudflare.com/__down?bytes=3000000', 30)
    if not err and st['code'] in (200, 206) and st['size'] > 0:
        rec['dl_mbps'] = round(st['speed'] * 8 / 1e6, 2)
        rec['dl_size'] = int(st['size'])
    else:
        rec['dl_mbps'] = None
    return rec

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--top-per-country', type=int, default=2)
    ap.add_argument('--countries', default='JP,KR,TW,SG')
    ap.add_argument('--pace', type=float, default=13.0)
    args = ap.parse_args()

    countries = [c.strip().upper() for c in args.countries.split(',') if c.strip()]
    locs = country_locations()
    missing = [c for c in countries if c not in locs]
    if missing:
        sys.exit(f'no location id for: {",".join(missing)}; available: {",".join(sorted(locs))}')
    cands = []
    for cc in countries:
        r = api('/network/find-providers2', {'specs': [{'location_id': locs[cc]}], 'count': 30,
                                             'rank_mode': 'quality', 'ip_family': 'v4-capable'})
        provs = r.get('providers') or []
        provs.sort(key=lambda p: (0 if p.get('tier') is None else p.get('tier'),
                                  -(p.get('estimated_bytes_per_second') or 0)))
        for p in provs[:args.top_per_country]:
            cands.append({'country': cc, 'client_id': p['client_id'], 'tier': p.get('tier'),
                          'est_bps': p.get('estimated_bytes_per_second')})
    print(f'candidates: {len(cands)}', flush=True)
    print(balance(), flush=True)

    # 免费档每账号只允许 1 个 active proxy：测速前先移除现有 client 腾出名额
    # （否则 auth-client 会报 client_limit_exceeded，全部候选 CREATE-FAIL）
    existing = active_clients()
    if existing:
        for p in existing:
            cid0 = p.get('client_id')
            ok0 = remove_client(cid0) if cid0 else False
            print(f'removing existing active client {str(cid0)[:8]} ok={ok0}', flush=True)

    out_path = BASE / 'select-results.json'
    results = []
    last_create = 0.0
    for i, cand in enumerate(cands, 1):
        wait = args.pace - (time.time() - last_create)
        if wait > 0:
            time.sleep(wait)
        res = api('/network/auth-client', {'proxy_config': {'initial_device_state': {'location': {'connect_location_id': {'client_id': cand['client_id']}}}}})
        last_create = time.time()
        if res.get('error') or res.get('_http') or not res.get('proxy_config_result'):
            msg = res.get('error') or res.get('_error') or res.get('_http') or 'no proxy_config_result'
            rec = {**cand, 'error': 'create: ' + str(msg)[:200]}
            results.append(rec)
            print(f"[{i}/{len(cands)}] {cand['country']} {cand['client_id'][:8]} CREATE-FAIL {str(msg)[:120]}", flush=True)
            json.dump(results, open(out_path, 'w'), indent=2, ensure_ascii=False)
            continue
        pcr = res['proxy_config_result']
        url = pcr['https_proxy_url']
        cid = res.get('client_id') or pcr.get('client_id')
        rec = {**cand, 'pcr': {k: pcr.get(k) for k in ('proxy_host', 'https_proxy_port', 'http_proxy_port', 'proxy_id')}}
        try:
            rec.update(probe(url))
        finally:
            ok = remove_client(cid)
            rec['removed'] = ok
        results.append(rec)
        ok_tag = 'OK' if rec.get('exit_ip') else 'FAIL'
        print(f"[{i}/{len(cands)}] {cand['country']} {cand['client_id'][:8]} {ok_tag} "
              f"{rec.get('city')} {rec.get('asn_org')} lat={rec.get('lat_ms')} mbps={rec.get('dl_mbps')} err={rec.get('error')}", flush=True)
        json.dump(results, open(out_path, 'w'), indent=2, ensure_ascii=False)

    alive = [r for r in results if r.get('exit_ip')]
    alive.sort(key=lambda r: (min([x for x in (r.get('lat_ms') or []) if x is not None] or [99999]),
                              -(r.get('dl_mbps') or 0)))
    json.dump(results, open(out_path, 'w'), indent=2, ensure_ascii=False)
    print('\n=== SUMMARY alive:', len(alive), '/', len(results))
    for r in alive:
        print(' ', r['country'], r['client_id'], r.get('city'), r.get('asn_org'), 'lat', r.get('lat_ms'), 'mbps', r.get('dl_mbps'))

if __name__ == '__main__':
    main()
