#!/usr/bin/env python3
# Mach-O load command and IPA (un)packing helpers, copied from SideloadFix's
# tools/inject_ipa.py and used by inject_fuckgram.py.
import argparse, os, plistlib, shutil, stat, struct, sys, tempfile, zipfile

LC_SEGMENT_64 = 0x19
LC_LOAD_DYLIB = 0xC
LC_LOAD_WEAK_DYLIB = 0x80000018
LC_REEXPORT_DYLIB = 0x8000001F
LC_ENCRYPTION_INFO_64 = 0x2C
MH_MAGIC_64 = 0xFEEDFACF
FAT_MAGIC = 0xCAFEBABE
FAT_MAGIC_64 = 0xCAFEBABF
DYLIB_COMMANDS = (LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB, LC_REEXPORT_DYLIB)
DYLIB = 'SideloadFix.dylib'


class InjectError(Exception):
    pass


def slices(data):
    """(offset, size) of every Mach-O in a thin or fat binary."""
    magic = struct.unpack_from('>I', data, 0)[0]
    if magic in (FAT_MAGIC, FAT_MAGIC_64):
        count = struct.unpack_from('>I', data, 4)[0]
        result = []
        for i in range(count):
            if magic == FAT_MAGIC:
                _, _, offset, size, _ = struct.unpack_from('>iiIII', data, 8 + i * 20)
            else:
                _, _, offset, size, _, _ = struct.unpack_from('>iiQQII', data, 8 + i * 32)
            result.append((offset, size))
        return result
    return [(0, len(data))]


def load_commands(data, base):
    magic, _, _, _, ncmds, sizeofcmds = struct.unpack_from('<IiiIII', data, base)
    if magic != MH_MAGIC_64:
        raise InjectError('not a 64-bit Mach-O slice (magic %08x)' % magic)
    offset = base + 32
    commands = []
    for _ in range(ncmds):
        cmd, size = struct.unpack_from('<II', data, offset)
        commands.append((cmd, offset, size))
        offset += size
    return ncmds, sizeofcmds, commands


def dylib_name(data, offset):
    name_offset = struct.unpack_from('<I', data, offset + 8)[0]
    raw = data[offset + name_offset:]
    return raw[:raw.index(b'\0')].decode()


def linked_dylibs(data):
    names = []
    for base, _ in slices(data):
        _, _, commands = load_commands(data, base)
        names += [dylib_name(data, off) for cmd, off, _ in commands if cmd in DYLIB_COMMANDS]
    return names


def check_decrypted(data, path):
    for base, _ in slices(data):
        _, _, commands = load_commands(data, base)
        for cmd, off, _ in commands:
            if cmd == LC_ENCRYPTION_INFO_64 and struct.unpack_from('<I', data, off + 16)[0] != 0:
                raise InjectError('%s is encrypted (App Store build). Use a decrypted IPA.' % path)


def free_header_space(data, base, sizeofcmds, commands):
    first = None
    for cmd, off, _ in commands:
        if cmd != LC_SEGMENT_64:
            continue
        nsects = struct.unpack_from('<I', data, off + 64)[0]
        for i in range(nsects):
            sect = off + 72 + i * 80
            sect_offset = struct.unpack_from('<I', data, sect + 48)[0]
            if sect_offset:
                first = sect_offset if first is None else min(first, sect_offset)
    if first is None:
        raise InjectError('no sections found')
    return first - (32 + sizeofcmds)


def add_dylib(data, path):
    """Appends LC_LOAD_WEAK_DYLIB `path` to every slice, in place."""
    name = path.encode() + b'\0'
    size = (24 + len(name) + 7) & ~7
    command = struct.pack('<IIIIII', LC_LOAD_WEAK_DYLIB, size, 24, 2, 0x10000, 0x10000) + name
    command += b'\0' * (size - len(command))
    for base, _ in slices(data):
        ncmds, sizeofcmds, commands = load_commands(data, base)
        if free_header_space(data, base, sizeofcmds, commands) < size:
            raise InjectError('not enough room in the Mach-O header for another load command')
        end = base + 32 + sizeofcmds
        data[end:end + size] = command
        struct.pack_into('<II', data, base + 16, ncmds + 1, sizeofcmds + size)


def remove_dylibs(data, needle):
    """Drops load commands whose dylib path contains `needle`. Returns the removed paths."""
    removed = []
    for base, _ in slices(data):
        ncmds, sizeofcmds, commands = load_commands(data, base)
        start = base + 32
        kept = bytearray()
        count = 0
        for cmd, off, size in commands:
            if cmd in DYLIB_COMMANDS and needle.lower() in dylib_name(data, off).lower():
                removed.append(dylib_name(data, off))
                continue
            kept += data[off:off + size]
            count += 1
        data[start:start + sizeofcmds] = kept + b'\0' * (sizeofcmds - len(kept))
        struct.pack_into('<II', data, base + 16, count, len(kept))
    return removed


def patch_binary(binary, load_path, remove):
    data = bytearray(open(binary, 'rb').read())
    check_decrypted(data, binary)
    notes = []
    for needle in remove:
        for removed in remove_dylibs(data, needle):
            notes.append('removed ' + removed)
    if any(os.path.basename(n).lower() == DYLIB.lower() for n in linked_dylibs(data)):
        notes.append('%s already linked, left as is' % DYLIB)
    else:
        add_dylib(data, load_path)
        notes.append('linked ' + load_path)
    mode = os.stat(binary).st_mode
    open(binary, 'wb').write(data)
    os.chmod(binary, mode | 0o755)
    return notes


def unpack(ipa, dest):
    """Extracts `ipa`, keeping the file modes and symlinks stored in it."""
    with zipfile.ZipFile(ipa) as archive:
        for entry in archive.infolist():
            path = os.path.realpath(os.path.join(dest, entry.filename))
            if not path.startswith(os.path.realpath(dest) + os.sep):
                raise InjectError('unsafe path in IPA: %s' % entry.filename)
            mode = entry.external_attr >> 16
            if entry.is_dir():
                os.makedirs(path, exist_ok=True)
                continue
            os.makedirs(os.path.dirname(path), exist_ok=True)
            if stat.S_ISLNK(mode):
                os.symlink(archive.read(entry).decode(), path)
                continue
            with archive.open(entry) as src, open(path, 'wb') as dst:
                shutil.copyfileobj(src, dst)
            if mode & 0o777:
                os.chmod(path, mode & 0o777)


def pack(root, output):
    """Zips <root>/Payload into `output`, keeping file modes and symlinks."""
    with zipfile.ZipFile(output, 'w', zipfile.ZIP_DEFLATED) as archive:
        for folder, dirs, files in os.walk(os.path.join(root, 'Payload')):
            dirs.sort()
            for name in sorted(dirs) + sorted(files):
                path = os.path.join(folder, name)
                rel = os.path.relpath(path, root)
                st = os.lstat(path)
                if stat.S_ISDIR(st.st_mode) and not os.path.islink(path):
                    entry = zipfile.ZipInfo(rel + '/')
                    entry.external_attr = (stat.S_IFDIR | 0o755) << 16 | 0x10
                    archive.writestr(entry, b'')
                elif os.path.islink(path):
                    entry = zipfile.ZipInfo(rel)
                    entry.external_attr = (stat.S_IFLNK | 0o777) << 16
                    archive.writestr(entry, os.readlink(path))
                else:
                    entry = zipfile.ZipInfo.from_file(path, rel)
                    entry.compress_type = zipfile.ZIP_DEFLATED
                    with open(path, 'rb') as src, archive.open(entry, 'w') as dst:
                        shutil.copyfileobj(src, dst, 1 << 20)


def bundle_executable(bundle):
    info = plistlib.load(open(os.path.join(bundle, 'Info.plist'), 'rb'))
    return os.path.join(bundle, info['CFBundleExecutable']), info


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    default_dylib = os.path.join(here, '..', 'packages', DYLIB)
    parser = argparse.ArgumentParser(description='Inject %s into a Telegram IPA and its notification extension.' % DYLIB)
    parser.add_argument('ipa')
    parser.add_argument('-o', '--output')
    parser.add_argument('--dylib', default=default_dylib)
    parser.add_argument('--all-extensions', action='store_true', help='inject into every extension, not just notifications')
    parser.add_argument('--remove', action='append', default=[], metavar='NAME',
                        help='also drop already injected dylibs whose path contains NAME')
    parser.add_argument('--keep-old-fixer', action='store_true', help='do not drop sideloadFixer* dylibs')
    parser.add_argument('--plugins', metavar='DIR',
                        help='folder with decrypted .appex bundles to put over the IPA\'s PlugIns before patching')
    args = parser.parse_args()
    if not args.keep_old_fixer:
        args.remove.append('sideloadFixer')

    if not os.path.isfile(args.dylib):
        sys.exit('%s not found at %s (build with `make package FINALPACKAGE=1` or pass --dylib)' % (DYLIB, args.dylib))
    output = args.output or os.path.splitext(args.ipa)[0] + '-SideloadFix.ipa'
    work = tempfile.mkdtemp(prefix='sideloadfix-ipa-')
    try:
        unpack(os.path.abspath(args.ipa), work)
        payload = os.path.join(work, 'Payload')
        apps = [d for d in os.listdir(payload) if d.endswith('.app')]
        if len(apps) != 1:
            raise InjectError('expected one .app in Payload, found %d' % len(apps))
        app = os.path.join(payload, apps[0])

        frameworks = os.path.join(app, 'Frameworks')
        os.makedirs(frameworks, exist_ok=True)
        shutil.copy2(args.dylib, os.path.join(frameworks, DYLIB))

        executable, _ = bundle_executable(app)
        print('%s:' % apps[0])
        for note in patch_binary(executable, '@executable_path/Frameworks/' + DYLIB, args.remove):
            print('  ' + note)

        plugins = os.path.join(app, 'PlugIns')
        if args.plugins:
            for name in sorted(os.listdir(args.plugins)):
                if not name.endswith('.appex'):
                    continue
                target = os.path.join(plugins, name)
                shutil.rmtree(target, ignore_errors=True)
                shutil.copytree(os.path.join(args.plugins, name), target, symlinks=True)
                print('PlugIns/%s: replaced from %s' % (name, args.plugins))
        injected_nse = False
        for name in sorted(os.listdir(plugins)) if os.path.isdir(plugins) else []:
            appex = os.path.join(plugins, name)
            if not name.endswith('.appex'):
                continue
            executable, info = bundle_executable(appex)
            point = info.get('NSExtension', {}).get('NSExtensionPointIdentifier', '')
            is_nse = point == 'com.apple.usernotifications.service'
            if not (is_nse or args.all_extensions):
                continue
            print('PlugIns/%s (%s):' % (name, point or 'extension'))
            # Extensions live in <app>/PlugIns/<x>.appex/, the app's Frameworks two levels up.
            try:
                notes = patch_binary(executable, '@executable_path/../../Frameworks/' + DYLIB, args.remove)
            except InjectError as error:
                # The app is what crashes; an extension we can't patch only means generic pushes.
                print('  skipped: %s' % error)
                continue
            for note in notes:
                print('  ' + note)
            injected_nse = injected_nse or is_nse
        if not injected_nse:
            print('warning: notification service extension not patched; pushes will show '
                  '"You have a new message" (pass decrypted extensions with --plugins)')

        if os.path.exists(output):
            os.remove(output)
        pack(work, os.path.abspath(output))
        print('\nDone: %s\nSign it as usual, and do not add %s in the signer again.' % (output, DYLIB))
    except InjectError as error:
        sys.exit('error: %s' % error)
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == '__main__':
    main()
