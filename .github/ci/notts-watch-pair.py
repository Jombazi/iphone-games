#!/usr/bin/env python3
"""Notts on a paired iPhone and Watch simulator: every change must reach the other side."""
import json
import os
import subprocess
import sys
import time
from pathlib import Path

phone, watch, app, shots = sys.argv[1:]
wapp = app + '.watchkitapp'


def sim(*args, check=True):
    return subprocess.run(['xcrun', 'simctl', *args], capture_output=True, text=True, check=check, timeout=120).stdout.strip()


def data(device, bundle): return Path(sim('get_app_container', device, bundle, 'data'))
def step(device, bundle, name): (data(device, bundle) / 'tmp').mkdir(exist_ok=True); (data(device, bundle) / 'tmp' / name).touch()
def shot(device, name): sim('io', device, 'screenshot', f'{shots}/{name}.png', check=False)


def load(path):
    try: return json.loads(Path(path).read_text())
    except (FileNotFoundError, ValueError): return {}


def support(name): return load(data(watch, wapp) / 'Library/Application Support' / name)
def titles(): return [n['title'] for n in support('WatchNotes.json').get('notes', [])]
def waiting(): return [n['title'] for n in support('WatchWaiting.json') or []]


def pinned():
    for line in sim('get_app_container', watch, wapp, 'groups').splitlines():
        if line.startswith('group.com.jombazi.notts'):
            return [n['title'] for n in load(Path(line.split(maxsplit=1)[1]) / 'WatchPins.json').get('notes', [])]
    return None


def expect(what, test, seconds):
    start = time.time()
    while time.time() - start < seconds:
        if test(): print(f'ok  {what}: {time.time() - start:.1f} s', flush=True); return
        time.sleep(0.5)
    shot(phone, 'failed-phone'); shot(watch, 'failed-watch')
    print(f'FAILED  {what} after {seconds} s; Watch has {len(titles())} notes, waiting {waiting()}, pins {pinned()}', flush=True)
    for device in (phone, watch):
        print('--- app log', device, flush=True)
        print(sim('spawn', device, 'log', 'show', '--last', '5m', '--style', 'compact', '--predicate',
                  'subsystem == "com.jombazi.nottswatchtest"', check=False)[-3000:])
        print(sim('spawn', device, 'log', 'show', '--last', '3m', '--style', 'compact', '--predicate',
                  'subsystem == "com.apple.wcd"', check=False)[-3000:])
    sys.exit(1)


def applog(device, last='3m'):
    return sim('spawn', device, 'log', 'show', '--last', last, '--style', 'compact', '--predicate', 'subsystem == "com.jombazi.nottswatchtest"', check=False)


def start(device, bundle, *args):
    # The simulator now and then refuses to open an app that has just been closed.
    for _ in range(20):
        done = subprocess.run(['xcrun', 'simctl', 'launch', device, bundle, *args], capture_output=True, text=True, timeout=120)
        if done.returncode == 0: return
        time.sleep(3)
    print(sim('spawn', device, 'log', 'show', '--last', '1m', '--style', 'compact', '--predicate', f'eventMessage CONTAINS "{bundle}"', check=False)[-3000:])
    sys.exit(f'{bundle} did not start: {done.stderr}')


def words(name):
    shot(watch, name)
    done = subprocess.run([os.environ['SCREEN_TEXT'], f'{shots}/{name}.png'], capture_output=True, text=True, timeout=120, check=True)
    return ' '.join(done.stdout.split())


def shows(word, name):
    """The saved file is not enough: the note must be on the Watch's screen, without the app being opened again."""
    end = time.time() + 40
    while True:
        text = words(name)
        if word in text and 'No notes' not in text: print(f'ok  The Watch screen shows "{word}": {text[:160]}', flush=True); return
        if time.time() > end: break
        time.sleep(3)
    start(watch, wapp, '-pairTest'); time.sleep(4)
    print(f'FAILED  The Watch screen does not show "{word}": {text[:300]}\nAfter bringing the app to the front: {words(name + "-front")[:300]}', flush=True)
    sys.exit(1)


def launch():
    # A second attempt starts with an empty vault again.
    subprocess.run(['rm', '-rf', data(phone, app) / 'tmp/PairVault'], check=True)
    start(phone, app, '-nottsUITests', '-pairVault', '-nottsSamples', '-pairTest')
    time.sleep(5)
    start(watch, wapp, '-pairTest')


def listed():
    lines = [l for l in applog(phone, '1m').splitlines() if 'installed ' in l]
    return bool(lines) and 'installed true' in lines[-1]


# After installing, the iPhone simulator's connection service often can't list the Watch apps and then
# delivers nothing to any app. Starting both simulators again clears that. Only this first contact is retried.
print('Load', os.getloadavg(), flush=True)
for attempt in range(1, 5):
    launch()
    end = time.time() + 60
    while time.time() < end and not titles(): time.sleep(1)
    print(f'Start {attempt}: Watch has {len(titles())} notes\n' + '\n'.join(l for l in applog(phone, '2m').splitlines() if 'Watch' in l)[-1200:], flush=True)
    # Without this the iPhone refuses to send anything to a Watch app that is closed.
    end = time.time() + 40
    while titles() and time.time() < end and not listed(): time.sleep(5)
    if titles() and listed(): break
    print('The iPhone simulator does not list the Watch app', flush=True)
    if attempt < 4:
        for device in (watch, phone): sim('shutdown', device, check=False)
        for device in (phone, watch):
            sim('boot', device, check=False)
            subprocess.run(['xcrun', 'simctl', 'bootstatus', device, '-b'], timeout=240, check=True, stdout=subprocess.DEVNULL)
        time.sleep(20)
print(sim('list', 'pairs'), flush=True)
expect('The Watch gets all notes', lambda: len([t for t in titles() if t.startswith('Note ')]) == 150 and 'Heating' in ' '.join(titles()), 300)
shows(max(support('WatchNotes.json')['notes'], key=lambda n: n.get('date') or 0)['title'][:10].strip(), 'pair-list')
step(watch, wapp, 'dictate')
expect('A note made on the Watch is saved on the iPhone and stays on the Watch', lambda: titles().count('Buy bread') == 1 and not waiting(), 180)
shows('Buy bread', 'pair-new')
step(phone, app, 'pin')
expect('A pin reaches the open Watch app', lambda: pinned() and 'Heating' in pinned()[0], 120)
step(phone, app, 'later')
expect('A note made on the iPhone reaches the open Watch app', lambda: 'Added later' in titles(), 120)
shows('Added later', 'pair-later')
shot(watch, 'pair-watch'); shot(phone, 'pair-phone')
sim('terminate', watch, wapp)
time.sleep(3)
step(phone, app, 'closed')
time.sleep(12)
expect('Taking a pin off reaches the Watch while its app is closed', lambda: pinned() == [], 60)
start(watch, wapp, '-pairTest')
expect('Changes made while it was closed arrive when it opens', lambda: 'While closed' in titles() and pinned() == [], 180)
assert titles().count('Buy bread') == 1 and len(titles()) == len(set(titles())), 'A note is there twice'
for made in (2, 3, 4):
    sim('terminate', phone, app)
    time.sleep(3)
    step(watch, wapp, 'dictate')
    expect(f'With Notts closed on the iPhone, the Watch starts it and new note {made - 1} is saved', lambda: titles().count('Buy bread') == made and not waiting(), 240)
assert len(titles()) > 150, 'The Watch lost notes'
shows('Buy bread', 'pair-woken')
print(sim('spawn', phone, 'log', 'show', '--last', '5m', '--style', 'compact', '--predicate', 'subsystem == "com.jombazi.nottswatchtest"', check=False)[-3000:])
print('Pair test passed', flush=True)
