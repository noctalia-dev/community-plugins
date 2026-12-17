"""Read-only data adapter. Only normalized display fields leave this process."""
from datetime import datetime
import json
from pathlib import Path
import re
import subprocess
import shutil
import sys
import time


def query(argv, timeout=2):
    try:
        return json.loads(subprocess.check_output(argv, timeout=timeout, stderr=subprocess.DEVNULL))
    except (OSError, ValueError, subprocess.SubprocessError):
        return {}


def stamp(value):
    try:
        date = datetime.fromisoformat(value)
        return int(date.timestamp()) if date.tzinfo else 0
    except (ValueError, TypeError, OverflowError, OSError):
        return 0


def quota(data, now):
    if not isinstance(data, dict) or data.get('provider') != 'openai-codex':
        return {}
    fetched = stamp(data.get('fetched_at'))
    if not -5 <= now - fetched <= 180 or data.get('unavailable_reason'):
        return {}
    out = {}
    windows = data.get('windows')
    if not isinstance(windows, (list, tuple)):
        return {}
    for w in windows:
        if not isinstance(w, dict):
            continue
        label = str(w.get('label')).lower()
        left_at = stamp(w.get('resets_at'))
        used = w.get('used_percent')
        if label not in ('session', 'weekly') or left_at <= now:
            continue
        if type(used) not in (float, int) or not 0 <= used <= 100:
            continue
        local = datetime.fromtimestamp(left_at)
        out[label] = dict(left=100-used, until=left_at, reset=local.strftime('%d.%m  %H:%M'))
    if out:
        out['expires'] = fetched + 180
        plan = data.get('plan')
        out['plan'] = plan if isinstance(plan,str) and re.fullmatch(r'[A-Za-z0-9 +.-]{1,20}',plan) else ''
    return out


def subscription():
    data = query([shutil.which('hermes') or Path.home()/'.local/bin/hermes', 'usage', '--provider', 'openai-codex', '--json'], 14)
    return quota(data, time.time())


GIB = 1024**3


def disk(mount):
    import os
    try:
        v = os.statvfs(mount)
        return f'{v.f_bavail*v.f_frsize/GIB:.0f} / {v.f_blocks*v.f_frsize/GIB:.0f} GiB'
    except OSError:
        return '—'


def memory(used, total):
    if not total:
        return '—'
    unit, scale = ('MiB', 1024**2) if total < GIB else ('GiB', GIB)
    value = f'{used/scale:.1f}' if used is not None else '—'
    return f'{value} / {total/scale:.0f} {unit}'


def system():
    rows = query(['fastfetch', '-c', Path(__file__).with_name('system.json'), '--format', 'json'])
    if not isinstance(rows, list):
        return {}
    info = {r.get('type'): r['result'] for r in rows if isinstance(r, dict) and r.get('result')}
    if not info:
        return {}
    ram = info.get('Memory', {})
    modules = [m for m in info.get('PhysicalMemory', []) if m.get('installed')]
    total = sum(m.get('size') or 0 for m in modules) or ram.get('total')
    cpu = info.get('CPU', {})
    cores = cpu.get('cores', {})
    kernel = info.get('Kernel', {})
    graphics = info.get('GPU', [])
    gpu = next((g for g in graphics if g.get('type')=='Discrete'), next(iter(graphics), {}))
    mem = gpu.get('memory', {}).get('dedicated', {})
    integrated = next((g for g in graphics if g is not gpu and g.get('type')=='Integrated'), {})
    shared = integrated.get('memory', {}).get('dedicated', {}).get('total')
    extra = integrated.get('name', '') + (f'  ·  {shared//2**20} MiB' if shared else '')
    ms = info.get('Uptime', {}).get('uptime')
    up = f'{ms//3600000}h {ms//60000%60:02}m' if ms is not None else '—'
    root, home = disk('/'), disk(Path.home())
    return dict(os=info.get('OS',{}).get('prettyName','Linux'),
                arch=kernel.get('architecture','—'), kernel=kernel.get('release','—'), uptime=up,
                cpu=cpu.get('cpu','—'), cores=f"{cores.get('physical','—')}C / {cores.get('logical','—')}T",
                gpu=gpu.get('name','—'), igpu=extra, vram=memory(mem.get('used'),mem.get('total')),
                ram=memory(ram.get('used'),total), ddr=modules[0].get('type','') if modules else '',
                root=root, home=home if home != root else '')


if __name__ == '__main__':
    data = subscription() if sys.argv[1] == 'quota' else system()
    print(json.dumps(data, ensure_ascii=False))
