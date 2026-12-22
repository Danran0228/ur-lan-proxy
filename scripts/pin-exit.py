#!/usr/bin/env python3
"""把选定的 URnetwork provider 钉住为固定出口，写入 config.json / url.txt / selected-exit.json。

用法:
  pin-exit.py [--provider-id <provider_client_id>]

不传 --provider-id 时从 select-results.json 里选存活候选中排序第一的
（最小延迟、同延迟取更高下载速度）。会在钉住前删除当前 active client
（免费档同时只能有 1 个 active proxy）。不打印令牌。
"""
import argparse, json, os, pathlib, subprocess, sys, time, urllib.parse, urllib.request, urllib.error

BASE = pathlib.Path(os.environ.get('UR_LAN_PROXY_DIR') or (pathlib.Path.home() / '.config/ur-lan-proxy'))
API = 'https://api.bringyour.com'


def conf_value(name, default=''):
    try:
        for line in (BASE / 'install.conf').read_text().splitlines():
            line = line.strip()
            if line.startswith(name + '='):
                return line.split('=', 1)[1].strip().strip('"').strip("'")
    except Exception:
        pass
    return default


SING_BOX = conf_value('SING_BOX', '/usr/bin/sing-box')


def api_key():
    p = BASE / 'api-key.txt'
    if not p.exists() or not p.read_text().strip():
        sys.exit(f'缺少 API key: {p}')
    return p.read_text().strip()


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
        return {'_error': str(e)[:200]}


def score(r):
    lats = [x for x in (r.get('lat_ms') or []) if x is not None]
    return (min(lats) if lats else 99999, -(r.get('dl_mbps') or 0))


def pick_from_results():
    p = BASE / 'select-results.json'
    if not p.exists():
        sys.exit(f'没有 {p}；请先运行 select-exit.py 或直接传 --provider-id')
    try:
        res = json.loads(p.read_text())
    except Exception as e:
        sys.exit(f'读取 {p} 失败: {e}')
    alive = [r for r in res if r.get('exit_ip') and r.get('client_id')]
    if not alive:
        sys.exit('select-results.json 中没有存活候选')
    alive.sort(key=score)
    return alive[0]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--provider-id', default='')
    args = ap.parse_args()

    tpl_path = BASE / 'config.template.json'
    if not tpl_path.exists():
        sys.exit(f'缺少模板 {tpl_path}（由 install.sh 生成）')
    tpl_text = tpl_path.read_text()

    if args.provider_id:
        choice = {'client_id': args.provider_id}
    else:
        choice = pick_from_results()
    pid = choice['client_id']
    print(f'选中 provider: {choice.get("country", "?")} {choice.get("city", "")} {choice.get("asn_org", "")} {pid[:8]}')

    # 免费档同时只能有 1 个 active proxy：先移除现有 client
    r = api('/network/proxies', None, 'GET')
    if r.get('error') or r.get('_http'):
        sys.exit(f"查询现有代理失败: {r.get('error') or r.get('_http')}")
    for c in (r.get('proxies') or r.get('clients') or []):
        cid = c.get('client_id')
        rr = api('/network/remove-client', {'client_id': cid})
        print(f"  移除旧 client {str(cid)[:8]} ok={not (rr.get('error') or rr.get('_http'))}")

    res = api('/network/auth-client', {'proxy_config': {'initial_device_state': {'location': {'connect_location_id': {'client_id': pid}}}}})
    pcr = res.get('proxy_config_result')
    if res.get('error') or res.get('_http') or not pcr:
        sys.exit(f"钉住失败: {res.get('error') or res.get('_error') or res.get('_http') or 'no proxy_config_result'}")
    url = pcr['https_proxy_url']
    u = urllib.parse.urlparse(url)
    if not u.hostname or not u.port:
        sys.exit('https_proxy_url 解析失败')

    cfg_text = (tpl_text
                .replace('__SERVER__', u.hostname)
                .replace('__SERVER_PORT__', str(u.port)))
    try:
        cfg = json.loads(cfg_text)
    except Exception as e:
        sys.exit(f'渲染 config 模板失败: {e}')
    out = next(o for o in cfg['outbounds'] if o.get('tag') == 'ur-out')
    out['server'] = u.hostname
    out['server_port'] = u.port
    out.setdefault('tls', {})['server_name'] = u.hostname

    cfg_path = BASE / 'config.json'
    cfg_path.write_text(json.dumps(cfg, indent=2) + '\n')
    cfg_path.chmod(0o600)
    url_path = BASE / 'url.txt'
    url_path.write_text(url + '\n')
    url_path.chmod(0o600)
    sel = {
        'provider_client_id': pid,
        'country': choice.get('country'),
        'city': choice.get('city'),
        'asn': choice.get('asn_org'),
        'proxy_id': pcr.get('proxy_id'),
        'client_id': res.get('client_id') or pcr.get('client_id'),
        'proxy_host': pcr.get('proxy_host'),
        'https_proxy_port': pcr.get('https_proxy_port'),
        'selected_at': time.strftime('%Y-%m-%d'),
    }
    sel_path = BASE / 'selected-exit.json'
    sel_path.write_text(json.dumps(sel, ensure_ascii=False, indent=2) + '\n')
    sel_path.chmod(0o600)

    chk = subprocess.run([SING_BOX, 'check', '-c', str(cfg_path)], capture_output=True, text=True)
    if chk.returncode != 0:
        sys.exit('sing-box check 失败: ' + (chk.stderr or chk.stdout)[:300])
    subprocess.run(['systemctl', '--user', 'restart', 'ur-lan-proxy.service'], capture_output=True)
    print(f'已写入 {cfg_path}、{url_path}、{sel_path}，并重启 ur-lan-proxy.service（出口 {pcr.get("proxy_host")}:{pcr.get("https_proxy_port")}）')


if __name__ == '__main__':
    main()
