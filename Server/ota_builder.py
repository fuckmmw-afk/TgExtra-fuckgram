"""Builds a signed Telegram IPA with the latest fuckgram.dylib for OTA install.

The base is a decrypted, unmodified IPA in DATA/base/. The phone sends a
fingerprint of the installed copy (made by the user's signer): every bundle's
Info.plist, file list, entitlements and non-system load commands, plus where
fuckgram.dylib lies and which profile is embedded. The builder reproduces
that install on the base IPA with the newest CI build of the tweak and signs
it with the owner's certificate, so bundle ids, app groups and extensions
stay exactly as the signer made them (notifications depend on that).
"""
import base64, hashlib, json, os, plistlib, re, shutil, stat, struct, subprocess, tempfile, zipfile

REPO = 'fuckmmw-afk/TgExtra-fuckgram'
WORKFLOW = 'CI build'
ARTIFACT = 'fuckgram-dylib'
DYLIB = 'fuckgram.dylib'
BUILD_MARKER = re.compile(rb'FGCORE-BUILD:(\d+);VERSION:([^;\0]{1,32});')

LC_SEGMENT_64 = 0x19
LC_CODE_SIGNATURE = 0x1D
LOAD_COMMANDS = {0xC: 'load', 0x80000018: 'weak', 0x8000001F: 'reexport', 0x80000023: 'upward'}
FAT_MAGICS = (0xCAFEBABE, 0xCAFEBABF)


class BuildError(Exception):
    pass


# ------------------------------------------------------------------ Mach-O

def slices(data):
    magic = struct.unpack_from('>I', data, 0)[0]
    if magic in FAT_MAGICS:
        count = struct.unpack_from('>I', data, 4)[0]
        if magic == 0xCAFEBABE:
            return [struct.unpack_from('>iiIII', data, 8 + i * 20)[2] for i in range(count)]
        return [struct.unpack_from('>iiQQII', data, 8 + i * 32)[2] for i in range(count)]
    return [0]


def is_macho(path):
    try:
        with open(path, 'rb') as f:
            head = f.read(4)
    except OSError:
        return False
    return len(head) == 4 and (struct.unpack('<I', head)[0] == 0xFEEDFACF or struct.unpack('>I', head)[0] in FAT_MAGICS)


def commands(data, base):
    ncmds, sizeofcmds = struct.unpack_from('<II', data, base + 16)
    offset, result = base + 32, []
    for _ in range(ncmds):
        cmd, size = struct.unpack_from('<II', data, offset)
        result.append((cmd, offset, size))
        offset += size
    return ncmds, sizeofcmds, result


def dylib_name(data, offset):
    start = offset + struct.unpack_from('<I', data, offset + 8)[0]
    return bytes(data[start:data.index(b'\0', start)]).decode()


def external_dylibs(data):
    """[(kind, path)] of non-system libraries, from the first slice."""
    _, _, cmds = commands(data, slices(data)[0])
    found = []
    for cmd, off, _ in cmds:
        if cmd in LOAD_COMMANDS:
            name = dylib_name(data, off)
            if not name.startswith(('/System/', '/usr/')):
                found.append((LOAD_COMMANDS[cmd], name))
    return found


def add_dylib(data, kind, path):
    cmd = next(c for c, k in LOAD_COMMANDS.items() if k == kind)
    name = path.encode() + b'\0'
    size = (24 + len(name) + 7) & ~7
    blob = struct.pack('<IIIIII', cmd, size, 24, 2, 0x10000, 0x10000) + name
    blob += b'\0' * (size - len(blob))
    for base in slices(data):
        ncmds, sizeofcmds, cmds = commands(data, base)
        first = min((struct.unpack_from('<I', data, off + 72 + i * 80 + 48)[0]
                     for c, off, _ in cmds if c == LC_SEGMENT_64
                     for i in range(struct.unpack_from('<I', data, off + 64)[0])
                     if struct.unpack_from('<I', data, off + 72 + i * 80 + 48)[0]), default=None)
        if first is None or first - (32 + sizeofcmds) < size:
            raise BuildError('no room for another load command')
        end = base + 32 + sizeofcmds
        data[end:end + size] = blob
        struct.pack_into('<II', data, base + 16, ncmds + 1, sizeofcmds + size)


# ------------------------------------------------------------------ inputs

def latest_ci_dylib(cache):
    """(run id, path) of fuckgram.dylib from the newest successful CI run on main."""
    out = subprocess.run(['gh', 'run', 'list', '-R', REPO, '-w', WORKFLOW, '-b', 'main', '-s', 'success',
                          '-L', '1', '--json', 'databaseId'], capture_output=True, text=True)
    runs = json.loads(out.stdout or '[]') if out.returncode == 0 else []
    if not runs:
        raise BuildError('no successful CI build found: %s' % out.stderr.strip())
    run = str(runs[0]['databaseId'])
    folder = os.path.join(cache, run)
    target = os.path.join(folder, DYLIB)
    if not os.path.isfile(target):
        tmp = folder + '.tmp'
        shutil.rmtree(tmp, ignore_errors=True)
        out = subprocess.run(['gh', 'run', 'download', run, '-R', REPO, '-n', ARTIFACT, '-D', tmp],
                             capture_output=True, text=True)
        if out.returncode != 0 or not os.path.isfile(os.path.join(tmp, DYLIB)):
            raise BuildError('cannot download the CI artifact: %s' % out.stderr.strip())
        shutil.rmtree(folder, ignore_errors=True)
        os.replace(tmp, folder)
    return run, target


def dylib_build(path):
    match = BUILD_MARKER.search(open(path, 'rb').read())
    if not match:
        raise BuildError('CI dylib has no build marker')
    return int(match.group(1)), match.group(2).decode()


def find_base(base_dir, version, build):
    for name in sorted(os.listdir(base_dir)) if os.path.isdir(base_dir) else []:
        if not name.endswith('.ipa'):
            continue
        with zipfile.ZipFile(os.path.join(base_dir, name)) as z:
            info = next((n for n in z.namelist() if re.fullmatch(r'Payload/[^/]+\.app/Info\.plist', n)), None)
            plist = plistlib.loads(z.read(info)) if info else {}
        if plist.get('CFBundleShortVersionString') == version and str(plist.get('CFBundleVersion')) == str(build):
            return os.path.join(base_dir, name)
    raise BuildError('no base IPA for Telegram %s (%s) on the server' % (version, build))


# ------------------------------------------------------------------ build

def unpack(ipa, dest):
    with zipfile.ZipFile(ipa) as archive:
        for entry in archive.infolist():
            target = os.path.realpath(os.path.join(dest, entry.filename))
            if not target.startswith(os.path.realpath(dest) + os.sep):
                raise BuildError('unsafe path in base IPA')
            mode = entry.external_attr >> 16
            if entry.is_dir():
                os.makedirs(target, exist_ok=True)
                continue
            os.makedirs(os.path.dirname(target), exist_ok=True)
            if stat.S_ISLNK(mode):
                os.symlink(archive.read(entry).decode(), target)
                continue
            with archive.open(entry) as src, open(target, 'wb') as dst:
                shutil.copyfileobj(src, dst, 1 << 20)
            os.chmod(target, (mode & 0o777) or 0o644)


def pack(root, output):
    with zipfile.ZipFile(output, 'w', zipfile.ZIP_DEFLATED, compresslevel=5) as archive:
        for folder, dirs, files in os.walk(os.path.join(root, 'Payload')):
            dirs.sort()
            for name in sorted(dirs) + sorted(files):
                full = os.path.join(folder, name)
                rel = os.path.relpath(full, root)
                if os.path.islink(full):
                    entry = zipfile.ZipInfo(rel)
                    entry.external_attr = (stat.S_IFLNK | 0o777) << 16
                    archive.writestr(entry, os.readlink(full))
                elif os.path.isdir(full):
                    entry = zipfile.ZipInfo(rel + '/')
                    entry.external_attr = (stat.S_IFDIR | 0o755) << 16 | 0x10
                    archive.writestr(entry, b'')
                else:
                    entry = zipfile.ZipInfo.from_file(full, rel)
                    entry.compress_type = zipfile.ZIP_DEFLATED
                    with open(full, 'rb') as src, archive.open(entry, 'w') as dst:
                        shutil.copyfileobj(src, dst, 1 << 20)


def bundle_files(app):
    result = set()
    for folder, _, files in os.walk(app):
        for name in files:
            rel = os.path.relpath(os.path.join(folder, name), app)
            result.add(rel)
    return result


def reproducible(rel, written):
    """Files the builder writes itself instead of taking from the base IPA."""
    name = os.path.basename(rel)
    return (rel.startswith('_CodeSignature/') or '/_CodeSignature/' in rel or name == 'embedded.mobileprovision'
            or name == DYLIB or rel in written)


def build(fingerprint, *, data_dir, p12, password, profile, ldid, log):
    """Returns (ipa path, manifest dict). `log(step)` reports progress."""
    app_fp = fingerprint['bundles'][0]
    info = plistlib.loads(base64.b64decode(app_fp['info_plist']))
    profile_bytes = open(profile, 'rb').read()
    if fingerprint.get('profile_sha256') and fingerprint['profile_sha256'] != hashlib.sha256(profile_bytes).hexdigest():
        raise BuildError('the profile on the server differs from the one the app was installed with')
    entitlements = {b['entitlements'] for b in fingerprint['bundles']}
    if len(entitlements) != 1:
        raise BuildError('extensions are signed with different entitlements than the app; not supported yet')

    log('Fetching the latest tweak build')
    run, dylib = latest_ci_dylib(os.path.join(data_dir, 'ci'))
    tweak_build, tweak_version = dylib_build(dylib)
    base = find_base(os.path.join(data_dir, 'base'), info.get('CFBundleShortVersionString'), info.get('CFBundleVersion'))

    os.makedirs(os.path.join(data_dir, 'ota'), exist_ok=True)
    work = tempfile.mkdtemp(prefix='ota-', dir=os.path.join(data_dir, 'ota'))
    try:
        log('Unpacking Telegram')
        unpack(base, work)
        payload = os.path.join(work, 'Payload')
        apps = [d for d in os.listdir(payload) if d.endswith('.app')]
        if len(apps) != 1:
            raise BuildError('base IPA must contain one app')
        app = os.path.join(payload, apps[0])

        log('Matching the installed copy')
        device = {f['path'] for f in fingerprint['files']}
        written = {os.path.join(b['path'], 'Info.plist') for b in fingerprint['bundles']}
        present = bundle_files(app)
        for rel in sorted(present - device):
            if not reproducible(rel, written):
                os.remove(os.path.join(app, rel))  # the signer dropped it
        missing = sorted(rel for rel in device - present if not reproducible(rel, written))
        if missing:
            raise BuildError('the installed app has files the base IPA lacks: %s' % ', '.join(missing[:5]))
        for bundle in fingerprint['bundles']:
            folder = os.path.join(app, bundle['path'])
            if not os.path.isdir(folder):
                raise BuildError('bundle %s is missing in the base IPA' % bundle['path'])
            with open(os.path.join(folder, 'Info.plist'), 'wb') as f:
                f.write(base64.b64decode(bundle['info_plist']))
            if bundle.get('has_profile'):
                with open(os.path.join(folder, 'embedded.mobileprovision'), 'wb') as f:
                    f.write(profile_bytes)

        log('Injecting fuckgram.dylib')
        for rel in fingerprint['dylib_locations']:
            shutil.copyfile(dylib, os.path.join(app, rel))
        for bundle in fingerprint['bundles']:
            binary = os.path.join(app, bundle['path'], bundle['executable'])
            data = bytearray(open(binary, 'rb').read())
            have = set(external_dylibs(data))
            for kind, name in bundle['dylibs']:
                if (kind, name) in have:
                    continue
                if os.path.basename(name) != DYLIB:
                    raise BuildError('%s links %s, which the builder cannot reproduce' % (bundle['path'] or 'app', name))
                add_dylib(data, kind, name)
            with open(binary, 'wb') as f:
                f.write(data)

        log('Signing')
        ents = os.path.join(work, 'entitlements.plist')
        with open(ents, 'w') as f:
            f.write(entitlements.pop())
        for folder, _, files in os.walk(app):  # loose libraries ldid would leave unsigned
            for name in files:
                full = os.path.join(folder, name)
                if name.endswith('.dylib') and is_macho(full):
                    subprocess.run([ldid, '-S', '-K' + p12] + (['-U' + password] if password else []) + [full],
                                   check=True, capture_output=True)
        result = subprocess.run([ldid, '-S' + ents, '-K' + p12] + (['-U' + password] if password else []) + [app],
                                capture_output=True, text=True)
        if result.returncode != 0:
            raise BuildError('signing failed: %s' % (result.stderr or result.stdout).strip()[:300])

        log('Packing')
        token = hashlib.sha256(os.urandom(32)).hexdigest()[:40]
        out_dir = os.path.join(data_dir, 'ota', token)
        os.makedirs(out_dir)
        ipa = os.path.join(out_dir, 'app.ipa')
        pack(work, ipa)
        manifest = {
            'token': token,
            'run': run,
            'tweak_build': tweak_build,
            'tweak_version': tweak_version,
            'bundle_id': info['CFBundleIdentifier'],
            'bundle_version': info.get('CFBundleShortVersionString', ''),
            'title': info.get('CFBundleDisplayName') or info.get('CFBundleName') or 'Telegram',
        }
        with open(os.path.join(out_dir, 'build.json'), 'w') as f:
            json.dump(manifest, f)
        return ipa, manifest
    finally:
        shutil.rmtree(work, ignore_errors=True)


def install_manifest(manifest, ipa_url):
    return plistlib.dumps({'items': [{
        'assets': [{'kind': 'software-package', 'url': ipa_url}],
        'metadata': {
            'bundle-identifier': manifest['bundle_id'],
            'bundle-version': manifest['bundle_version'],
            'kind': 'software',
            'title': '%s + Fuckgram %s' % (manifest['title'], manifest['tweak_version']),
        },
    }]})
