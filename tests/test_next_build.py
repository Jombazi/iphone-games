import importlib.util
import pathlib
import unittest

spec = importlib.util.spec_from_file_location('next_build', pathlib.Path(__file__).resolve().parents[1] / 'scripts' / 'next_build.py')
next_build = importlib.util.module_from_spec(spec)
spec.loader.exec_module(next_build)


def link(bundle, version):
    manifest = f'https://ios.zarnikh.com/{bundle}/manifest.plist?v={version}%26exp=1%26sig=ab'
    return f'<a class="install" href="itms-services://?action=download-manifest&amp;url={manifest}">Install</a>'


PAGE = '<main>' + link('com.example.first', 41) + link('com.example.second', 103) + '</main>'


class NextBuildTests(unittest.TestCase):
    def test_reads_every_live_version(self):
        self.assertEqual(next_build.live_versions(PAGE), {'com.example.first': 41, 'com.example.second': 103})

    def test_next_is_live_plus_one(self):
        self.assertEqual(next_build.next_build(PAGE, 'com.example.second'), 104)

    def test_new_app_starts_at_one(self):
        self.assertEqual(next_build.next_build(PAGE, 'com.jombazi.newapp'), 1)

    def test_empty_page_refuses(self):
        with self.assertRaises(SystemExit):
            next_build.next_build('<main></main>', 'com.example.first')


if __name__ == '__main__':
    unittest.main()
