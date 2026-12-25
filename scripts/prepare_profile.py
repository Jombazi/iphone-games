import datetime
import hashlib
import os
import plistlib
import sys
from pathlib import Path

source, output, bundle_id, identity = sys.argv[1:]
profile = plistlib.loads(Path(source).read_bytes())
if profile['ExpirationDate'] <= datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None):
    sys.exit('The provisioning profile has expired.')
if not profile.get('ProvisionedDevices'):
    sys.exit('Use a device-specific iOS provisioning profile.')
if identity.upper() not in {hashlib.sha1(cert).hexdigest().upper() for cert in profile['DeveloperCertificates']}:
    sys.exit('The signing identity is not authorized by this provisioning profile.')
allowed = profile['Entitlements']
prefix, separator, _ = allowed['application-identifier'].partition('.')
actual = f'{prefix}.{bundle_id}'
pattern = allowed['application-identifier']
if not separator or not (pattern == actual or (pattern.endswith('.*') and actual.startswith(pattern[:-1]))):
    suffix = pattern.partition('.')[2]
    if (os.environ.get('TEST_PROFILE_APP_IDENTIFIER') == 'true' and separator and suffix
            and '*' not in suffix and all(char.isascii() and (char.isalnum() or char in '.-') for char in suffix)):
        # Feather's signer takes executable entitlements from the profile and
        # keeps the bundle identifier from Info.plist as a separate value.
        actual = pattern
        print('Testing the profile application identifier with the original bundle ID.')
    else:
        sys.exit('The provisioning profile does not authorize the configured bundle ID.')
keys = ('com.apple.developer.team-identifier', 'get-task-allow')
entitlements = {key: allowed[key] for key in keys if key in allowed}
entitlements['application-identifier'] = actual
groups = sorted(allowed.get('com.apple.security.application-groups') or [])
if os.environ.get('USE_APP_GROUP') == 'true':
    if not groups:
        sys.exit('The provisioning profile has no App Group.')
    entitlements['com.apple.security.application-groups'] = groups[:1]
Path(output).write_bytes(plistlib.dumps(entitlements))
