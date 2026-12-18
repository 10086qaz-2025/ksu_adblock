#!/usr/bin/env python3
"""订阅 URL 作为数据传给 shell；绝不运行实际下载或 Android 命令。"""
import base64
from pathlib import Path
import subprocess
import tempfile
import unittest


class ImportUrlSafetyTest(unittest.TestCase):
    def test_fallback_passes_metacharacters_as_one_literal_argument(self):
        html = (Path(__file__).resolve().parents[1] / 'webroot/index.html').read_text()
        self.assertIn("'${b64(raw)}' | base64 -d", html)
        self.assertNotIn("'${raw}'`,180000", html)
        with tempfile.TemporaryDirectory() as tmp:
            marker = Path(tmp) / 'injected'
            url = "https://example.test/'\";touch " + str(marker) + ";#$(id)`id`"
            encoded = base64.b64encode(url.encode()).decode()
            script = "printf '%s' \"$(printf '%s' '" + encoded + "' | base64 -d)\""
            result = subprocess.run(['sh', '-c', script], capture_output=True, text=True, check=True)
            self.assertEqual(result.stdout, url)
            self.assertFalse(marker.exists())


if __name__ == '__main__':
    unittest.main()
