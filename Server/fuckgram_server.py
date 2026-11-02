#!/usr/bin/env python3
"""Fuckgram network server: settings sync and core updates for one owner.

    fuckgram_server.py init                       create keys and the sync key
    fuckgram_server.py serve [--port 8796]        run the HTTP API (behind nginx)
    fuckgram_server.py set-p12 cert.p12           signing identity for published cores
    fuckgram_server.py publish FuckgramCore.dylib [--notes TEXT]
    fuckgram_server.py set-profile x.mobileprovision   profile for OTA builds
    fuckgram_server.py set-base Telegram.ipa           decrypted IPA the OTA builds start from
    fuckgram_server.py list | yank BUILD | rotate-sync-key | show

OTA updates: the tweak posts a fingerprint of the installed app to
/ota/build; ota_builder.py rebuilds it from the base IPA with the newest CI
fuckgram.dylib, signs it, and /ota/<token>/manifest.plist + app.ipa serve
it to iOS for an itms-services install.

State lives in FUCKGRAM_DATA (default /var/lib/fuckgram):
    config.json        sync key hash, signing identity, team id
    ed25519.key        manifest signing key (the public half is built into the core)
    settings.json      synced settings with a revision counter
    releases/<build>/  FuckgramCore.dylib, manifest.json, manifest.sig

The API is mounted under /fuckgram/api/v1 and every call except /ping needs
`Authorization: Bearer <sync key>`. Files put in FUCKGRAM_DATA/files are
served at /files/<name>?key=<sync key> for downloads in a browser.
"""
import argparse, base64, datetime, getpass, hashlib, hmac, json, os, re, secrets
import shutil, subprocess, sys, tempfile, threading, time, urllib.parse, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

from cryptography import x509
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.serialization import pkcs12
from cryptography.x509.oid import NameOID

DATA = os.environ.get('FUCKGRAM_DATA', '/var/lib/fuckgram')
PUBLIC_URL = os.environ.get('FUCKGRAM_PUBLIC_URL', 'https://fuckmmw.space/fuckgram')
PREFIX = '/fuckgram/api/v1'
LDID = os.environ.get('FUCKGRAM_LDID', '/root/theos/toolchain/linux/iphone/bin/ldid')
ZSIGN = os.environ.get('FUCKGRAM_ZSIGN', '/usr/local/bin/zsign')
CORE_NAME = 'FuckgramCore.dylib'
MAX_SETTINGS_BYTES = 256 * 1024
MAX_DIAGNOSTICS_BYTES = 8 * 1024 * 1024
MAX_FINGERPRINT_BYTES = 8 * 1024 * 1024
OTA_KEEP = 3
MAX_CHUNK_BYTES = 64 * 1024 * 1024  # Cloudflare caps a request body at 100 MB
UPLOAD_NAME = re.compile(r'[A-Za-z0-9._-]{1,120}')
INSTALL_PAGE = '''<!doctype html>
<html lang="ru"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Установка Telegram</title>
<style>
 body{font:17px -apple-system,system-ui,sans-serif;margin:0;padding:24px 16px;background:#f2f2f7;color:#000}
 .card{background:#fff;border-radius:12px;padding:16px;max-width:520px;margin:0 auto}
 h1{font-size:22px;margin:0 0 8px} p{color:#6c6c70;margin:0 0 16px}
 a{display:block;text-align:center;padding:12px;border-radius:10px;background:#007aff;color:#fff;text-decoration:none}
</style></head><body><div class="card">
<h1>{title}</h1>
<p>Установится поверх текущего Telegram, данные сохранятся.</p>
<a href="{link}">Установить</a>
</div></body></html>'''
UPLOAD_PAGE = '''<!doctype html>
<html lang="ru"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Fuckgram upload</title>
<style>
 body{font:17px -apple-system,system-ui,sans-serif;margin:0;padding:24px 16px;background:#f2f2f7;color:#000}
 .card{background:#fff;border-radius:12px;padding:16px;max-width:520px;margin:0 auto}
 h1{font-size:22px;margin:0 0 8px} p{color:#6c6c70;margin:0 0 16px}
 input{width:100%;margin-bottom:16px} button{width:100%;padding:12px;border:0;border-radius:10px;background:#007aff;color:#fff;font-size:17px}
 button:disabled{background:#a7c7f7} progress{width:100%;height:8px;margin-top:16px} #log{margin-top:12px;white-space:pre-wrap}
</style></head><body><div class="card">
<h1>Загрузка IPA</h1>
<p>Выбери IPA, подписанный твоим подписывальщиком, с вшитым fuckgram.dylib.</p>
<input type="file" id="file" accept=".ipa,application/octet-stream">
<button id="go">Загрузить</button>
<progress id="bar" value="0" max="1"></progress><div id="log"></div>
</div><script>
const key = new URLSearchParams(location.search).get('key') || '';
const chunk = 32 * 1024 * 1024;
const log = t => document.getElementById('log').textContent = t;
document.getElementById('go').onclick = async () => {
  const file = document.getElementById('file').files[0];
  if (!file) return log('Сначала выбери файл');
  const button = document.getElementById('go'); button.disabled = true;
  const name = file.name.replace(/[^A-Za-z0-9._-]/g, '_');
  const total = Math.ceil(file.size / chunk);
  try {
    for (let i = 0; i < total; i++) {
      log('Кусок ' + (i + 1) + ' из ' + total + '…');
      const body = file.slice(i * chunk, Math.min(file.size, (i + 1) * chunk));
      const r = await fetch('/fuckgram/api/v1/upload/' + name + '/' + i + '?total=' + total + '&key=' + encodeURIComponent(key),
                            {method: 'PUT', body});
      const j = await r.json();
      if (!r.ok) throw new Error(j.error || r.status);
      document.getElementById('bar').value = (i + 1) / total;
      if (j.complete) log('Готово: ' + j.name + ', ' + (j.size / 1e6).toFixed(1) + ' МБ');
    }
  } catch (e) { log('Ошибка: ' + e.message); button.disabled = false; }
};
</script></body></html>'''
# Embedded by the core build: "FGCORE-BUILD:<n>;VERSION:<v>;ABI:<n>;"
BUILD_MARKER = re.compile(rb'FGCORE-BUILD:(\d+);VERSION:([^;\0]{1,32});ABI:(\d+);')

lock = threading.Lock()
jobs = {}            # OTA build jobs by id, newest last
build_lock = threading.Lock()


def run_ota_job(job_id, fingerprint, force):
    import ota_builder

    job = jobs[job_id]
    def log(step):
        job.update(state='building', step=step)
    try:
        cfg = config()
        profile = path('signing.mobileprovision')
        if not cfg.get('p12') or not os.path.isfile(profile):
            raise ota_builder.BuildError('signing identity or profile missing on the server (set-p12, set-profile)')
        if not os.access(ZSIGN, os.X_OK):
            raise ota_builder.BuildError('zsign is not installed on the server (%s)' % ZSIGN)
        with build_lock:
            log('Checking for a newer tweak')
            os.makedirs(path('ota'), exist_ok=True)
            run, dylib = ota_builder.latest_ci_dylib(path('ci'))
            latest, version = ota_builder.dylib_build(dylib)
            if latest <= int(fingerprint.get('tweak_build') or 0) and not force:
                job.update(state='up_to_date', step='', latest_build=latest, latest_version=version)
                return
            _, manifest = ota_builder.build(fingerprint, data_dir=DATA, p12=cfg['p12'],
                                            password=cfg.get('p12_password', ''), profile=profile,
                                            zsign=ZSIGN, log=log)
            prune_ota()
        token = manifest['token']
        manifest_url = '%s/api/v1/ota/%s/manifest.plist' % (PUBLIC_URL, token)
        job.update(state='ready', step='', latest_build=manifest['tweak_build'],
                   latest_version=manifest['tweak_version'],
                   install_url='itms-services://?action=download-manifest&url=' + urllib.parse.quote(manifest_url, safe=''))
    except ota_builder.BuildError as error:
        job.update(state='error', step='', message=str(error))
    except Exception as error:  # report anything else instead of a stuck job
        job.update(state='error', step='', message='%s: %s' % (type(error).__name__, error))


def prune_ota():
    root = path('ota')
    builds = [os.path.join(root, n) for n in os.listdir(root) if os.path.isfile(os.path.join(root, n, 'build.json'))]
    for old in sorted(builds, key=os.path.getmtime)[:-OTA_KEEP]:
        shutil.rmtree(old, ignore_errors=True)


def path(*parts):
    return os.path.join(DATA, *parts)


def now_iso():
    return datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')


def write_atomic(target, data, mode=0o600):
    folder = os.path.dirname(target)
    os.makedirs(folder, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=folder, prefix='.tmp-')
    with os.fdopen(fd, 'wb') as f:
        f.write(data)
    os.chmod(tmp, mode)
    os.replace(tmp, target)


def load_json(target, fallback):
    try:
        with open(target, 'rb') as f:
            return json.load(f)
    except FileNotFoundError:
        return fallback


def save_json(target, value):
    write_atomic(target, json.dumps(value, indent=2, ensure_ascii=False).encode())


def config():
    cfg = load_json(path('config.json'), None)
    if cfg is None:
        sys.exit('not initialized: run `fuckgram_server.py init` first (FUCKGRAM_DATA=%s)' % DATA)
    return cfg


def signing_key():
    with open(path('ed25519.key'), 'rb') as f:
        return serialization.load_pem_private_key(f.read(), password=None)


def public_key_b64(key):
    raw = key.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
    return base64.b64encode(raw).decode()


def key_hash(key):
    return hashlib.sha256(key.encode()).hexdigest()


def new_sync_key():
    return 'fg_' + secrets.token_urlsafe(32)


# ---------------------------------------------------------------- releases

def releases():
    root = path('releases')
    result = []
    for name in os.listdir(root) if os.path.isdir(root) else []:
        manifest = load_json(os.path.join(root, name, 'manifest.json'), None)
        if manifest and not os.path.exists(os.path.join(root, name, 'yanked')):
            result.append(manifest)
    return sorted(result, key=lambda m: m['build'])


def p12_identity(p12_path, password):
    with open(p12_path, 'rb') as f:
        key, cert, _ = pkcs12.load_key_and_certificates(f.read(), password.encode() if password else None)
    if key is None or cert is None:
        raise ValueError('the .p12 has no private key or certificate')
    subject = cert.subject
    team = [a.value for a in subject.get_attributes_for_oid(NameOID.ORGANIZATIONAL_UNIT_NAME)]
    name = [a.value for a in subject.get_attributes_for_oid(NameOID.COMMON_NAME)]
    # cryptography < 42 has no *_utc accessors.
    expires = getattr(cert, 'not_valid_after_utc', None) or cert.not_valid_after
    return (team[0] if team else ''), (name[0] if name else ''), expires


def publish(dylib, notes):
    cfg = config()
    if not cfg.get('p12'):
        sys.exit('no signing identity: run `fuckgram_server.py set-p12 cert.p12` first.\n'
                 'The core must be signed by the same team as the installed IPA, '
                 'otherwise iOS refuses to load it.')
    blob = open(dylib, 'rb').read()
    match = BUILD_MARKER.search(blob)
    if not match:
        sys.exit('%s has no FGCORE-BUILD marker: is it FuckgramCore.dylib?' % dylib)
    build, version, abi = int(match.group(1)), match.group(2).decode(), int(match.group(3))
    known = [m['build'] for m in releases()]
    if known and build <= max(known):
        sys.exit('build %d is not newer than published build %d' % (build, max(known)))

    folder = path('releases', str(build))
    os.makedirs(folder, exist_ok=True)
    target = os.path.join(folder, CORE_NAME)
    shutil.copyfile(dylib, target)
    password = cfg.get('p12_password', '')
    # -K alone exits 0 without signing; -S makes ldid write the signature.
    command = [LDID, '-S', '-K' + cfg['p12']] + (['-U' + password] if password else []) + [target]
    result = subprocess.run(command, capture_output=True, text=True)
    if result.returncode != 0:
        shutil.rmtree(folder, ignore_errors=True)
        sys.exit('ldid failed: %s%s' % (result.stdout, result.stderr))

    signed = open(target, 'rb').read()
    if bytes.fromhex('fade0b01') not in signed:  # CMS blob wrapper of a real signature
        shutil.rmtree(folder, ignore_errors=True)
        sys.exit('ldid did not embed a certificate signature')
    manifest = {
        'build': build,
        'version': version,
        'min_loader_abi': abi,
        'sha256': hashlib.sha256(signed).hexdigest(),
        'size': len(signed),
        'team_id': cfg.get('team_id', ''),
        'notes': notes or '',
        'published_at': now_iso(),
    }
    manifest_bytes = json.dumps(manifest, separators=(',', ':'), ensure_ascii=False).encode()
    write_atomic(os.path.join(folder, 'manifest.json'), manifest_bytes, 0o644)
    write_atomic(os.path.join(folder, 'manifest.sig'), signing_key().sign(manifest_bytes), 0o644)
    os.chmod(target, 0o644)
    print('published build %d (version %s, %.1f MB, team %s)' %
          (build, version, len(signed) / 1e6, manifest['team_id'] or '?'))


# ---------------------------------------------------------------- HTTP API

class Handler(BaseHTTPRequestHandler):
    server_version = 'fuckgram/1'

    def log_message(self, fmt, *args):
        sys.stderr.write('%s %s\n' % (self.headers.get('X-Real-IP', self.client_address[0]), fmt % args))

    def reply(self, status, body):
        data = json.dumps(body, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header('Content-Type', 'application/json; charset=utf-8')
        self.send_header('Content-Length', str(len(data)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(data)

    def authorized(self, query=None):
        header = self.headers.get('Authorization', '')
        token = header[7:] if header.startswith('Bearer ') else ''
        if not token and query:  # plain links opened in Safari carry ?key=
            token = query.get('key', [''])[0]
        expected = config().get('sync_key_sha256', '')
        if token and expected and hmac.compare_digest(key_hash(token), expected):
            return True
        time.sleep(1.0)  # slows down key guessing
        self.reply(401, {'error': 'unauthorized'})
        return False

    def route(self):
        parts = urlsplit(self.path)
        if not parts.path.startswith(PREFIX + '/'):
            return None, None
        return parts.path[len(PREFIX):], parse_qs(parts.query)

    def do_GET(self):
        route, query = self.route()
        if route == '/ping':
            return self.reply(200, {'ok': True, 'server_time': now_iso()})
        match = re.fullmatch(r'/ota/([0-9a-f]{40})/(manifest\.plist|app\.ipa|install)', route or '')
        if match:  # fetched by iOS itself, which cannot send the key: the token is the secret
            return self.send_ota(*match.groups())
        if route == '/uploader':
            if not self.authorized(query):
                return
            data = UPLOAD_PAGE.encode()
            self.send_response(200)
            self.send_header('Content-Type', 'text/html; charset=utf-8')
            self.send_header('Content-Length', str(len(data)))
            self.send_header('Cache-Control', 'no-store')
            self.end_headers()
            return self.wfile.write(data)
        if route is None:
            return self.reply(404, {'error': 'not found'})
        if not self.authorized(query if route.startswith('/files/') else None):
            return
        if route.startswith('/files/'):
            return self.send_file(route[len('/files/'):])
        if route == '/settings':
            with lock:
                return self.reply(200, load_json(path('settings.json'), {'revision': 0, 'settings': {}}))
        if route == '/core/latest':
            return self.core_latest(query)
        match = re.fullmatch(r'/ota/job/([0-9a-f]{16})', route)
        if match:
            job = jobs.get(match.group(1))
            return self.reply(200, job) if job else self.reply(404, {'error': 'no such job'})
        if route == '/diag':
            folder = path('diag')
            names = sorted(n for n in os.listdir(folder) if not n.startswith('.')) if os.path.isdir(folder) else []
            return self.reply(200, {'files': names})
        if route.startswith('/diag/'):
            name = route[len('/diag/'):]
            if re.fullmatch(r'[A-Za-z0-9._-]+', name) and not name.startswith('.') and os.path.isfile(path('diag', name)):
                return self.stream(path('diag', name))
            return self.reply(404, {'error': 'no such file'})
        match = re.fullmatch(r'/core/(\d+)/' + re.escape(CORE_NAME), route)
        if match:
            return self.send_core(match.group(1))
        self.reply(404, {'error': 'not found'})

    def do_POST(self):
        route, query = self.route()
        if route != '/ota/build':
            return self.reply(404, {'error': 'not found'})
        if not self.authorized():
            return
        length = int(self.headers.get('Content-Length') or 0)
        if length <= 0 or length > MAX_FINGERPRINT_BYTES:
            return self.reply(413, {'error': 'body too large or empty'})
        try:
            body = json.loads(self.rfile.read(length))
            fingerprint = body['fingerprint']
            if not fingerprint['bundles'] or not isinstance(fingerprint['files'], list):
                raise ValueError
        except (ValueError, KeyError, TypeError):
            return self.reply(400, {'error': 'expected {"fingerprint": {...}}'})
        job_id = secrets.token_hex(8)
        jobs[job_id] = {'id': job_id, 'state': 'queued', 'step': 'Waiting', 'created_at': now_iso()}
        for old in list(jobs)[:-20]:
            jobs.pop(old, None)
        threading.Thread(target=run_ota_job, args=(job_id, fingerprint, bool(body.get('force'))), daemon=True).start()
        self.reply(200, jobs[job_id])

    # The iOS installer checks the IPA with HEAD before downloading it.
    def do_HEAD(self):
        route, _ = self.route()
        match = re.fullmatch(r'/ota/([0-9a-f]{40})/app\.ipa', route or '')
        if not match:
            return self.reply(404, {'error': 'not found'})
        target = path('ota', match.group(1), 'app.ipa')
        if not os.path.isfile(target):
            return self.reply(404, {'error': 'no such build'})
        self.stream(target)

    def send_ota(self, token, name):
        folder = path('ota', token)
        build = load_json(os.path.join(folder, 'build.json'), None)
        if not build:
            return self.reply(404, {'error': 'no such build'})
        if name == 'app.ipa':
            return self.stream(os.path.join(folder, 'app.ipa'))
        import ota_builder
        if name == 'install':  # https page for links that cannot be itms-services (Telegram, Safari)
            manifest_url = '%s/api/v1/ota/%s/manifest.plist' % (PUBLIC_URL, token)
            link = 'itms-services://?action=download-manifest&url=' + urllib.parse.quote(manifest_url, safe='')
            data = INSTALL_PAGE.replace('{link}', link).replace(
                '{title}', 'Telegram %s + Fuckgram %s' % (build['bundle_version'], build['tweak_version'])).encode()
            content_type = 'text/html; charset=utf-8'
        else:
            data = ota_builder.install_manifest(build, '%s/api/v1/ota/%s/app.ipa' % (PUBLIC_URL, token))
            content_type = 'text/xml'
        self.send_response(200)
        self.send_header('Content-Type', content_type)
        self.send_header('Content-Length', str(len(data)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(data)

    def do_PUT(self):
        route, query = self.route()
        if route == '/diagnostics':
            return self.store_diagnostics()
        if route and route.startswith('/upload/'):
            return self.store_chunk(route[len('/upload/'):], query)
        if route != '/settings':
            return self.reply(404, {'error': 'not found'})
        if not self.authorized():
            return
        length = int(self.headers.get('Content-Length') or 0)
        if length <= 0 or length > MAX_SETTINGS_BYTES:
            return self.reply(413, {'error': 'body too large or empty'})
        try:
            body = json.loads(self.rfile.read(length))
            settings = body['settings']
            if not isinstance(settings, dict):
                raise ValueError
        except (ValueError, KeyError, TypeError):
            return self.reply(400, {'error': 'expected {"base_revision", "settings": {...}}'})
        with lock:
            current = load_json(path('settings.json'), {'revision': 0, 'settings': {}})
            if not body.get('force') and body.get('base_revision') != current['revision']:
                return self.reply(409, dict(current, error='conflict'))
            stored = {
                'revision': current['revision'] + 1,
                'updated_at': now_iso(),
                'device': str(body.get('device', ''))[:80],
                'settings': settings,
            }
            save_json(path('settings.json'), stored)
        self.reply(200, stored)

    # Owner uploads from the browser page at /uploader, in chunks:
    # PUT /upload/<name>/<index>?total=N&key=..., assembled when all arrived.
    def store_chunk(self, rest, query):
        if not self.authorized(query):
            return
        parts = rest.split('/')
        try:
            name, index, total = parts[0], int(parts[1]), int(query.get('total', ['0'])[0])
        except (IndexError, ValueError):
            return self.reply(400, {'error': 'expected /upload/<name>/<index>?total=N'})
        if len(parts) != 2 or not UPLOAD_NAME.fullmatch(name) or name.startswith('.') or not 0 <= index < total <= 64:
            return self.reply(400, {'error': 'bad name or chunk index'})
        length = int(self.headers.get('Content-Length') or 0)
        if length <= 0 or length > MAX_CHUNK_BYTES:
            return self.reply(413, {'error': 'chunk too large or empty'})
        folder = path('uploads', '.' + name + '.parts')
        os.makedirs(folder, exist_ok=True)
        with open(os.path.join(folder, '%03d' % index), 'wb') as f:
            remaining = length
            while remaining:
                block = self.rfile.read(min(remaining, 1 << 20))
                if not block:
                    return self.reply(400, {'error': 'truncated chunk'})
                f.write(block)
                remaining -= len(block)
        with lock:
            have = sorted(os.listdir(folder)) if os.path.isdir(folder) else []
            if len(have) < total:
                return self.reply(200, {'complete': False, 'received': len(have), 'total': total})
            target = path('uploads', name)
            with open(target + '.tmp', 'wb') as out:
                for i in range(total):
                    with open(os.path.join(folder, '%03d' % i), 'rb') as part:
                        shutil.copyfileobj(part, out, 1 << 20)
            os.replace(target + '.tmp', target)
            shutil.rmtree(folder, ignore_errors=True)
        self.reply(200, {'complete': True, 'name': name, 'size': os.path.getsize(target)})

    # Reports from "Diagnose update loading" in the Network menu.
    def store_diagnostics(self):
        if not self.authorized():
            return
        length = int(self.headers.get('Content-Length') or 0)
        if length <= 0 or length > MAX_DIAGNOSTICS_BYTES:
            return self.reply(413, {'error': 'body too large or empty'})
        try:
            report = json.loads(self.rfile.read(length))
        except ValueError:
            return self.reply(400, {'error': 'invalid JSON'})
        name = time.strftime('%Y%m%d-%H%M%S') + '.json'
        save_json(path('diagnostics', name), report)
        self.reply(200, {'stored': name})

    def core_latest(self, query):
        def arg(name, default=''):
            return query.get(name, [default])[0]
        try:
            build, abi = int(arg('build', '0')), int(arg('abi', '0'))
        except ValueError:
            return self.reply(400, {'error': 'build and abi must be integers'})
        candidates = [m for m in releases() if m['min_loader_abi'] <= abi]
        if not candidates or candidates[-1]['build'] <= build:
            return self.reply(200, {'available': False, 'latest_build': candidates[-1]['build'] if candidates else 0})
        manifest = candidates[-1]
        team = arg('team')
        if team and manifest.get('team_id') and team != manifest['team_id']:
            return self.reply(200, {'available': False, 'error': 'team_mismatch',
                                    'server_team': manifest['team_id'], 'device_team': team})
        folder = path('releases', str(manifest['build']))
        self.reply(200, {
            'available': True,
            'manifest': base64.b64encode(open(os.path.join(folder, 'manifest.json'), 'rb').read()).decode(),
            'signature': base64.b64encode(open(os.path.join(folder, 'manifest.sig'), 'rb').read()).decode(),
        })

    def send_core(self, build):
        target = path('releases', build, CORE_NAME)
        if not os.path.isfile(target) or os.path.exists(path('releases', build, 'yanked')):
            return self.reply(404, {'error': 'no such build'})
        self.stream(target)

    # Owner downloads too big for Telegram, such as the injected IPA.
    def send_file(self, name):
        if not re.fullmatch(r'[A-Za-z0-9._-]+', name) or name.startswith('.'):
            return self.reply(404, {'error': 'no such file'})
        target = path('files', name)
        if not os.path.isfile(target):
            return self.reply(404, {'error': 'no such file'})
        self.stream(target, name)

    def stream(self, target, attachment=None):
        size = os.path.getsize(target)
        self.send_response(200)
        self.send_header('Content-Type', 'application/octet-stream')
        self.send_header('Content-Length', str(size))
        self.send_header('Cache-Control', 'no-store')
        if attachment:
            self.send_header('Content-Disposition', 'attachment; filename="%s"' % attachment)
        self.end_headers()
        if self.command == 'HEAD':
            return
        with open(target, 'rb') as f:
            shutil.copyfileobj(f, self.wfile, 1 << 20)


# ---------------------------------------------------------------- commands

def cmd_init(args):
    if os.path.exists(path('config.json')) and not args.force:
        sys.exit('already initialized in %s (use --force to start over)' % DATA)
    os.makedirs(DATA, mode=0o700, exist_ok=True)
    key = Ed25519PrivateKey.generate()
    write_atomic(path('ed25519.key'), key.private_bytes(
        serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))
    sync_key = new_sync_key()
    save_json(path('config.json'), {'sync_key_sha256': key_hash(sync_key), 'created_at': now_iso()})
    print('Sync key (enter it in Fuckgram → Network; shown only once):\n  %s' % sync_key)
    print('Manifest public key (goes into Sources/tgapi/Network/FGServerKey.h):\n  %s' % public_key_b64(key))


def cmd_rotate(args):
    cfg = config()
    sync_key = new_sync_key()
    cfg['sync_key_sha256'] = key_hash(sync_key)
    save_json(path('config.json'), cfg)
    print('New sync key:\n  %s' % sync_key)


def with_issuer_chain(blob, password):
    """Adds the issuing CA (Apple WWDR) when the .p12 holds only the leaf:
    iOS rejects a signature whose CMS does not chain to Apple's root."""
    key, cert, cas = pkcs12.load_key_and_certificates(blob, password.encode() if password else None)
    if cas:
        return blob, 'chain from the .p12'
    try:
        aia = cert.extensions.get_extension_for_class(x509.AuthorityInformationAccess).value
        url = next(d.access_location.value for d in aia
                   if d.access_method == x509.oid.AuthorityInformationAccessOID.CA_ISSUERS)
    except (x509.ExtensionNotFound, StopIteration):
        return blob, 'no issuer URL in the certificate, signing with the leaf only'
    with urllib.request.urlopen(url, timeout=20) as response:
        der = response.read()
    issuer = x509.load_der_x509_certificate(der)
    encryption = (serialization.BestAvailableEncryption(password.encode()) if password
                  else serialization.NoEncryption())
    rebuilt = pkcs12.serialize_key_and_certificates(b'fuckgram', key, cert, [issuer], encryption)
    return rebuilt, 'added issuer %s' % issuer.subject.rfc4514_string()


def cmd_set_p12(args):
    cfg = config()
    password = args.password if args.password is not None else getpass.getpass('p12 password: ')
    team, name, expires = p12_identity(args.p12, password)
    blob, chain_note = with_issuer_chain(open(args.p12, 'rb').read(), password)
    print(chain_note)
    target = path('signing.p12')
    write_atomic(target, blob)
    cfg.update({'p12': target, 'p12_password': password, 'team_id': team, 'identity': name,
                'identity_expires': expires.strftime('%Y-%m-%d')})
    save_json(path('config.json'), cfg)
    print('signing identity: %s (team %s), valid until %s' % (name, team or '?', cfg['identity_expires']))


def cmd_set_profile(args):
    config()
    write_atomic(path('signing.mobileprovision'), open(args.profile, 'rb').read())
    print('profile stored for OTA builds')


def cmd_set_base(args):
    config()
    name = os.path.basename(args.ipa)
    os.makedirs(path('base'), exist_ok=True)
    shutil.copyfile(args.ipa, path('base', name))
    print('base IPA stored as %s' % path('base', name))


def cmd_show(args):
    cfg = config()
    print('data:      %s' % DATA)
    print('identity:  %s (team %s, until %s)' % (cfg.get('identity', '—'), cfg.get('team_id', '—'),
                                                 cfg.get('identity_expires', '—')))
    print('pubkey:    %s' % public_key_b64(signing_key()))
    settings = load_json(path('settings.json'), {'revision': 0})
    print('settings:  revision %d, %s' % (settings['revision'], settings.get('updated_at', 'never')))
    latest = releases()
    print('core:      %s' % ('build %d (%s)' % (latest[-1]['build'], latest[-1]['version']) if latest else 'none'))


def cmd_list(args):
    for m in releases():
        print('%d  %-8s %6.1f MB  %s  %s' % (m['build'], m['version'], m['size'] / 1e6, m['published_at'], m['notes']))


def cmd_yank(args):
    folder = path('releases', str(args.build))
    if not os.path.isdir(folder):
        sys.exit('no build %s' % args.build)
    write_atomic(os.path.join(folder, 'yanked'), b'', 0o644)
    print('build %s is no longer offered' % args.build)


def cmd_serve(args):
    config()
    server = ThreadingHTTPServer((args.host, args.port), Handler)
    server.daemon_threads = True
    print('fuckgram server on %s:%d, data %s' % (args.host, args.port, DATA), flush=True)
    server.serve_forever()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest='command', required=True)
    p = sub.add_parser('init'); p.add_argument('--force', action='store_true'); p.set_defaults(func=cmd_init)
    p = sub.add_parser('serve'); p.add_argument('--host', default='127.0.0.1')
    p.add_argument('--port', type=int, default=8796); p.set_defaults(func=cmd_serve)
    p = sub.add_parser('set-p12'); p.add_argument('p12'); p.add_argument('--password')
    p.set_defaults(func=cmd_set_p12)
    p = sub.add_parser('publish'); p.add_argument('dylib'); p.add_argument('--notes', default='')
    p.set_defaults(func=lambda a: publish(a.dylib, a.notes))
    p = sub.add_parser('set-profile'); p.add_argument('profile'); p.set_defaults(func=cmd_set_profile)
    p = sub.add_parser('set-base'); p.add_argument('ipa'); p.set_defaults(func=cmd_set_base)
    sub.add_parser('list').set_defaults(func=cmd_list)
    sub.add_parser('show').set_defaults(func=cmd_show)
    sub.add_parser('rotate-sync-key').set_defaults(func=cmd_rotate)
    p = sub.add_parser('yank'); p.add_argument('build', type=int); p.set_defaults(func=cmd_yank)
    args = parser.parse_args()
    args.func(args)


if __name__ == '__main__':
    main()
