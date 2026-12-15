import unittest

from release_request import release_request


def manifest(number):
    return f'[package]\nversion = "{number}"\n'


class ReleaseRequestTests(unittest.TestCase):
    def plan(self, number, notes=""):
        return release_request(manifest("1.9.9"), manifest(number), lambda _: notes)

    def test_only_product_version_increase_requests_release(self):
        previous = manifest("1.9.9")
        self.assertIsNone(release_request(previous, previous + '[dependencies]\na = "2.0.0"', None))
        self.assertEqual(self.plan("1.10.0", "## 1.10.0（更新）\n\n- 更新"),
                         ("v1.10.0", "CHANGELOG.md"))

    def test_rejects_downgrade_invalid_version_and_wrong_or_empty_notes(self):
        for number in ("1.9.8", "1.9.10-rc1", "01.9.10", "1.9.10\nextra"):
            with self.subTest(number=number), self.assertRaises(ValueError):
                self.plan(number, f"## {number}\n- 更新")
        for notes in ("", "## 1.9.100\n- 更新", "## 1.9.10\n \n", "## 1.9.10\n## 1.9.9\n旧内容",
                      "## 1.9.10\n说明\n## 1.9.10\n重复"):
            with self.subTest(notes=notes), self.assertRaises(ValueError):
                self.plan("1.9.10", notes)
