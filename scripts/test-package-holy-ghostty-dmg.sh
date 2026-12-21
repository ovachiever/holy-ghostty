#!/bin/bash
# Executed isolated contract tests, not Apple notarization or app launch tests.
set -euo pipefail
ROOT_DIR=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd -P)
mkdir -p "$ROOT_DIR/.dev"
TEST_DIR=$(mktemp -d "$ROOT_DIR/.dev/test-package.XXXXXX")
python3 - "$ROOT_DIR" "$TEST_DIR" <<'PY'
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import struct
import subprocess
import sys

root, workspace = map(Path, sys.argv[1:])
mock = r'''#!/usr/bin/python3
import json, os, pathlib, plistlib, struct, sys
name = pathlib.Path(sys.argv[0]).resolve().name
base = pathlib.Path(sys.argv[0]).resolve().parent
args = sys.argv[1:]
config = json.loads((base / 'config.json').read_text())
with (base / 'calls.jsonl').open('a') as f:
    f.write(json.dumps([name, args]) + '\n')
failure = config.get('failure')
if failure == name or failure == name + ':' + (args[0] if args else ''):
    sys.exit(42)
if name == 'core':
    assert args[0] in ('verify', 'verify-app'), args
    if args[0] == 'verify-app':
        assert pathlib.Path(args[1]).is_file()
        if failure == 'linked-core': sys.exit(42)
elif name == 'xcodebuild':
    assert '-configuration' in args and args[args.index('-configuration')+1] == 'ReleaseLocal'
    assert 'CODE_SIGNING_ALLOWED=NO' in args
    assert 'ARCHS=arm64 x86_64' in args and 'ONLY_ACTIVE_ARCH=NO' in args
    out = pathlib.Path(next(a.split('=',1)[1] for a in args if a.startswith('CONFIGURATION_BUILD_DIR=')))
    assert base.parent / '.dev' in out.parents, out
    assert all('/Applications' not in a for a in args)
    packages = pathlib.Path(args[args.index('-derivedDataPath')+1]) / 'SourcePackages'
    assert ('-disableAutomaticPackageResolution' in args) == config['cached']
    if config['cached']:
        assert (packages / 'checkouts/fixture/Package.swift').read_text() == 'verified package\n'
    else:
        assert not packages.exists()
    app = out / 'Holy Ghostty.app'
    contents = app / 'Contents'
    (contents / 'MacOS').mkdir(parents=True)
    (contents / 'Resources').mkdir()
    (contents / 'Resources/holy-shoggoth.py').write_text('print("sealed script")\n')
    info = {'CFBundleIdentifier': 'wrong' if failure == 'bundle-id' else 'org.holyghostty.app',
            'CFBundleShortVersionString': '0.0.0' if failure == 'version' else '1.0.0'}
    (contents / 'Info.plist').write_bytes(plistlib.dumps(info))
    # Valid magic/CPU header for file(1) detection; never executable/launched.
    macho = struct.pack('<8I', 0xfeedfacf, 0x100000c, 0, 2, 0, 0, 0, 0)
    (contents / 'MacOS/holy-ghostty').write_bytes(macho)
    fw = contents / 'Frameworks/Test.framework/Versions/A'
    fw.mkdir(parents=True)
    (fw / 'Test').write_bytes(macho)
    (fw.parent.parent / 'Versions/Current').symlink_to('A')
    (fw.parent.parent / 'Test').symlink_to('Versions/Current/Test')
    (contents / 'Resources/helper').write_bytes(macho)
elif name == 'codesign':
    assert not ('--deep' in args and '--sign' in args), 'deep signing forbidden'
    if '--display' in args:
        print('Authority=' + ('wrong' if failure == 'authority' else 'Developer ID Application: Fixture (TEST123)'))
        if failure != 'timestamp': print('Timestamp=Dec 14, 2026 at 1:00:00 PM')
        print('CodeDirectory v=20500 size=100 flags=' + ('0x0(none)' if failure == 'runtime' else '0x10000(runtime)'))
    if '--sign' in args:
        assert '--timestamp' in args or '--timestamp=none' in args
        if not args[-1].endswith('.dmg'): assert '--options' in args and 'runtime' in args
elif name == 'notarytool':
    assert args[0] == 'submit' and '--wait' in args and '--keychain-profile' in args
    assert '--output-format' in args and args[-1] == 'plist'
    is_dmg = args[1].endswith('.dmg')
    if failure == 'dmg-notary' and is_dmg: sys.exit(42)
    status = 'Invalid' if failure == 'notary-rejected' else 'Accepted'
    sys.stdout.buffer.write(plistlib.dumps({'status': status, 'id':'fixture-submission'}))
elif name == 'stapler':
    assert args[0] in ('staple','validate')
    target = pathlib.Path(args[1])
    if failure == 'dmg-staple' and target.suffix == '.dmg': sys.exit(42)
    if args[0] == 'staple':
        if target.is_dir(): (target / 'Contents/fixture-ticket').write_text('stapled')
        else:
            with target.open('ab') as f: f.write(b'\nDMG-TICKET')
    elif target.is_dir(): assert (target / 'Contents/fixture-ticket').exists()
    else: assert target.read_bytes().endswith(b'DMG-TICKET')
elif name == 'hdiutil':
    sub = args[0]
    if sub == 'create':
        assert args[args.index('-format')+1] == 'UDRW'
        assert args[args.index('-fs')+1] == 'HFS+'
        layout = pathlib.Path(args[args.index('-srcfolder')+1])
        assert sorted(p.name for p in layout.iterdir()) == [
            '.VolumeIcon.icns', '.background', 'Applications', 'Holy Ghostty.app'
        ]
        assert (layout / '.background/dmg-background-144dpi.png').is_file()
        assert (layout / '.VolumeIcon.icns').is_file()
        assert os.readlink(layout / 'Applications') == '/Applications'
        if not config.get('local'):
            assert (layout / 'Holy Ghostty.app/Contents/fixture-ticket').is_file(), 'app ticket absent from DMG'
        (base / 'staged_layout.txt').write_text(str(layout))
        pathlib.Path(args[-1]).write_bytes(b'RW-DMG-FIXTURE')
    elif sub == 'attach':
        assert '-nobrowse' in args and '-noautoopen' in args and '-readwrite' in args
        mnt = pathlib.Path(args[args.index('-mountpoint')+1])
        src_layout = pathlib.Path((base / 'staged_layout.txt').read_text())
        for item in src_layout.iterdir():
            dst = mnt / item.name
            if item.is_symlink():
                dst.symlink_to(os.readlink(item))
            elif item.is_dir():
                import shutil as _sh
                _sh.copytree(item, dst, symlinks=True)
            else:
                dst.write_bytes(item.read_bytes())
    elif sub == 'detach':
        mnt = pathlib.Path(args[-1])
        ds = (mnt / '.DS_Store').read_bytes()
        assert len(ds) == 10244 and ds[:8] == b'\x00\x00\x00\x01Bud1'
        assert (base / 'setfile_c.txt').is_file(), 'SetFile -a C must run before detach'
    elif sub == 'convert':
        assert args[args.index('-format')+1] == 'UDZO'
        out_dmg = pathlib.Path(args[args.index('-o')+1])
        if failure != 'empty-image':
            out_dmg.write_bytes(b'DMG-FIXTURE')
    else:
        raise AssertionError(('hdiutil', args))
elif name == 'setfile':
    assert args[0] == '-a' and args[1] in ('V', 'C')
    if args[1] == 'C':
        (base / 'setfile_c.txt').write_text(args[2])
elif name == 'spctl':
    assert '-a' in args and '-vvv' in args
    if args[-1].endswith('.dmg'):
        assert args[args.index('-t')+1] == 'open'
        assert '--context' in args and 'context:primary-signature' in args
        if failure == 'dmg-gatekeeper': sys.exit(42)
    else: assert args[args.index('-t')+1] == 'execute'
else: raise AssertionError(name)
'''

passed = 0

def run_case(name, failure=None, overrides=None, flags=(), ok=False, local=False, expected=None, forbidden=None, cache=None, cache_suffix=''):
    global passed
    repo = workspace / name
    scripts = repo / 'scripts'
    tools = repo / 'mock-tools'
    scripts.mkdir(parents=True)
    tools.mkdir()
    shutil.copy2(root / 'scripts/package-holy-ghostty-dmg.sh', scripts)
    shutil.copy2(root / 'scripts/build-holy-ghostty-dmg-style.py', scripts)
    (tools / 'config.json').write_text(json.dumps({'failure':failure,'local':local,'cached':cache == 'valid'}))
    for tool in ('core','xcodebuild','codesign','notarytool','stapler','hdiutil','setfile','spctl'):
        path = tools / tool
        path.write_text(mock)
        path.chmod(0o755)
    (scripts / 'build-holy-ghostty-core.sh').symlink_to(tools / 'core')
    macos = repo / 'macos'
    (macos / 'GhosttyKit.xcframework').mkdir(parents=True)
    (macos / 'GhosttyKit.xcframework/.holy-ghostty-core').write_text('input_sha256='+'a'*64+'\n')
    shutil.copy2(root / 'macos/GhosttyReleaseLocal.entitlements', macos)
    upstream = repo / 'dist/macos/update_appcast_tag.py'
    upstream.parent.mkdir(parents=True)
    shutil.copy2(root / 'dist/macos/update_appcast_tag.py', upstream)
    upstream_bytes = upstream.read_bytes()
    # Isolate the fixture from host-level ignores such as dist/.
    (repo / '.gitignore').write_text('!dist/\n!dist/**\n')
    subprocess.run(['git','init','-q',str(repo)],check=True)
    subprocess.run(['git','-C',str(repo),'add','dist/macos/update_appcast_tag.py'],check=True)
    subprocess.run(['git','-C',str(repo),'-c','user.name=Fixture','-c','user.email=fixture@invalid',
                    'commit','-q','--allow-empty','-m','fixture'],check=True)
    env = os.environ.copy()
    # Do not inherit operator signing or testing overrides.
    for key in list(env):
        if key.startswith('HOLY_'): del env[key]
    env.update(HOLY_GHOSTTY_TESTING='1', HOLY_DEVELOPER_ID_APPLICATION='Developer ID Application: Fixture (TEST123)',
               HOLY_NOTARY_PROFILE='fixture-profile', HOLY_AGENT_DO_MIN_REF='v1.2.3')
    for tool in ('xcodebuild','codesign','notarytool','stapler','hdiutil','setfile','spctl'):
        env['HOLY_GHOSTTY_'+tool.upper()] = str(tools/tool)
    env.update(overrides or {})
    if cache:
        source = repo / 'source packages'
        if cache in ('valid', 'symlink'):
            package = source / 'checkouts/fixture/Package.swift'
            package.parent.mkdir(parents=True)
            package.write_text('verified package\n')
        elif cache == 'file':
            source.write_text('not a directory')
        if cache in ('symlink', 'dangling-symlink'):
            link = repo / 'cache-link'
            link.symlink_to(source)
            source = link
        env['HOLY_SOURCE_PACKAGES_CACHE'] = str(source) + cache_suffix
    dest = repo / '.dev/dist'
    dest.parent.mkdir(exist_ok=True)
    if failure == 'existing-dist':
        dest.mkdir()
        (dest/'previous').write_text('preserve')
    if failure == 'symlink-dist': dest.symlink_to('/Applications')
    if failure == 'dangling-dist': dest.symlink_to(repo/'missing-output')
    result = subprocess.run([str(scripts/'package-holy-ghostty-dmg.sh'),'1.0.0',*flags],env=env,
                            stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True)
    (repo/'result.log').write_text(result.stdout)
    calls = [json.loads(line) for line in (tools/'calls.jsonl').read_text().splitlines()] if (tools/'calls.jsonl').exists() else []
    assert (result.returncode == 0) == ok, (name, result.returncode, result.stdout)
    if expected: assert expected in result.stdout, (name,result.stdout)
    if forbidden: assert not any(call[0] == forbidden for call in calls), (name,calls)
    assert upstream.read_bytes() == upstream_bytes, name
    assert subprocess.check_output(['git','-C',str(repo),'status','--porcelain','--untracked-files=no'],text=True) == '', name
    if cache == 'valid':
        assert (source/'checkouts/fixture/Package.swift').read_text() == 'verified package\n'
    if not ok:
        stage = {
            'core': 'core', 'xcodebuild': 'xcodebuild', 'bundle-id': 'xcodebuild',
            'version': 'xcodebuild', 'linked-core': 'core', 'codesign': 'codesign',
            'runtime': 'codesign', 'timestamp': 'codesign', 'authority': 'codesign',
            'notarytool': 'notarytool', 'notary-rejected': 'notarytool',
            'stapler:staple': 'stapler', 'stapler:validate': 'stapler', 'spctl': 'spctl',
            'hdiutil': 'hdiutil', 'empty-image': 'hdiutil', 'dmg-notary': 'notarytool',
            'dmg-staple': 'stapler', 'dmg-gatekeeper': 'spctl',
        }.get(failure)
        if stage:
            assert any(t == stage for t,a in calls), (name, 'did not reach intended failure', calls)
        if failure and failure.startswith('dmg-'):
            assert any(t == stage and any(a.endswith('.dmg') for a in args) for t,args in calls), name
        if failure == 'linked-core': assert any(t=='core' and a[0]=='verify-app' for t,a in calls), name
        if failure == 'existing-dist': assert (dest/'previous').read_text() == 'preserve'
        elif failure == 'symlink-dist': assert os.readlink(dest) == '/Applications'
        elif failure == 'dangling-dist': assert os.readlink(dest) == str(repo/'missing-output')
        else: assert not dest.exists() and not dest.is_symlink(), name
        assert not list(repo.glob('.dev/**/RELEASE-MANIFEST.json')), name
    else:
        dest = next(repo.glob('.dev/holy-ghostty-package.*/local-layout')) if local else dest
        manifest = json.loads((dest/'RELEASE-MANIFEST.json').read_text())
        dmg = dest/'Holy-Ghostty-1.0.0.dmg'
        digest = hashlib.sha256(dmg.read_bytes()).hexdigest()
        assert manifest['version'] == '1.0.0'
        assert manifest['core_fingerprint'] == 'a'*64
        assert manifest['minimum_agent_do_ref'] == 'v1.2.3'
        assert manifest['git_commit'] == subprocess.check_output(['git','-C',str(repo),'rev-parse','HEAD'],text=True).strip()
        assert manifest['sha256'] == digest
        assert manifest['testing'] is True and manifest['release_ready'] is False
        assert manifest['local_unsigned'] == local
        assert manifest['source_dirty'] is False
        assert (dest/(dmg.name+'.sha256')).read_text() == digest+'  '+dmg.name+'\n'
        assert calls[0] == ['core',['verify']]
        signs = [args[-1] for tool,args in calls if tool=='codesign' and '--sign' in args]
        app_sign = next(i for i,p in enumerate(signs) if p.endswith('Holy Ghostty.app'))
        assert any(p.endswith('Test.framework/Versions/A/Test') for p in signs[:app_sign])
        assert any(p.endswith('Test.framework') for p in signs[:app_sign])
        assert any(p.endswith('Resources/helper') for p in signs[:app_sign])
        assert not any(p.endswith('.py') for p in signs), 'scripts must use enclosing resource seal'
        if local:
            assert not (repo/'.dev/dist').exists()
            assert not any(t in ('notarytool','stapler','spctl') for t,a in calls)
        else:
            assert len([1 for t,a in calls if t=='notarytool']) == 2
            assert len([1 for t,a in calls if t=='spctl']) == 2
            assert dmg.read_bytes().endswith(b'DMG-TICKET'), 'checksum must cover stapled image'
    passed += 1
    print('PASS',name,flush=True)

run_case('missing-identity',overrides={'HOLY_DEVELOPER_ID_APPLICATION':''},expected='explicit Developer ID',forbidden='xcodebuild')
run_case('adhoc-refused',overrides={'HOLY_DEVELOPER_ID_APPLICATION':'-'},expected='explicit Developer ID',forbidden='xcodebuild')
run_case('missing-profile',overrides={'HOLY_NOTARY_PROFILE':''},expected='HOLY_NOTARY_PROFILE',forbidden='xcodebuild')
run_case('missing-minimum',overrides={'HOLY_AGENT_DO_MIN_REF':''},expected='HOLY_AGENT_DO_MIN_REF',forbidden='xcodebuild')
run_case('skip-alone',flags=('--skip-notarize',),expected='used together',forbidden='xcodebuild')
run_case('unsigned-alone',flags=('--local-unsigned',),expected='used together',forbidden='xcodebuild')
run_case('missing-mock',overrides={'HOLY_GHOSTTY_NOTARYTOOL':''},expected='HOLY_GHOSTTY_NOTARYTOOL',forbidden='xcodebuild')
for name, failure, forbidden in [
    ('unverified-core','core','xcodebuild'), ('build-failed','xcodebuild','codesign'),
    ('wrong-id','bundle-id','codesign'), ('wrong-version','version','codesign'),
    ('linked-core-mismatch','linked-core','codesign'),
    ('sign-failed','codesign','notarytool'), ('runtime-absent','runtime','notarytool'),
    ('timestamp-absent','timestamp','notarytool'), ('authority-wrong','authority','notarytool'),
    ('notary-failed','notarytool','hdiutil'), ('notary-rejected','notary-rejected','hdiutil'),
    ('staple-failed','stapler:staple','hdiutil'), ('validate-failed','stapler:validate','hdiutil'),
    ('app-gatekeeper-failed','spctl','hdiutil'), ('image-failed','hdiutil',None),
    ('image-empty','empty-image',None), ('dmg-notary-failed','dmg-notary',None),
    ('dmg-staple-failed','dmg-staple',None), ('dmg-gatekeeper-failed','dmg-gatekeeper',None),
    ('existing-dist','existing-dist','xcodebuild'), ('symlink-dist','symlink-dist','xcodebuild'),
    ('dangling-dist','dangling-dist','xcodebuild')]:
    run_case(name,failure=failure,forbidden=forbidden)
run_case('signed-contract-success',ok=True)
run_case('cached-packages-success',ok=True,cache='valid')
run_case('cached-packages-trailing-slash',ok=True,cache='valid',cache_suffix='//')
run_case('empty-cache-default',ok=True,overrides={'HOLY_SOURCE_PACKAGES_CACHE':''})
for cache in ('missing', 'file', 'symlink', 'dangling-symlink'):
    run_case('cache-'+cache,cache=cache,expected='existing non-symlink directory',forbidden='xcodebuild')
run_case('cache-symlink-trailing-slash',cache='symlink',cache_suffix='//',
         expected='existing non-symlink directory',forbidden='xcodebuild')
run_case('local-layout-success',ok=True,local=True,flags=('--skip-notarize','--local-unsigned'),
         overrides={'HOLY_DEVELOPER_ID_APPLICATION':'-','HOLY_NOTARY_PROFILE':''})
run_case('cached-local-layout-success',ok=True,local=True,cache='valid',flags=('--skip-notarize','--local-unsigned'))

# Real macOS HFS+ headless DMG layout, Retina 144-DPI background, custom volume icon bit,
# Foundation pBBk bookmark resolution, and left-to-right Iloc coordinate verification.
e2e = workspace / 'real-hfs-style'
e2e_layout = e2e / 'layout'
(e2e_layout / 'Holy Ghostty.app/Contents').mkdir(parents=True)
(e2e_layout / 'Holy Ghostty.app/Contents/PkgInfo').write_text('APPL????')
(e2e_layout / 'Applications').symlink_to('/Applications')
styler = root / 'scripts/build-holy-ghostty-dmg-style.py'
crest = root / 'macos/Assets.xcassets/HolyGhosttyLogo.imageset/holy-ghostty-crest.png'
app_icon = root / 'macos/Assets.xcassets/AppIconImage.imageset/macOS-AppIcon-1024px.png'
clean_env = {k: v for k, v in os.environ.items() if not k.startswith('HOLY_')}
subprocess.run(['python3', str(styler), 'prepare-layout', str(e2e_layout),
                '--crest', str(crest), '--app-icon', str(app_icon)], env=clean_env, check=True)
sips_meta = subprocess.check_output(['/usr/bin/sips', '-g', 'pixelWidth', '-g', 'pixelHeight', '-g', 'dpiWidth',
                                     str(e2e_layout / '.background/dmg-background-144dpi.png')], text=True)
assert 'pixelWidth: 1320' in sips_meta and 'pixelHeight: 800' in sips_meta and 'dpiWidth: 144.000' in sips_meta, sips_meta
rw_dmg, final_dmg, mnt, ro_mnt = e2e / 'rw.dmg', e2e / 'final.dmg', e2e / 'mnt', e2e / 'ro_mnt'
mnt.mkdir(); ro_mnt.mkdir()
subprocess.run(['/usr/bin/hdiutil', 'create', '-volname', 'Holy Ghostty', '-fs', 'HFS+',
                '-srcfolder', str(e2e_layout), '-ov', '-format', 'UDRW', str(rw_dmg)],
               check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
subprocess.run(['/usr/bin/hdiutil', 'attach', '-readwrite', '-noverify', '-noautoopen', '-nobrowse',
                '-mountpoint', str(mnt), str(rw_dmg)],
               check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
try:
    subprocess.run(['python3', str(styler), 'finalize-mount', str(mnt), '--volname', 'Holy Ghostty'],
                   env=clean_env, check=True)
    subprocess.run(['/usr/bin/SetFile', '-a', 'V', str(mnt / '.background'), str(mnt / '.VolumeIcon.icns')], check=True)
    subprocess.run(['/usr/bin/SetFile', '-a', 'C', str(mnt)], check=True)
finally:
    subprocess.run(['/usr/bin/hdiutil', 'detach', '-quiet', str(mnt)], check=True)
subprocess.run(['/usr/bin/hdiutil', 'convert', str(rw_dmg), '-ov', '-format', 'UDZO',
                '-imagekey', 'zlib-level=9', '-o', str(final_dmg)],
               check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
subprocess.run(['/usr/bin/hdiutil', 'attach', '-readonly', '-noverify', '-noautoopen', '-nobrowse',
                '-mountpoint', str(ro_mnt), str(final_dmg)],
               check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
try:
    assert subprocess.check_output(['/usr/bin/GetFileInfo', '-aC', str(ro_mnt)], text=True).strip() == '1'
    assert subprocess.check_output(['/usr/bin/GetFileInfo', '-aV', str(ro_mnt / '.background')], text=True).strip() == '1'
    ds = (ro_mnt / '.DS_Store').read_bytes()
    pbbk_idx = ds.find(b'pBBkblob')
    assert pbbk_idx > 0
    bmk_len = struct.unpack('>I', ds[pbbk_idx+8:pbbk_idx+12])[0]
    bmk_file = e2e / 'pbbk.bin'
    bmk_file.write_bytes(ds[pbbk_idx+12:pbbk_idx+12+bmk_len])
    verify_swift = e2e / 'verify.swift'
    verify_swift.write_text(
        'import Foundation\n'
        'let d = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))\n'
        'var stale = false\n'
        'let u = try URL(resolvingBookmarkData: d, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)\n'
        'print(u.path)\n'
    )
    resolved = subprocess.check_output(['/usr/bin/xcrun', 'swift', str(verify_swift), str(bmk_file)], text=True).strip()
    assert resolved == str(ro_mnt.resolve() / '.background/dmg-background-144dpi.png'), resolved
    # Verify Holy Ghostty.app sits on the left (x=185) and Applications on the right (x=475).
    app_key = 'Holy Ghostty.app'.encode('utf-16-be') + b'Ilocblob'
    apps_key = 'Applications'.encode('utf-16-be') + b'Ilocblob'
    app_pos = ds.find(app_key) + len(app_key)
    apps_pos = ds.find(apps_key) + len(apps_key)
    _, app_x, app_y = struct.unpack('>III', ds[app_pos:app_pos+12])
    _, apps_x, apps_y = struct.unpack('>III', ds[apps_pos:apps_pos+12])
    assert (app_x, app_y) == (185, 184) and (apps_x, apps_y) == (475, 184), (app_x, app_y, apps_x, apps_y)
finally:
    subprocess.run(['/usr/bin/hdiutil', 'detach', '-quiet', str(ro_mnt)], check=True)
passed += 1
print('PASS real-hfs-dmg-visual-layout-and-bookmark', flush=True)

# Contract tests for scripts/publish-holy-ghostty-release.sh
pub_ws = workspace / 'publish-test'
pub_ws.mkdir()
publisher = root / 'scripts/publish-holy-ghostty-release.sh'
bare_remote = pub_ws / 'ovachiever' / 'holy-ghostty.git'
bare_remote.parent.mkdir(parents=True)
subprocess.run(['/usr/bin/git', 'init', '--bare', '--initial-branch=main', str(bare_remote)],
               check=True, stdout=subprocess.DEVNULL)
wrong_remote = pub_ws / 'ghostty-org' / 'ghostty.git'
wrong_remote.parent.mkdir(parents=True)
subprocess.run(['/usr/bin/git', 'init', '--bare', '--initial-branch=main', str(wrong_remote)],
               check=True, stdout=subprocess.DEVNULL)

clone_repo = pub_ws / 'repo'
subprocess.run(['/usr/bin/git', 'init', '--initial-branch=main', str(clone_repo)],
               check=True, stdout=subprocess.DEVNULL)
subprocess.run(['/usr/bin/git', '-C', str(clone_repo), 'config', 'user.email', 'test@example.com'], check=True)
subprocess.run(['/usr/bin/git', '-C', str(clone_repo), 'config', 'user.name', 'Test'], check=True)
(clone_repo / 'README.md').write_text('holy\n')
subprocess.run(['/usr/bin/git', '-C', str(clone_repo), 'add', 'README.md'], check=True)
subprocess.run(['/usr/bin/git', '-C', str(clone_repo), 'commit', '-m', 'upstream pre-fork commit'],
               check=True, stdout=subprocess.DEVNULL)
prefork_sha = subprocess.check_output(['/usr/bin/git', '-C', str(clone_repo), 'rev-parse', 'HEAD'], text=True).strip()
subprocess.run(['/usr/bin/git', '-C', str(clone_repo), 'tag', '-a', 'v1.2.3', prefork_sha, '-m', 'upstream ghostty 1.2.3'], check=True)

(clone_repo / 'macos' / 'Sources' / 'HolyGhostty').mkdir(parents=True)
(clone_repo / 'macos' / 'Sources' / 'HolyGhostty' / 'Marker.swift').write_text('// holy\n')
subprocess.run(['/usr/bin/git', '-C', str(clone_repo), 'add', 'macos/Sources/HolyGhostty/Marker.swift'], check=True)
subprocess.run(['/usr/bin/git', '-C', str(clone_repo), 'commit', '-m', 'feat: initial release'],
               check=True, stdout=subprocess.DEVNULL)
head_sha = subprocess.check_output(['/usr/bin/git', '-C', str(clone_repo), 'rev-parse', 'HEAD'], text=True).strip()
subprocess.run(['/usr/bin/git', '-C', str(clone_repo), 'remote', 'add', 'upstream', str(bare_remote)], check=True)
subprocess.run(['/usr/bin/git', '-C', str(clone_repo), 'remote', 'add', 'origin', str(wrong_remote)], check=True)
subprocess.run(['/usr/bin/git', '-C', str(clone_repo), 'push', '-u', 'upstream', 'main'],
               check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
subprocess.run(['/usr/bin/git', '-C', str(clone_repo), 'push', 'upstream', 'refs/tags/v1.2.3'],
               check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

pub_log = pub_ws / 'calls.log'
def make_mock(name, body):
    p = pub_ws / name
    p.write_text('#!/bin/bash\nset -euo pipefail\n' + body + '\n')
    p.chmod(0o755)
    return p

mock_stapler = make_mock('mock-stapler', f'echo "stapler $*" >> "{pub_log}"')
mock_spctl = make_mock('mock-spctl', f'echo "spctl $*" >> "{pub_log}"')
mock_curl = make_mock('mock-curl', f'echo "curl $*" >> "{pub_log}"')
mock_cask = make_mock('mock-cask', f'echo "cask $*" >> "{pub_log}"')
mock_gh = make_mock('mock-gh', f'''
echo "gh $*" >> "{pub_log}"
if [[ "${{1:-}}" == "release" && "${{2:-}}" == "view" ]]; then
  exit 1
fi
exit 0
''')

dist_dir = clone_repo / '.dev' / 'dist'
dist_dir.mkdir(parents=True)
dmg_file = dist_dir / 'Holy-Ghostty-1.2.3.dmg'
dmg_file.write_bytes(b'notarized-dmg-payload')
import hashlib, json
dmg_sha = hashlib.sha256(b'notarized-dmg-payload').hexdigest()
(dist_dir / 'Holy-Ghostty-1.2.3.dmg.sha256').write_text(f'{dmg_sha}  Holy-Ghostty-1.2.3.dmg\n')

def write_manifest(**overrides):
    m = {
        'version': '1.2.3',
        'artifact': 'Holy-Ghostty-1.2.3.dmg',
        'sha256': dmg_sha,
        'git_commit': head_sha,
        'minimum_agent_do_ref': 'v2',
        'release_ready': True,
        'local_unsigned': False,
        'testing': False,
    }
    m.update(overrides)
    (dist_dir / 'RELEASE-MANIFEST.json').write_text(json.dumps(m))

pub_env = {
    **clean_env,
    'HOLY_PUBLISH_REPO_DIR': str(clone_repo),
    'HOLY_PUBLISH_STAPLER': str(mock_stapler),
    'HOLY_PUBLISH_SPCTL': str(mock_spctl),
    'HOLY_PUBLISH_CURL': str(mock_curl),
    'HOLY_PUBLISH_CASK_UPDATER': str(mock_cask),
    'HOLY_PUBLISH_GH': str(mock_gh),
}

# 1. Refuses local_unsigned / non-release_ready manifests
write_manifest(release_ready=False, local_unsigned=True)
res = subprocess.run(['/bin/bash', str(publisher)], env=pub_env, capture_output=True, text=True)
assert res.returncode != 0 and 'manifest validation failed' in res.stderr, res.stderr

# 2. Refuses wrong git remote (e.g. origin -> ghostty-org/ghostty)
write_manifest()
res = subprocess.run(['/bin/bash', str(publisher)], env={**pub_env, 'HOLY_RELEASE_REMOTE': 'origin'},
                     capture_output=True, text=True)
assert res.returncode != 0 and 'is not ovachiever/holy-ghostty' in res.stderr, res.stderr

# 3. Happy-path atomic publish tags, creates release, probes URL, and pushes Homebrew cask
res = subprocess.run(['/bin/bash', str(publisher)], env=pub_env, capture_output=True, text=True)
assert res.returncode == 0, res.stderr
calls = pub_log.read_text()
assert 'gh release create v1.2.3' in calls and f'--target {head_sha}' in calls, calls
assert 'curl -fsSLI https://github.com/ovachiever/holy-ghostty/releases/download/v1.2.3/Holy-Ghostty-1.2.3.dmg' in calls, calls
assert f'cask --version 1.2.3 --sha256 {dmg_sha} --push' in calls, calls
remote_tags = subprocess.check_output(['/usr/bin/git', '-C', str(bare_remote), 'tag', '--list'], text=True)
assert 'v1.2.3' not in remote_tags.splitlines(), f'pre-fork remote tag should be deleted before gh release create: {remote_tags}'
reclaimed_sha = subprocess.check_output(['/usr/bin/git', '-C', str(clone_repo), 'rev-list', '-n', '1', 'v1.2.3'], text=True).strip()
assert reclaimed_sha == head_sha, (reclaimed_sha, head_sha)

# 4. Immutable Holy Ghostty tag cannot be moved to a different commit
(clone_repo / 'README.md').write_text('holy next\n')
subprocess.run(['/usr/bin/git', '-C', str(clone_repo), 'commit', '-am', 'feat: second commit'],
               check=True, stdout=subprocess.DEVNULL)
second_sha = subprocess.check_output(['/usr/bin/git', '-C', str(clone_repo), 'rev-parse', 'HEAD'], text=True).strip()
subprocess.run(['/usr/bin/git', '-C', str(clone_repo), 'push', 'upstream', 'main'],
               check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
write_manifest(git_commit=second_sha)
res = subprocess.run(['/bin/bash', str(publisher)], env=pub_env, capture_output=True, text=True)
assert res.returncode != 0 and 'existing Holy Ghostty tag v1.2.3 points to' in res.stderr, res.stderr
passed += 1
print('PASS publish-release-manifest-and-homebrew-contract', flush=True)

print(f'{passed} packaging contract tests passed; mocks executed, no Apple submissions or desktop launches.')
print(f'Evidence: {workspace}')
PY
