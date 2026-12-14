#!/usr/bin/env python3
"""Compare, update or export App Store listing metadata using repository files.

    python3 -I Scripts/appstore_listing.py --mode diff --platform ios
    python3 -I Scripts/appstore_listing.py --mode apply --version 1.2.3 --create-version
    python3 -I Scripts/appstore_listing.py --mode pull --out /tmp/listing

Requires openssl and ASC_KEY (PEM or base64), ASC_KEY_ID and ASC_ISSUER_ID.
No dependency installation is needed. diff and pull never write to the API.
"""

import argparse
import base64
import collections
import difflib
import email.utils
import hashlib
import http.client
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
# Each text file: the resource that holds it, its attribute there, and the limit on its length.
FIELDS = {
    'name': ('info', 'name', 30),
    'subtitle': ('info', 'subtitle', 30),
    'privacy_url': ('info', 'privacyPolicyUrl', None),
    'promotional_text': ('version', 'promotionalText', 170),
    'description': ('version', 'description', 4000),
    'keywords': ('version', 'keywords', 100),
    'whats_new': ('version', 'whatsNew', 4000),
    'support_url': ('version', 'supportUrl', None),
    'marketing_url': ('version', 'marketingUrl', None),
}
LOCALIZED = {'info': ('appInfo', 'appInfoLocalizations'), 'version': ('appStoreVersion', 'appStoreVersionLocalizations')}
EDITABLE = {'PREPARE_FOR_SUBMISSION', 'DEVELOPER_REJECTED', 'REJECTED',
            'METADATA_REJECTED', 'INVALID_BINARY'}
LIVE = {'READY_FOR_SALE', 'READY_FOR_DISTRIBUTION'}
MATCHABLE_SCREENSHOTS = {'COMPLETE', 'UPLOAD_COMPLETE'}
REFUSED = {401: 'Token was rejected (HTTP 401). Check the key ID, issuer ID, key itself, and clock. ',
           403: 'HTTP 403: the key lacks access: editing a listing needs an App Manager or Admin key. '}


class ConfigError(Exception):
    pass


class APIError(Exception):
    pass


def b64(data):
    return base64.urlsafe_b64encode(data).rstrip(b'=').decode('ascii')


def der_to_raw(signature):
    """Decode ASN.1 lengths explicitly; OpenSSL may pad either positive integer."""
    def read(tag, data):
        if data[:1] != bytes([tag]):
            raise ValueError('Invalid DER signature')
        size, start = data[1], 2
        if size & 128:
            start += size & 127
            size = int.from_bytes(data[2:start], 'big')
        if start + size > len(data):
            raise ValueError('Truncated DER signature')
        return data[start:start + size], data[start + size:]

    sequence, rest = read(48, signature)
    r, sequence = read(2, sequence)
    s, sequence = read(2, sequence)
    if rest or sequence:
        raise ValueError('Trailing DER data')
    if any(not value or value[0] & 128 or len(value.lstrip(b'\0')) > 32 for value in (r, s)):
        raise ValueError('Invalid P-256 integer')
    return b''.join(value.lstrip(b'\0').rjust(32, b'\0') for value in (r, s))


class Token:
    def __init__(self, key, key_id, issuer, clock=time.time):
        try:
            self.key = key.encode() if '-----BEGIN' in key else base64.b64decode(''.join(key.split()), validate=True)
        except ValueError as exc:
            raise ConfigError('ASC_KEY must be PEM or base64 of PEM') from exc
        self.key_id, self.issuer, self.clock = key_id, issuer, clock
        self.value, self.expires = None, 0

    def get(self):
        now = int(self.clock())
        if self.value and now < self.expires - 60:
            return self.value
        self.expires = now + 1140
        header = {'alg': 'ES256', 'kid': self.key_id, 'typ': 'JWT'}
        claims = {'iss': self.issuer, 'iat': now, 'exp': self.expires, 'aud': 'appstoreconnect-v1'}
        payload = '.'.join(b64(json.dumps(x, separators=(',', ':')).encode()) for x in (header, claims))
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'key.p8'
            path.write_bytes(self.key)
            path.chmod(0o600)
            try:
                result = subprocess.run(['openssl', 'dgst', '-sha256', '-sign', str(path)],
                                        input=payload.encode(), capture_output=True)
            except FileNotFoundError as exc:
                raise ConfigError('openssl is required to sign an ES256 JWT but was not found on PATH') from exc
        if result.returncode:
            raise ConfigError('ASC_KEY could not sign an ES256 JWT with openssl')
        try:
            self.value = payload + '.' + b64(der_to_raw(result.stdout))
        except (ValueError, IndexError) as exc:
            raise ConfigError('ASC_KEY must be a P-256 private key') from exc
        return self.value


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


OPENER = urllib.request.build_opener(NoRedirect)


def http_transport(method, url, headers, data):
    request = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        response = OPENER.open(request, timeout=60)
    except urllib.error.HTTPError as exc:
        response = exc
    with response:
        return response.code, dict(response.headers), response.read()


def retry_delay(headers, default):
    """The seconds Retry-After asks for, which may be a number or a date."""
    retry = next((v for k, v in headers.items() if k.lower() == 'retry-after'), None)
    for seconds in (float, lambda date: email.utils.parsedate_to_datetime(date).timestamp() - time.time()):
        try:
            return max(0, seconds(retry))
        except (ValueError, TypeError):
            pass
    return default


class Client:
    def __init__(self, base, token, transport=http_transport, sleep=time.sleep):
        self.base, self.token, self.transport, self.sleep = base.rstrip('/'), token, transport, sleep

    def request(self, method, path, body=None, headers=None, raw=False, *, expect=None):
        url = path if raw else urllib.parse.urljoin(self.base + '/', path)
        if not raw and urllib.parse.urlsplit(url)[:2] != urllib.parse.urlsplit(self.base)[:2]:
            raise APIError('Refusing API pagination to a different origin')
        data = body if raw or body is None else json.dumps(body).encode()
        for attempt in range(5):
            hdr = dict(headers or {})
            if not raw:
                hdr.update({'Authorization': 'Bearer ' + self.token.get(), 'Content-Type': 'application/json'})
            try:
                status, response_headers, response_body = self.transport(method, url, hdr, data)
            except (OSError, http.client.HTTPException, ValueError) as exc:
                # Upload URLs can contain signatures.
                raise APIError('HTTP connection failed (' + type(exc).__name__ + ')') from exc
            if attempt == 4 or not (status == 429 or 500 <= status <= 599):
                break
            self.sleep(retry_delay(response_headers, 2 ** attempt))
        if not 200 <= status < 300:
            try:
                details = '; '.join(e.get('detail', e.get('title', 'API error')) for e in json.loads(response_body).get('errors', []))
            except (AttributeError, ValueError, TypeError):
                details = ''
            raise APIError((REFUSED[status] + details).rstrip() if status in REFUSED
                           else 'HTTP %s: %s' % (status, details or 'request failed'))
        if raw:
            return {}
        try:
            response = json.loads(response_body) if response_body else {}
        except ValueError as exc:
            raise APIError('%s %s: API returned invalid JSON' % (method, path)) from exc
        if expect and not (isinstance(response, dict) and isinstance(response.get('data'), expect)):
            raise APIError('%s %s: API response is missing or has invalid data' % (method, path))
        return response

    def all(self, path):
        result, seen = [], set()
        while path:
            if path in seen:
                raise APIError('API pagination repeated a page')
            seen.add(path)
            page = self.request('GET', path, expect=list)
            result.extend(page['data'])
            path = page.get('links', {}).get('next')
        return result


def create(client, kind, attributes, parent, parent_id):
    """A new resource under its parent, whose own type is the plural of the relationship's name."""
    return client.request('POST', '/v1/' + kind, {'data': {'type': kind, 'attributes': attributes, 'relationships': {
        parent: {'data': {'type': parent + 's', 'id': parent_id}}}}}, expect=dict)['data']


def update(client, kind, resource_id, attributes):
    client.request('PATCH', '/v1/%s/%s' % (kind, resource_id), {'data': {'type': kind, 'attributes': attributes, 'id': resource_id}})


def load_fields(folder, problems):
    fields = {}
    for field, (_, _, limit) in FIELDS.items():
        path = folder / (field + '.txt')
        if not path.exists():
            continue
        try:
            fields[field] = value = path.read_text(encoding='utf-8').rstrip()
        except (OSError, UnicodeError) as exc:
            problems.append('%s: %s' % (path, exc))
            continue
        size, unit = (len(value.encode('utf-8')), 'bytes') if field == 'keywords' else (len(value), 'characters')
        if limit and size > limit:
            problems.append('%s: %s %s exceeds limit %s' % (path, size, unit, limit))
    return fields


def load_assets(folder, problems):
    files = sorted(folder.glob('*.png')) if folder.is_dir() else []
    if not files:
        problems.append('%s: screenshot folder must exist and contain PNGs' % folder)
    if len(files) > 10:
        problems.append('%s: maximum 10 screenshots per set' % folder)
    assets = []
    for path in files:
        try:
            data = path.read_bytes()
        except OSError as exc:
            problems.append('%s: %s' % (path, exc))
            continue
        if not data.startswith(b'\x89PNG\r\n\x1a\n'):
            problems.append('%s: invalid PNG signature' % path)
        assets.append({'path': str(path), 'name': path.name, 'size': len(data), 'checksum': hashlib.md5(data).hexdigest()})
    return assets


def load_listing(directory, platform, screenshots=True, root=ROOT):
    directory = Path(directory) / platform
    try:
        config = json.loads((directory / 'listing.json').read_text(encoding='utf-8'))
        if not isinstance(config, dict):
            raise ValueError('expected an object')
    except (OSError, ValueError) as exc:
        raise ConfigError('%s: %s' % (directory / 'listing.json', exc)) from exc
    problems = []

    def invalid(problem):
        problems.append('listing.json: ' + problem)

    expected = {'ios': 'IOS', 'macos': 'MAC_OS'}[platform]
    if not isinstance(config.get('bundleId'), str) or not config['bundleId']:
        invalid('bundleId must be a nonempty string')
    if config.get('platform') != expected:
        invalid('platform must be ' + expected)
    if not isinstance(config.get('copyright', ''), str):
        invalid('copyright must be text')
    locales = {folder.name: {'fields': load_fields(folder, problems), 'screenshots': {}}
               for folder in sorted(directory.iterdir()) if folder.is_dir() and not folder.name.startswith('.')}
    mappings = config.get('screenshots', []) if screenshots else []
    if not isinstance(mappings, list):
        invalid('screenshots must be a list')
        mappings = []
    for item in mappings:
        if not isinstance(item, dict) or not all(isinstance(item.get(k), str) and item[k] for k in ('displayType', 'folder')):
            invalid('each screenshot entry needs displayType and folder strings')
            continue
        locale, display, folder = item.get('locale'), item['displayType'], root / item['folder']
        if locale is not None and locale not in locales:
            invalid('screenshot locale has no folder: ' + str(locale))
        elif Path(item['folder']).is_absolute() or not folder.resolve().is_relative_to(root.resolve()):
            invalid('screenshot folder must be relative to the repo root')
        else:
            assets = load_assets(folder, problems)
            for name in locales if locale is None else [locale]:
                if display in locales[name]['screenshots']:
                    invalid('duplicate screenshot mapping for ' + name + '/' + display)
                locales[name]['screenshots'][display] = assets
    if problems:
        raise ConfigError('\n'.join(problems))
    return {'config': config, 'locales': locales}


def state(resource):
    attrs = resource['attributes']
    return attrs.get('appVersionState') or attrs.get('state') or attrs.get('appStoreState')


def first_in(states, resources):
    return next((r for r in resources if state(r) in states), None)


def number(version):
    return version['attributes']['versionString']


def pick_version(versions, version=None, create=False):
    """The version to compare with, whether it can be edited, and whether to create one instead."""
    if sum(state(v) in EDITABLE for v in versions) > 1:
        raise ConfigError('More than one editable version; resolve this in App Store Connect')
    selected = first_in(EDITABLE, versions)
    if selected:
        if version and number(selected) != version:
            raise ConfigError('--version does not match the editable version')
        return selected, True, False
    if create:
        if not version:
            raise ConfigError('--create-version requires --version')
        if any(number(v) == version for v in versions):
            raise ConfigError('--version already exists and is not editable')
        return None, True, True
    live = first_in(LIVE, versions)
    if version and (not live or number(live) != version):
        raise ConfigError('--version does not match a live or editable version; use --create-version')
    return live, False, False


def read_locales(client, group, resource, locales, screenshots=False):
    """Adds the localizations of an app info or a version, and a version's screenshots, to `locales`."""
    parent, kind = LOCALIZED[group]
    for localized in client.all('/v1/%ss/%s/%s' % (parent, resource['id'], kind)):
        entry = locales.setdefault(localized['attributes']['locale'], {'screenshots': {}})
        entry[group] = localized
        if screenshots:
            for images in client.all('/v1/%s/%s/appScreenshotSets' % (kind, localized['id'])):
                entry['screenshots'][images['attributes']['screenshotDisplayType']] = dict(
                    images, images=client.all('/v1/appScreenshotSets/%s/appScreenshots' % images['id']))


def read_live(client, listing, version=None, create=False, screenshots=True, pull=False):
    config = listing['config']
    apps = client.all('/v1/apps?' + urllib.parse.urlencode({'filter[bundleId]': config['bundleId']}))
    if len(apps) != 1:
        raise APIError('Expected one app for bundle id ' + config['bundleId'])
    app = apps[0]['id']
    versions = client.all('/v1/apps/%s/appStoreVersions?%s' % (app, urllib.parse.urlencode({'filter[platform]': config['platform']})))
    if pull:
        # The version being prepared when there is one: it holds the newest text, which the repo
        # should start from rather than overwrite with what's live.
        selected, editable, creating = first_in(EDITABLE, versions) or first_in(LIVE, versions), False, False
        if not selected:
            raise APIError('No editable or live version to pull for ' + config['platform'])
        if version and number(selected) != version:
            raise ConfigError('--version does not match the version being pulled')
    else:
        selected, editable, creating = pick_version(versions, version, create)
        if creating:
            selected = max(versions, default=None,
                           key=lambda v: (state(v) in LIVE, v['attributes'].get('createdDate') or ''))
    infos = client.all('/v1/apps/%s/appInfos' % app)
    editable_info = first_in(EDITABLE, infos)
    info = editable_info or first_in(LIVE, infos)
    locales = {}
    if info:
        read_locales(client, 'info', info, locales)
    if selected:
        read_locales(client, 'version', selected, locales, screenshots and not pull)
    return {'app': app, 'version': selected, 'info': info, 'editable': editable,
            'info_editable': bool(editable_info), 'creating': creating,
            'first': not first_in(LIVE | {'REPLACED_WITH_NEW_VERSION'}, versions), 'locales': locales}


def screenshot_plan(wanted, existing):
    available = collections.defaultdict(list)
    for image in existing:
        attrs = image['attributes']
        if (attrs.get('assetDeliveryState') or {}).get('state') in MATCHABLE_SCREENSHOTS:
            available[(attrs.get('sourceFileChecksum') or '').lower()].append(image['id'])
    order, uploads = [], []
    for asset in wanted:
        if available[asset['checksum']]:
            order.append({'id': available[asset['checksum']].pop(0)})
        else:
            order.append({'upload': len(uploads)})
            uploads.append(asset)
    kept, current = [item.get('id') for item in order], [image['id'] for image in existing]
    return {'uploads': uploads, 'deletes': [i for i in current if i not in kept], 'order': order, 'reorder': kept != current}


def plan(listing, live):
    """Pure comparison; blocked changes remain visible and make apply fail."""
    changes, notes = [], []
    version_blocked = None if live['editable'] else 'needs a new version'
    if live['creating'] and live['version']:
        notes.append('The new version starts with a copy of the localizations and screenshots from version %s.' % number(live['version']))
    notes += [locale + ': unmanaged locale; left alone' for locale in sorted(set(live['locales']) - set(listing['locales']))]
    for locale, current in live['locales'].items():
        configured = listing['locales'].get(locale, {}).get('screenshots', {})
        for display in current.get('screenshots', {}):
            notes.append(locale + ': existing screenshot display type ' + display +
                         (' (unmanaged; left alone)' if display not in configured else ''))
    for locale, desired in listing['locales'].items():
        current = live['locales'].get(locale, {})
        for field, value in desired['fields'].items():
            group, attribute, _ = FIELDS[field]
            resource = current.get(group)
            old = resource['attributes'].get(attribute) if resource else None
            if (old or '') == value and resource:
                continue
            if field == 'whats_new' and live['first']:
                notes.append(locale + '/whats_new: first version cannot set what’s new; skipped')
                continue
            if group == 'info':
                blocked = None if live['info_editable'] or live['creating'] else 'needs editable app info'
            else:
                blocked = None if field == 'promotional_text' and resource else version_blocked
            changes.append({'locale': locale, 'group': group, 'field': attribute, 'old': old, 'new': value, 'blocked': blocked})
        for display, assets in desired['screenshots'].items():
            resource = current.get('screenshots', {}).get(display)
            comparison = screenshot_plan(assets, resource['images'] if resource else [])
            if comparison['uploads'] or comparison['deletes'] or comparison['reorder']:
                changes.append({'locale': locale, 'group': 'screenshots', 'display': display,
                                'plan': comparison, 'blocked': version_blocked})
    if 'copyright' in listing['config']:
        old = live['version']['attributes'].get('copyright') if live['version'] else None
        value = listing['config']['copyright']
        if old != value:
            changes.append({'group': 'copyright', 'field': 'copyright', 'old': old, 'new': value, 'blocked': version_blocked})
    return changes, notes


def upload(client, set_id, asset):
    content = Path(asset['path']).read_bytes()
    if hashlib.md5(content).hexdigest() != asset['checksum']:
        raise APIError('Screenshot changed during run: ' + asset['name'])
    resource = create(client, 'appScreenshots', {'fileName': asset['name'], 'fileSize': len(content)}, 'appScreenshotSet', set_id)
    path = '/v1/appScreenshots/' + resource['id']
    try:
        for operation in resource['attributes']['uploadOperations']:
            start = operation['offset']
            client.request(operation['method'], operation['url'], content[start:start + operation['length']],
                           {h['name']: h['value'] for h in operation['requestHeaders']}, raw=True)
        update(client, 'appScreenshots', resource['id'], {'uploaded': True, 'sourceFileChecksum': asset['checksum']})
        for _ in range(60):
            attrs = client.request('GET', path, expect=dict)['data']['attributes']
            delivered = attrs.get('assetDeliveryState') or {}
            if delivered.get('state') == 'COMPLETE':
                return resource['id']
            if delivered.get('state') == 'FAILED':
                raise APIError('Screenshot processing failed: ' + json.dumps(delivered.get('errors', [])))
            client.sleep(5)
        raise APIError('Screenshot processing timed out: ' + asset['name'])
    except APIError as exc:
        try:
            client.request('DELETE', path)
        except APIError as cleanup:
            raise APIError('%s. Could not delete screenshot %s: %s' % (exc, resource['id'], cleanup)) from cleanup
        raise


def apply(client, listing, live, changes, version=None, screenshots=True):
    if any(change['blocked'] for change in changes):
        raise APIError('Apply blocked: some changes need a new version or editable app info; no writes made')
    if live['creating']:
        live['version'] = create(client, 'appStoreVersions', {'platform': listing['config']['platform'], 'versionString': version},
                                 'app', live['app'])
        live['creating'] = False
        live['locales'] = {locale: {'info': entry['info'], 'screenshots': {}}
                           for locale, entry in live['locales'].items() if 'info' in entry}
        read_locales(client, 'version', live['version'], live['locales'], screenshots)
        if any(c['group'] == 'info' for c in changes) and not live['info_editable']:
            # Creating a version may produce a new editable app info; never patch the live one.
            info = first_in(EDITABLE, client.all('/v1/apps/%s/appInfos' % live['app']))
            if not info:
                raise APIError('Version created, but no editable app info exists; rerun diff before continuing')
            live['info'], live['info_editable'] = info, True
            for entry in live['locales'].values():
                entry.pop('info', None)
            read_locales(client, 'info', info, live['locales'])
        changes, _ = plan(listing, live)

    def localization(locale, group, attributes):
        """Writes to a locale's app info or version text, making it when it's new, and returns its screenshots too."""
        parent, kind = LOCALIZED[group]
        entry = live['locales'].setdefault(locale, {'screenshots': {}})
        if group not in entry:
            entry[group] = create(client, kind, dict(attributes, locale=locale), parent, live[group]['id'])
        elif attributes:
            update(client, kind, entry[group]['id'], attributes)
        return entry

    groups = collections.defaultdict(dict)
    for change in changes:
        if change['group'] != 'screenshots':
            groups[(change.get('locale'), change['group'])][change['field']] = change['new']
    for (locale, group), attributes in groups.items():
        if group == 'copyright':
            update(client, 'appStoreVersions', live['version']['id'], attributes)
        else:
            localization(locale, group, attributes)
    for change in changes:
        if change['group'] != 'screenshots':
            continue
        entry, display, comparison = localization(change['locale'], 'version', {}), change['display'], change['plan']
        resource = entry['screenshots'].get(display) or create(
            client, 'appScreenshotSets', {'screenshotDisplayType': display}, 'appStoreVersionLocalization', entry['version']['id'])
        # Remove obsolete assets first: a full set cannot reserve an eleventh screenshot.
        for resource_id in comparison['deletes']:
            client.request('DELETE', '/v1/appScreenshots/' + resource_id)
        uploaded = [upload(client, resource['id'], asset) for asset in comparison['uploads']]
        order = [item['id'] if 'id' in item else uploaded[item['upload']] for item in comparison['order']]
        set_path = '/v1/appScreenshotSets/' + resource['id']
        client.request('PATCH', set_path + '/relationships/appScreenshots',
                       {'data': [{'type': 'appScreenshots', 'id': x} for x in order]})
        actual = [image['id'] for image in client.all(set_path + '/appScreenshots')]
        if actual != order:
            raise APIError('Screenshot order differs for set %s: expected %s, got %s' % (resource['id'], order, actual))
    return changes


def pull(listing, live, out, platform):
    directory = Path(out) / platform
    if directory.exists() and any(directory.iterdir()):
        raise ConfigError('Pull output must be empty: ' + str(directory))
    directory.mkdir(parents=True, exist_ok=True)
    config = {'bundleId': listing['config']['bundleId'], 'platform': listing['config']['platform'], 'screenshots': []}
    if live['version'] and live['version']['attributes'].get('copyright') is not None:
        config['copyright'] = live['version']['attributes']['copyright']
    (directory / 'listing.json').write_text(json.dumps(config, indent=2) + '\n', encoding='utf-8')
    for locale, entry in live['locales'].items():
        if Path(locale).name != locale or locale in ('.', '..'):
            raise APIError('Invalid locale returned by API')
        folder = directory / locale
        folder.mkdir(exist_ok=True)
        for field, (group, attribute, _) in FIELDS.items():
            value = entry.get(group, {}).get('attributes', {}).get(attribute)
            if value is not None:
                (folder / (field + '.txt')).write_text(value + '\n', encoding='utf-8')


def render(changes, notes):
    lines = list(notes)
    for change in changes:
        prefix = change.get('locale', 'version') + '/' + change.get('field', change.get('display', ''))
        if change.get('blocked'):
            prefix += ' [' + change['blocked'] + ']'
        if change['group'] == 'screenshots':
            p = change['plan']
            lines.append('%s: upload %s; delete %s; reorder %s' %
                         (prefix, [a['name'] for a in p['uploads']], p['deletes'], p['reorder']))
            continue
        old, new = change['old'], change['new']
        if max(len(old or ''), len(new)) > 170:
            diff = list(difflib.unified_diff((old or '').splitlines(), new.splitlines(), fromfile='live', tofile='repo', lineterm=''))
            lines += [prefix, *diff[:35], *(['… diff truncated'] if len(diff) > 35 else [])]
        else:
            lines.append('%s: %r -> %r' % (prefix, old, new))
    return '\n'.join(lines or ['No changes.'])


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--mode', choices=('diff', 'apply', 'pull'), default='diff', help='compare (default), update, or export the text (of the version being prepared, else the live one)')
    parser.add_argument('--platform', choices=('ios', 'macos'), default='ios', help='platform directory (default: ios)')
    parser.add_argument('--listing', default=str(ROOT / 'appstore/listing'), help='listing root (default: appstore/listing)')
    parser.add_argument('--version', help='version string to edit or create')
    parser.add_argument('--create-version', action='store_true', help='create --version when no editable version exists')
    parser.add_argument('--no-screenshots', action='store_true', help='skip screenshot validation and synchronization')
    parser.add_argument('--out', help='pull output root; must have an empty platform subdirectory')
    parser.add_argument('--summary', help='write a Markdown run summary to this file')
    parser.add_argument('--api-base', default='https://api.appstoreconnect.apple.com', help='API origin (override for offline stub tests)')
    args = parser.parse_args(argv)
    result, code = '', 0
    try:
        if args.create_version and not args.version:
            raise ConfigError('--create-version requires --version')
        if args.mode == 'pull' and not args.out:
            raise ConfigError('--out is required for pull')
        screenshots = not args.no_screenshots
        listing = load_listing(args.listing, args.platform, screenshots and args.mode != 'pull')
        missing = [k for k in ('ASC_KEY', 'ASC_KEY_ID', 'ASC_ISSUER_ID') if not os.environ.get(k)]
        if missing:
            raise ConfigError('Missing credentials: ' + ', '.join(missing))
        token = Token(os.environ['ASC_KEY'], os.environ['ASC_KEY_ID'], os.environ['ASC_ISSUER_ID'])
        token.get()
        client = Client(args.api_base, token)
        live = read_live(client, listing, args.version, args.create_version, screenshots, args.mode == 'pull')
        if args.mode == 'pull':
            pull(listing, live, args.out, args.platform)
            result = 'Exported live text to ' + args.out
        else:
            changes, notes = plan(listing, live)
            prefix = 'Create version ' + args.version + '\n' if live['creating'] else ''
            result = prefix + render(changes, notes)
            if args.mode == 'apply':
                applied = apply(client, listing, live, changes, args.version, screenshots)
                result = prefix + render(applied, notes) + '\nApplied %s change(s).' % len(applied)
    except (ConfigError, APIError, OSError, ValueError) as exc:
        result += '\nError: ' + str(exc)
        code = 2 if isinstance(exc, ConfigError) else 1
    try:
        print(result)
    finally:
        if args.summary:
            # Four-space indentation keeps arbitrary listing text from becoming Markdown markup.
            Path(args.summary).write_text('App Store listing: ' + args.mode + '\n\n' +
                                         '\n'.join('    ' + line for line in result.splitlines()) + '\n', encoding='utf-8')
    return code


if __name__ == '__main__':
    sys.exit(main())
