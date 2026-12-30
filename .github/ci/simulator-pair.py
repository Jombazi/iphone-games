#!/usr/bin/env python3
"""Print the IDs of a paired iPhone and Watch simulator, pairing two if needed."""

import json, subprocess
def sim(*a): return subprocess.run(['xcrun', 'simctl', *a], capture_output=True, text=True, check=True).stdout
devices = {d['udid']: (d, r) for r, ds in json.loads(sim('list', 'devices', 'available', '-j'))['devices'].items() for d in ds}
pairs = [(p['phone']['udid'], p['watch']['udid']) for p in json.loads(sim('list', 'pairs', '-j'))['pairs'].values()]
pairs = [p for p in pairs if p[0] in devices and p[1] in devices]
if not pairs:
    phones = [u for u, (d, r) in devices.items() if 'iOS' in r and d['name'].startswith('iPhone')]
    watches = [u for u, (d, r) in devices.items() if 'watchOS' in r]
    sim('pair', watches[0], phones[0]); pairs = [(phones[0], watches[0])]
print(*pairs[0])
