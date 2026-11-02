#!/usr/bin/env python3
# Puts Fuckgram into a decrypted Telegram IPA, once: fuckgram.dylib (the
# loader) is linked into the app, FuckgramCore.dylib is only copied next to it
# in Frameworks. The loader dlopens the core itself, so later cores come from
# the server without touching the IPA again. Sign the result as usual, without
# adding any Fuckgram dylib in the signer.
#
#   python3 tools/inject_fuckgram.py Telegram.ipa [-o Telegram-Fuckgram.ipa]
#                                    [--loader .theos/obj/fuckgram.dylib]
#                                    [--core .theos/obj/FuckgramCore.dylib]
import argparse, os, shutil, sys, tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ipa_macho as m

LOADER, CORE = 'fuckgram.dylib', 'FuckgramCore.dylib'


def drop_links(data, names):
    """Removes load commands whose file name is one of `names`."""
    removed = []
    for base, _ in m.slices(data):
        ncmds, sizeofcmds, commands = m.load_commands(data, base)
        kept, count = bytearray(), 0
        for cmd, off, size in commands:
            if cmd in m.DYLIB_COMMANDS and os.path.basename(m.dylib_name(data, off)) in names:
                removed.append(m.dylib_name(data, off))
                continue
            kept += data[off:off + size]
            count += 1
        start = base + 32
        data[start:start + sizeofcmds] = kept + b'\0' * (sizeofcmds - len(kept))
        m.struct.pack_into('<II', data, base + 16, count, len(kept))
    return removed


def main():
    root = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '.theos', 'obj')
    parser = argparse.ArgumentParser(description='Inject the Fuckgram loader and core into a Telegram IPA.')
    parser.add_argument('ipa')
    parser.add_argument('-o', '--output')
    parser.add_argument('--loader', default=os.path.join(root, LOADER))
    parser.add_argument('--core', default=os.path.join(root, CORE))
    args = parser.parse_args()
    for f in (args.loader, args.core):
        if not os.path.isfile(f):
            sys.exit('%s not found (run `make` first or pass --loader/--core)' % f)

    output = args.output or os.path.splitext(args.ipa)[0] + '-Fuckgram.ipa'
    work = tempfile.mkdtemp(prefix='fuckgram-ipa-')
    try:
        m.unpack(os.path.abspath(args.ipa), work)
        payload = os.path.join(work, 'Payload')
        apps = [d for d in os.listdir(payload) if d.endswith('.app')]
        if len(apps) != 1:
            raise m.InjectError('expected one .app in Payload, found %d' % len(apps))
        app = os.path.join(payload, apps[0])
        frameworks = os.path.join(app, 'Frameworks')
        os.makedirs(frameworks, exist_ok=True)
        # Signers like ESign put injected dylibs in the bundle root.
        for name in (LOADER, CORE):
            if os.path.exists(os.path.join(app, name)):
                os.remove(os.path.join(app, name))
        shutil.copy2(args.loader, os.path.join(frameworks, LOADER))
        shutil.copy2(args.core, os.path.join(frameworks, CORE))

        executable, _ = m.bundle_executable(app)
        data = bytearray(open(executable, 'rb').read())
        m.check_decrypted(data, executable)
        print('%s:' % apps[0])
        for name in drop_links(data, {LOADER, CORE, 'TGExtra.dylib'}):
            print('  removed ' + name)
        m.add_dylib(data, '@executable_path/Frameworks/' + LOADER)
        print('  linked @executable_path/Frameworks/' + LOADER)
        print('  copied Frameworks/' + CORE + ' (not linked, loaded by the loader)')
        mode = os.stat(executable).st_mode
        open(executable, 'wb').write(data)
        os.chmod(executable, mode | 0o755)

        if os.path.exists(output):
            os.remove(output)
        m.pack(work, output)
        print('-> %s' % output)
    except m.InjectError as error:
        sys.exit('error: %s' % error)
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == '__main__':
    main()
