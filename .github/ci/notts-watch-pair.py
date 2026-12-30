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
# Files in the app's own folder, where the Watch keeps what its microphone records.
def speak(name):
    subprocess.run(['cp', f'{shots}/{name}.m4a', data(watch, wapp) / 'tmp/dictate.part'], check=True)
    (data(watch, wapp) / 'tmp/dictate.part').rename(data(watch, wapp) / 'tmp/dictate.m4a')


def count(word): return sum(word in t for t in titles())
def taken(): return not (data(watch, wapp) / 'tmp/dictate.m4a').exists()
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
    start(phone, app, '-nottsUITests', '-pairVault', '-nottsSamples', '-pairTest', '-speechLanguages', 'en-US,ar-SA')
    time.sleep(5)
    start(watch, wapp, '-pairTest')


# After installing, the iPhone simulator's connection service often can't list the Watch apps and then
# delivers nothing to any app. Starting both simulators again clears that. Only this first contact is retried.
print('Load', os.getloadavg(), flush=True)
for attempt in range(1, 5):
    launch()
    end = time.time() + 60
    while time.time() < end and not titles(): time.sleep(1)
    print(f'Start {attempt}: Watch has {len(titles())} notes\n' + '\n'.join(l for l in applog(phone, '2m').splitlines() if 'Watch' in l)[-1200:], flush=True)
    if titles(): break
    if attempt < 4:
        for device in (watch, phone): sim('shutdown', device, check=False)
        for device in (phone, watch):
            sim('boot', device, check=False)
            subprocess.run(['xcrun', 'simctl', 'bootstatus', device, '-b'], timeout=240, check=True, stdout=subprocess.DEVNULL)
        time.sleep(20)
print(sim('list', 'pairs'), flush=True)
expect('The Watch gets all notes', lambda: len([t for t in titles() if t.startswith('Note ')]) == 150 and 'Heating' in ' '.join(titles()), 300)
shows(max(support('WatchNotes.json')['notes'], key=lambda n: n.get('date') or 0)['title'][:10].strip(), 'pair-list')
speak('english')
expect('English speech is a note on the iPhone and back on the Watch as text', lambda: count('bread') == 1 and not waiting(), 180)
shows('bread', 'pair-english')
speak('arabic')
expect('Arabic speech is a note on the iPhone and back on the Watch as text', lambda: count('الحليب') == 1 and not waiting(), 180)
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
assert count('bread') == 1 and count('الحليب') == 1 and len(titles()) == len(set(titles())), 'A note is there twice'
sim('terminate', phone, app)
time.sleep(3)
speak('english')
expect('The Watch takes a recording while Notts is closed on the iPhone', taken, 30)
expect('With Notts closed on the iPhone, the Watch starts it and gets the text back', lambda: count('bread') == 2 and not waiting(), 240)
assert len(titles()) > 150, 'The Watch lost notes'
shows('bread', 'pair-woken')
print(sim('spawn', phone, 'log', 'show', '--last', '5m', '--style', 'compact', '--predicate', 'subsystem == "com.jombazi.nottswatchtest"', check=False)[-3000:])
print('Pair test passed', flush=True)
