"""Refresh the short-lived Qianwen credential for one USB debug phone."""
import argparse
from datetime import datetime
import getpass
import json
import os
import subprocess
import sys
import time
from urllib.error import HTTPError
from urllib.request import build_opener, HTTPRedirectHandler, Request


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None  # Never forward the service key to another origin.


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--serial', required=True, help='target serial from adb devices')
    adb = ['adb', '-s', parser.parse_args().serial, 'shell', '-T',
           'run-as', 'com.example.flutter_lina']
    subprocess.run(adb + ['true'], check=True)
    key = os.environ.get('QIANWEN_API_KEY') or getpass.getpass('千问平台 API Key（输入不会显示）: ')
    req = Request('https://maas.qianwenaiapi.com/api/v1/tokens?expire_in_seconds=1800',
                  data=b'', method='POST', headers={'Authorization': 'Bearer ' + key.strip()})
    with build_opener(NoRedirect()).open(req, timeout=12) as response:
        data = json.load(response)
    token, expires = data['token'], data['expires_at']
    if not isinstance(token, str) or not token.startswith('st-') or not isinstance(expires, int) or not 0 < expires - time.time() <= 1860:
        sys.exit('未收到有效的短期凭证。')
    cmd = ('umask 077; mkdir -p cache && cat >cache/.qianwen-live.tmp '
           '&& mv cache/.qianwen-live.tmp cache/qianwen-live-test.json')
    subprocess.run(adb + ['sh', '-c', "'" + cmd + "'"],
                   input=json.dumps({'token': token, 'expires_at': expires}).encode(), check=True)
    print('手机测试凭证有效至：', datetime.fromtimestamp(expires).astimezone().isoformat(timespec='seconds'))


if __name__ == '__main__':
    try:
        main()
    except HTTPError as e:
        sys.exit(f'千问平台拒绝签发（HTTP {e.code}），未更新手机凭证。')
    except (OSError, KeyError, ValueError, subprocess.CalledProcessError):
        sys.exit('临时凭证未更新；请检查网络、目标设备和调试包。')
