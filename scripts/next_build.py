"""Print the next build number for a bundle ID: its live build on the install page + 1.

GitHub Actions and Codemagic both run this, so build numbers stay small, per app,
and always newer than what is live. A new app starts at 1. Needs IOS_OTA_READ_KEY.
"""
import os
import sys
import urllib.parse
import urllib.request
from html.parser import HTMLParser

BASE = 'https://ios.zarnikh.com'


class Links(HTMLParser):
    def __init__(self):
        super().__init__()
        self.versions = {}

    def handle_starttag(self, tag, attrs):
        href = dict(attrs).get('href') or ''
        if tag == 'a' and href.startswith('itms-services:'):
            manifest = urllib.parse.urlsplit(urllib.parse.parse_qs(urllib.parse.urlsplit(href).query)['url'][0])
            bundle = manifest.path.split('/')[1]
            self.versions[bundle] = int(urllib.parse.parse_qs(manifest.query)['v'][0])


def live_versions(page):
    parser = Links()
    parser.feed(page)
    return parser.versions


def next_build(page, bundle):
    versions = live_versions(page)
    if not versions:
        sys.exit('Install page lists no apps; refusing to guess a build number.')
    return versions.get(bundle, 0) + 1


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit('Usage: next_build.py <bundle_id>')
    request = urllib.request.Request(BASE + '/?' + urllib.parse.urlencode({'key': os.environ['IOS_OTA_READ_KEY']}),
                                     headers={'User-Agent': 'jombazi-ios-build/1.0'})
    with urllib.request.urlopen(request, timeout=30) as response:
        print(next_build(response.read().decode(), sys.argv[1]))
