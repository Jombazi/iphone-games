"""Publish a verified signed build to the private installer."""
import json
import os
import plistlib
import sys
import urllib.error
import urllib.request
from urllib.parse import quote
import zipfile
from pathlib import Path

ORIGIN = 'https://ios.zarnikh.com'


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def publish(config: Path, ipa: Path) -> str:
    settings = json.loads(config.read_text())
    if ipa.stat().st_size > 25 * 1024 * 1024:
        sys.exit('IPA exceeds the 25 MiB free KV file limit.')
    root = f'Payload/{config.parent.name}.app/'
    with zipfile.ZipFile(ipa) as archive:
        info = plistlib.loads(archive.read(root + 'Info.plist'))
        if (info['CFBundleIdentifier'] != settings['bundle_id'] or archive.testzip() is not None
                or not all(archive.getinfo(root + name).file_size for name in
                           ('embedded.mobileprovision', '_CodeSignature/CodeResources'))):
            sys.exit('Unexpected or unsigned IPA.')
    version = info['CFBundleVersion']
    req = urllib.request.Request(ORIGIN + '/publish/' + quote(settings['bundle_id'], safe=''), data=ipa.read_bytes(), method='PUT', headers={
        'Authorization': 'Bearer ' + os.environ['IOS_OTA_PUBLISH_KEY'],
        'Content-Type': 'application/octet-stream', 'X-Build-Number': version,
        'X-App-Name': quote(settings['title'], safe=''),
        'User-Agent': 'Jombazi-iOS-CI/1.0',
    })
    try:
        with urllib.request.build_opener(NoRedirect()).open(req, timeout=60) as res:
            if res.status != 204:
                sys.exit(f'Installer returned unexpected HTTP {res.status}.')
    except urllib.error.URLError as exc:
        code = getattr(exc, 'code', None)
        sys.exit(f'Installer upload failed (HTTP {code}).' if code else 'Installer upload connection failed.')
    print(f"Published {settings['bundle_id']} build {version}.")
    return version


if __name__ == '__main__':
    if len(sys.argv) != 3:
        sys.exit('Pass app.json and exactly one signed IPA.')
    publish(Path(sys.argv[1]), Path(sys.argv[2]))
