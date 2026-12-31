"""Print the internal number iOS needs, made from the one version in app.json: 4.91 -> 491."""
import json
import re
import sys


def build_number(version):
    match = re.fullmatch(r'([1-9]\d*)\.(\d{1,2})', version or '')
    if not match:
        sys.exit('Set "version" in app.json to a number like 4.91.')
    return match[1] + match[2].ljust(2, '0')


if __name__ == '__main__':
    with open(sys.argv[1]) as file:
        print(build_number(json.load(file).get('version')))
