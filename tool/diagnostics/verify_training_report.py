"""Read-only acceptance probe. Compare independently noted facts to ONE remote report.

No phone cache, no writes, no model credentials. The expected file and short-lived
business test token belong outside Git. Emits field names/indices, never the data.
"""
import argparse
import json
import os
import re
import sys
from urllib import error, parse, request


class NoRedirect(request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None  # never forward an account token to another origin


def compare(expected, remote):
    if not isinstance(remote, dict) or not isinstance(expected, dict):
        return ['report']
    missing = []
    for k in ('client_session_id', 'session_id', 'report_id', 'end_reason', 'total_reps', 'total_sets'):
        got = remote.get(k, remote.get('id') if k == 'report_id' else None)
        if expected.get(k) is None or expected[k] != got:
            missing.append(k)
    if remote.get('status') != 'completed':
        missing.append('status')
    a, b = expected.get('set_facts'), remote.get('set_facts')
    if not isinstance(a, list) or not a or not isinstance(b, list) or len(a) != len(b) or len(a) != expected.get('total_sets'):
        return missing + ['set_facts.length']
    for i, (want, got) in enumerate(zip(a, b)):
        if not isinstance(want, dict) or not isinstance(got, dict):
            missing.append(f'set_facts[{i}]')
            continue
        for k in ('action_index', 'action_code', 'set', 'attempt', 'reps', 'errors', 'disputed'):
            if k not in want or k not in got or want[k] != got[k]:
                missing.append(f'set_facts[{i}].{k}')
    return missing


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('base_url', help='same business API prefix as the test app; HTTPS required')
    parser.add_argument('expected', help='local observed facts JSON outside the repo')
    args = parser.parse_args()
    uri = parse.urlsplit(args.base_url)
    if uri.scheme != 'https' or not uri.hostname or uri.username or uri.password or uri.query or uri.fragment:
        parser.error('expected a test HTTPS base URL without credentials/query/fragment')
    try:
        with open(args.expected, encoding='utf-8') as f:
            expected = json.load(f)
        rid = expected['report_id']
        if not isinstance(rid, str) or not re.fullmatch(r'[A-Za-z0-9_-]{1,128}', rid):
            raise ValueError()
    except (OSError, ValueError, KeyError, TypeError):
        parser.error('invalid observations file or report_id')
    token = os.getenv('LUMI_TEST_BUSINESS_TOKEN')
    if not token:
        parser.error('set a short-lived LUMI_TEST_BUSINESS_TOKEN for the test account, not a Qwen key')
    req = request.Request(args.base_url.rstrip('/') + '/api/v1/reports/' + rid,
                          headers={'Authorization': 'Bearer ' + token, 'Accept': 'application/json'})
    try:
        with request.build_opener(NoRedirect).open(req, timeout=12) as resp:
            data = json.load(resp)
        if not isinstance(data, dict) or str(data.get('code', 200)) != '200':
            print('FAIL: business response rejected', file=sys.stderr)
            return 1
        differences = compare(expected, data.get('data'))
    except error.HTTPError as e:
        print(f'FAIL: HTTP {e.code}', file=sys.stderr)
        return 1
    except (OSError, ValueError, TypeError):
        print('FAIL: connection or response format', file=sys.stderr)
        return 1
    if differences:
        print('FAIL: ' + ', '.join(differences), file=sys.stderr)
        return 1
    print('PASS: independent remote report matches the supplied observations (not a chat or sensor test)')
    return 0


if __name__ == '__main__':
    sys.exit(main())
