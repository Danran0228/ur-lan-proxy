#!/usr/bin/env python3
"""管理 ur-lan-proxy 的 custom-cn 自定义分流规则集（source 模式）。

用法:
  custom-cn.py list [--type TYPE]
  custom-cn.py find <value>
  custom-cn.py test <domain|ip>
  custom-cn.py add <type> <value>
  custom-cn.py edit|modify <type> <old> <new>
  custom-cn.py delete|rm|remove <type> <value>
类型 type: domain | domain_suffix | domain_keyword | ip_cidr
写操作会自动 sing-box check -c config.json（失败回滚原 JSON）并重启本机服务。
"""
import argparse
import ipaddress
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
from pathlib import Path

TYPES = ('domain', 'domain_suffix', 'domain_keyword', 'ip_cidr')
BASE = Path(os.environ.get('UR_LAN_PROXY_DIR') or (Path.home() / '.config/ur-lan-proxy'))
DATA = BASE / 'rule-sets' / 'custom-cn.json'
CONFIG = BASE / 'config.json'


def eprint(*args):
    print(*args, file=sys.stderr)


def die(msg, code=1):
    eprint(msg)
    raise SystemExit(code)


def find_sing_box():
    """按 install.conf、环境变量、PATH、/usr/bin 的顺序查找 sing-box。"""
    conf = BASE / 'install.conf'
    if conf.is_file():
        try:
            for line in conf.read_text(encoding='utf-8-sig').splitlines():
                line = line.strip()
                if line.startswith('SING_BOX='):
                    val = line[len('SING_BOX='):].strip().strip('"').strip("'")
                    if val:
                        return val
        except OSError:
            pass
    env_sb = os.environ.get('SING_BOX')
    if env_sb:
        return env_sb
    found = shutil.which('sing-box')
    if found:
        return found
    if os.access('/usr/bin/sing-box', os.X_OK):
        return '/usr/bin/sing-box'
    return 'sing-box'


def validate_type(value):
    t = (value or '').strip().lower()
    if t not in TYPES:
        die(f"不支持的类型: {value}（可选: {', '.join(TYPES)}）")
    return t


def normalize_value(kind, value):
    s = (value or '').strip()
    if kind == 'ip_cidr':
        try:
            return str(ipaddress.ip_network(s, strict=False))
        except ValueError as e:
            raise ValueError(f"无效的 ip_cidr: {value!r} ({e})") from None
    s = s.rstrip('.').lower()
    if not s:
        raise ValueError(f"无效的 {kind} 值: {value!r}（不能为空）")
    if any(ch.isspace() for ch in s):
        raise ValueError(f"无效的 {kind} 值: {value!r}（不能包含空白）")
    return s


def normalize_or_die(kind, value):
    try:
        return normalize_value(kind, value)
    except ValueError as e:
        die(str(e))


def canonical_existing(kind, value):
    if not isinstance(value, str):
        return None
    try:
        return normalize_value(kind, value)
    except ValueError:
        return None


def load_data(require_exists=False):
    """返回 (data, existed)。不存在时返回空结构；require_exists 时由调用方处理。"""
    if not DATA.exists():
        return {'version': 1, 'rules': []}, False
    try:
        text = DATA.read_bytes().decode('utf-8-sig')
        data = json.loads(text)
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as e:
        die(f"读取 {DATA} 失败: {e}")
    if not isinstance(data, dict):
        die(f"{DATA} 格式错误：顶层必须是 JSON 对象")
    if 'rules' not in data or data['rules'] is None:
        data['rules'] = []
    if not isinstance(data['rules'], list):
        die(f"{DATA} 格式错误：rules 必须是数组")
    for i, rule in enumerate(data['rules']):
        if not isinstance(rule, dict):
            die(f"{DATA} 格式错误：rules[{i}] 必须是对象")
    return data, True


def iter_entries(data, only_type=None):
    for rule in data['rules']:
        for key, vals in rule.items():
            if key not in TYPES:
                continue
            if only_type is not None and key != only_type:
                continue
            if isinstance(vals, list):
                for val in vals:
                    yield key, val
            elif isinstance(vals, str):
                yield key, vals


def atomic_write_bytes(path, payload, mode):
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix='.' + path.name + '.', dir=str(path.parent))
    try:
        with os.fdopen(fd, 'wb') as f:
            f.write(payload)
            f.flush()
            os.fsync(f.fileno())
        os.chmod(tmp, mode)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def restore_file(orig_bytes, orig_mode):
    if orig_bytes is None:
        try:
            DATA.unlink()
        except FileNotFoundError:
            pass
        return
    atomic_write_bytes(DATA, orig_bytes, orig_mode)


def save_and_apply(data, existed, success_message):
    data['version'] = 1
    try:
        text = json.dumps(data, ensure_ascii=False, indent=2) + '\n'
    except (TypeError, ValueError) as e:
        die(f"序列化 custom-cn.json 失败: {e}")
    orig_bytes = DATA.read_bytes() if existed else None
    orig_mode = stat.S_IMODE(DATA.stat().st_mode) if existed else 0o644
    try:
        atomic_write_bytes(DATA, text.encode('utf-8'), orig_mode)
    except OSError as e:
        die(f"写入 {DATA} 失败: {e}")

    if not CONFIG.is_file():
        print(success_message)
        print(f"未找到 {CONFIG}，跳过 sing-box check 与重启")
        return 0

    sing_box = find_sing_box()
    try:
        chk = subprocess.run([sing_box, 'check', '-c', str(CONFIG)],
                             capture_output=True, text=True, timeout=60)
    except (OSError, subprocess.TimeoutExpired) as e:
        restore_file(orig_bytes, orig_mode)
        die(f"sing-box check 执行失败 ({sing_box}): {e}\n已恢复原 custom-cn.json")

    if chk.returncode != 0:
        restore_file(orig_bytes, orig_mode)
        msg = ((chk.stderr or '') + ' ' + (chk.stdout or '')).strip()
        if len(msg) > 400:
            msg = msg[:400]
        if not msg:
            msg = f'exit code {chk.returncode}'
        die(f"sing-box check 失败：{msg}\n已恢复原 custom-cn.json")

    print(success_message)
    try:
        restart = subprocess.run(['systemctl', '--user', 'restart', 'ur-lan-proxy.service'],
                                 capture_output=True, text=True, timeout=30)
        if restart.returncode != 0:
            msg = ((restart.stderr or '') + ' ' + (restart.stdout or '')).strip()
            if len(msg) > 300:
                msg = msg[:300]
            die(f"配置已保存，但重启服务失败：{msg}\n"
                "请手动执行：systemctl --user restart ur-lan-proxy.service")
    except (OSError, subprocess.TimeoutExpired) as e:
        die(f"配置已保存，但重启服务失败：{e}\n"
            "请手动执行：systemctl --user restart ur-lan-proxy.service")
    print('已通过 sing-box check，并已重启 ur-lan-proxy.service')
    return 0


def cmd_list(args):
    only_type = validate_type(args.type) if args.type else None
    data, _ = load_data()
    entries = list(iter_entries(data, only_type))
    if not entries:
        if only_type:
            print(f"custom-cn 中没有 {only_type} 类型的条目")
        else:
            print('custom-cn 为空')
        return 0
    for i, (kind, val) in enumerate(entries, 1):
        print(f"{i}. {kind}: {val}")
    return 0


def cmd_find(args):
    query = (args.value or '').strip()
    if not query:
        die('查询值不能为空')
    needle = query.lower()
    data, _ = load_data()
    found = False
    for kind, val in iter_entries(data):
        if needle in str(val).lower():
            print(f"{kind}: {val}")
            found = True
    if not found:
        print(f'未找到包含 "{query}" 的条目')
    return 0


def cmd_test(args):
    target = (args.target or '').strip()
    if not target:
        die('测试目标不能为空')
    if not DATA.is_file():
        die(f"规则集文件不存在: {DATA}")
    sing_box = find_sing_box()
    try:
        p = subprocess.run([sing_box, 'rule-set', 'match', '-f', 'source', str(DATA), target],
                           capture_output=True, text=True, timeout=30)
    except (OSError, subprocess.TimeoutExpired) as e:
        die(f"执行 sing-box rule-set match 失败 ({sing_box}): {e}")
    if p.returncode != 0:
        msg = ((p.stderr or '') + ' ' + (p.stdout or '')).strip()
        if len(msg) > 400:
            msg = msg[:400]
        die(f"sing-box rule-set match 失败：{msg}")
    # sing-box 的 match 结果可能写到 stderr（1.14 实测），两者合并判断（exit 0 时非空即命中）
    matched = ((p.stdout or '') + (p.stderr or '')).strip()
    if matched:
        print(f'命中: {target}')
        return 0
    print(f'未命中: {target}')
    return 1


def cmd_add(args):
    kind = validate_type(args.type)
    value = normalize_or_die(kind, args.value)
    data, existed = load_data()
    rules = data['rules']

    for rule in rules:
        vals = rule.get(kind)
        if isinstance(vals, list):
            for old in vals:
                if canonical_existing(kind, old) == value:
                    print(f"已存在: {kind} {value}（未修改）")
                    return 0
        elif isinstance(vals, str) and canonical_existing(kind, vals) == value:
            print(f"已存在: {kind} {value}（未修改）")
            return 0

    target_rule = None
    for rule in rules:
        if kind in rule:
            if isinstance(rule[kind], list):
                target_rule = rule
                break
            if isinstance(rule[kind], str):
                rule[kind] = [rule[kind]]
                target_rule = rule
                break
            die(f"{DATA} 格式错误：{kind} 必须是数组")

    if target_rule is not None:
        target_rule[kind].append(value)
    else:
        rules.append({kind: [value]})
    return save_and_apply(data, existed, f"已添加: {kind} {value}")


def cmd_edit(args):
    kind = validate_type(args.type)
    old_value = normalize_or_die(kind, args.old)
    new_value = normalize_or_die(kind, args.new)
    data, existed = load_data()
    rules = data['rules']

    found = None
    for rule in rules:
        vals = rule.get(kind)
        if isinstance(vals, list):
            for idx, old in enumerate(vals):
                if canonical_existing(kind, old) == old_value:
                    found = (rule, vals, idx)
                    break
        elif isinstance(vals, str) and canonical_existing(kind, vals) == old_value:
            found = (rule, None, None)
            break
        if found:
            break
    if not found:
        die(f"未找到: {kind} {args.old}")

    if new_value == old_value:
        print(f"no-op: {kind} {old_value}（值未变化）")
        return 0

    for rule in rules:
        vals = rule.get(kind)
        if isinstance(vals, list):
            for old in vals:
                if canonical_existing(kind, old) == new_value:
                    die(f"已存在: {kind} {new_value}（未修改）")

    rule, vals, idx = found
    if vals is None:
        rule[kind] = [new_value]
    else:
        vals[idx] = new_value
    return save_and_apply(data, existed, f"已修改: {kind} {old_value} -> {new_value}")


def cmd_delete(args):
    kind = validate_type(args.type)
    value = normalize_or_die(kind, args.value)
    data, existed = load_data()
    if not existed:
        die(f"未找到: {kind} {value}")
    rules = data['rules']
    removed = 0
    for rule in rules:
        vals = rule.get(kind)
        if isinstance(vals, list):
            kept = []
            for old in vals:
                if canonical_existing(kind, old) == value:
                    removed += 1
                else:
                    kept.append(old)
            if len(kept) != len(vals):
                rule[kind] = kept
        elif isinstance(vals, str) and canonical_existing(kind, vals) == value:
            removed += 1
            del rule[kind]
    if removed == 0:
        die(f"未找到: {kind} {value}")

    cleaned = []
    for rule in rules:
        for key in list(rule.keys()):
            if key in TYPES and isinstance(rule[key], list) and len(rule[key]) == 0:
                del rule[key]
        if rule:
            cleaned.append(rule)
    data['rules'] = cleaned
    return save_and_apply(data, existed, f"已删除: {kind} {value}")


def build_parser():
    ap = argparse.ArgumentParser(
        prog='custom-cn.py',
        description='管理 custom-cn 自定义分流规则集（source 模式）',
        epilog=f"数据文件: {DATA}；类型: {', '.join(TYPES)}",
    )
    sub = ap.add_subparsers(dest='command', metavar='<command>')
    sub.required = True

    p_list = sub.add_parser('list', help='列出全部或某类型条目')
    p_list.add_argument('--type', metavar='TYPE', help='只列出指定类型')
    p_list.set_defaults(func=cmd_list)

    p_find = sub.add_parser('find', help='按子串（不区分大小写）查询条目')
    p_find.add_argument('value', help='要查询的值')
    p_find.set_defaults(func=cmd_find)

    p_test = sub.add_parser('test', help='用 sing-box 检查域名/IP 是否命中 custom-cn')
    p_test.add_argument('target', help='域名或 IP')
    p_test.set_defaults(func=cmd_test)

    p_add = sub.add_parser('add', help='新增条目')
    p_add.add_argument('type', help='domain | domain_suffix | domain_keyword | ip_cidr')
    p_add.add_argument('value', help='条目值')
    p_add.set_defaults(func=cmd_add)

    for name in ('edit', 'modify'):
        p_edit = sub.add_parser(name, help='修改同类型下的条目')
        if name == 'modify':
            p_edit.add_argument('type', help=argparse.SUPPRESS)
            p_edit.add_argument('old', help=argparse.SUPPRESS)
            p_edit.add_argument('new', help=argparse.SUPPRESS)
        else:
            p_edit.add_argument('type', help='domain | domain_suffix | domain_keyword | ip_cidr')
            p_edit.add_argument('old', help='旧值')
            p_edit.add_argument('new', help='新值')
        p_edit.set_defaults(func=cmd_edit)

    for name in ('delete', 'rm', 'remove'):
        p_del = sub.add_parser(name, help='删除条目')
        if name == 'delete':
            p_del.add_argument('type', help='domain | domain_suffix | domain_keyword | ip_cidr')
            p_del.add_argument('value', help='条目值')
        else:
            p_del.add_argument('type', help=argparse.SUPPRESS)
            p_del.add_argument('value', help=argparse.SUPPRESS)
        p_del.set_defaults(func=cmd_delete)

    return ap


def main(argv=None):
    args = build_parser().parse_args(argv)
    return args.func(args)


if __name__ == '__main__':
    try:
        sys.exit(main())
    except BrokenPipeError:
        sys.exit(0)
