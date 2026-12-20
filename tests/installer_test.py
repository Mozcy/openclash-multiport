"""Isolated installer/update tests. No real router paths or network requests."""
from pathlib import Path
import hashlib
import io
import os
import re
import shutil
import subprocess
import tarfile
import tempfile
import unicodedata

ROOT = Path(__file__).resolve().parent.parent
SHELL = shutil.which('sh')
assert SHELL, 'A POSIX sh is required'
SCRIPT = (ROOT / 'install.sh').read_text(encoding='utf-8')
subprocess.run([SHELL, '-n', str(ROOT / 'install.sh')], check=True)
FILES = {
    'backend/openclash_multiport_failover.rb': 'usr/share/openclash/openclash_multiport_failover.rb',
    'backend/oc-multiport': 'etc/init.d/oc-multiport',
    'status.htm': 'usr/lib/lua/luci/view/openclash/status.htm',
    'oc-proxy-multiport.css': 'www/luci-static/resources/openclash/css/oc-proxy-multiport.css',
    'oc-proxy-multiport.js': 'www/luci-static/resources/openclash/js/oc-proxy-multiport.js',
    'backend/openclash_proxy_multiport.lua': 'usr/lib/lua/luci/controller/openclash_proxy_multiport.lua',
    'backend/openclash_proxy_multiport.rb': 'usr/share/openclash/openclash_proxy_multiport.rb',
}


def write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(text.encode('utf-8'))
    path.chmod(0o755)


class Router:
    def __init__(self, base):
        self.base = base
        self.router, self.package, self.commands, self.home = [base / n for n in
            ('router', 'package with spaces', 'commands', 'home')]
        for directory in (self.router, self.package, self.commands, self.home):
            directory.mkdir(parents=True)
        self.script = SCRIPT
        for prefix in ('/etc/', '/usr/', '/www/', '/tmp/'):
            self.script = self.script.replace(prefix, self.router.as_posix() + prefix)
        self.script = re.sub(r'"\$SERVICE" (enabled|running|stop|disable|enable|start)\b',
                             r'mock_procd "$SERVICE" \1', self.script)
        write(self.commands / 'mock_procd', """#!/bin/sh
[ -f "$1" ] || exit 1
case "$2" in
    enabled|running) test -f "$MOCK_BASE/$2" ;;
    stop) rm -f "$MOCK_BASE/running" ;;
    disable) rm -f "$MOCK_BASE/enabled" ;;
    enable) : > "$MOCK_BASE/enabled" ;;
    start)
        if [ "$MOCK_MODE" = start-failure ] && [ ! -f "$MOCK_BASE/failed" ]; then
            touch "$MOCK_BASE/failed"; exit 1
        fi
        : > "$MOCK_BASE/running" ;;
esac
""")
        for name in FILES:
            write(self.package / name, (ROOT / name).read_text(encoding='utf-8'))
        write(self.package / 'install.sh', self.script)
        write(self.package / '.editorconfig', 'old hidden source\n')
        write(self.package / 'obsolete.txt', 'old obsolete source\n')
        write(self.package / 'images/demo.txt', 'old nested source\n')
        write(self.package / '.git/sentinel', 'keep repository metadata\n')
        write(self.package / 'openclash-multiport-v1.0.0/sentinel', 'older source backup\n')
        write(self.package / 'openclash-multiport-back/sentinel', 'deployed backups\n')
        self.status = self.router / FILES['status.htm']
        self.custom = self.router / 'etc/openclash/custom/openclash_custom_overwrite.sh'
        write(self.status, 'original page\n')
        write(self.custom, '#!/bin/sh\n# custom user logic\nexit 0\n')
        write(self.router / 'etc/init.d/openclash', '#!/bin/sh\n')
        write(self.router / 'etc/openclash/clash', '#!/bin/sh\nprintf "Mihomo Meta alpha-example Linux amd64 version with extra long version details\\nUse tags: with_gvisor\\n"\n')
        write(self.router / 'tmp/placeholder', '')
        self.data = self.router / 'etc/openclash/custom/oc-multiport.json'
        write(self.data, '{"fixture":"keep proxy configuration"}\n')
        write(self.router / 'etc/init.d/rpcd', '''#!/bin/sh
if [ "${MOCK_RPCD_FAIL:-0}" = 1 ] && [ ! -f "$MOCK_BASE/rpcd-failed" ]; then
    : > "$MOCK_BASE/rpcd-failed"; exit 1
fi
''')
        write(self.commands / 'id', '#!/bin/sh\necho 0\n')
        write(self.commands / 'opkg', '#!/bin/sh\nprintf "Version: 0.48.002\\n"\n')
        write(self.commands / 'uci', '#!/bin/sh\nexit 0\n')
        write(self.commands / 'ruby', '''#!/bin/sh
if [ "$1" = - ]; then
    target=$2
    sed '/# OC_MULTIPORT_HOOK_BEGIN/,/# OC_MULTIPORT_HOOK_END/d' "$target" > "$target.fixture"
    if [ "$3" = install ]; then
        printf '\n# OC_MULTIPORT_HOOK_BEGIN\n# fixture merge step\n# OC_MULTIPORT_HOOK_END\n' >> "$target.fixture"
    fi
    cat "$target.fixture" > "$target"; rm -f "$target.fixture"
    [ "${MOCK_HOOK_FAIL:-0}" != 1 ] || exit 1
fi
''')
        write(self.commands / 'curl', '''#!/bin/sh
output=''; url=''
while [ "$#" -gt 0 ]; do
    case "$1" in --output) output=$2; shift ;; https://*) url=$1 ;; esac
    shift
done
case "$url" in
    */releases/latest)
        [ "${MOCK_MODE:-}" != offline ] || exit 22
        printf 'https://github.com/Mozcy/openclash-multiport/releases/tag/%s' "${MOCK_TAG:-v1.0.2}" ;;
    https://codeload.github.com/Mozcy/openclash-multiport/tar.gz/refs/tags/*)
        [ "${MOCK_MODE:-}" != download ] || exit 28
        cp "$MOCK_ARCHIVE" "$output" ;;
    *) echo "Unexpected network request: $url" >&2; exit 99 ;;
esac
''')
        write(self.commands / 'cp', '''#!/bin/sh
if [ "${MOCK_MODE:-}" = source-copy ]; then
    case "$*" in *unpacked*/oc-proxy-multiport.js*) exit 1 ;; esac
fi
exec /usr/bin/cp "$@"
''')
        self.archive = base / 'release.tar.gz'

    def release(self, tag='v1.0.2', bad=None, extended=False):
        contents = {name: (ROOT / name).read_bytes() for name in FILES}
        script = self.script
        if extended:
            # Only the downloaded installer knows this extra deployment target.
            self.extra = self.router / 'usr/share/openclash/new-feature.txt'
            script = script.replace('\nFILES\n', '\nnew-feature.txt|' + self.extra.as_posix() + '\nFILES\n')
            script = script.replace('install_plugin() {', '''install_plugin() {
    [ -d "$LOCK_DIR" ] || return 1
    if sh "$BASE/install.sh" install > "$MOCK_BASE/competing" 2>&1; then return 1; fi
    grep -q '另一个安装或恢复操作正在执行' "$MOCK_BASE/competing" || return 1
    echo 'release installer active' ''')
            contents['new-feature.txt'] = b'from the new release\n'
        if bad == 'script':
            script += '\nif broken syntax\n'
        contents['install.sh'] = script.encode('utf-8')
        contents['oc-proxy-multiport.js'] = contents['oc-proxy-multiport.js'].replace(b'v1.0.1', tag.encode())
        contents['backend/openclash_proxy_multiport.lua'] = contents['backend/openclash_proxy_multiport.lua'].replace(b'v1.0.1', tag.encode())
        contents['.editorconfig'] = b'new hidden source\n'
        contents['images/demo.txt'] = b'new nested source\n'
        manifest = ''.join(hashlib.sha256(data).hexdigest() + '  ' + name + '\n' for name, data in contents.items()
                           if not (bad == 'unlisted' and name == 'new-feature.txt'))
        contents['SHA256SUMS'] = manifest.encode()
        if bad == 'checksum':
            contents['status.htm'] = b'tampered after checksumming'
        if bad == 'manifest':
            contents['SHA256SUMS'] += (('0' * 64) + '  ../escape\n').encode()
        if bad == 'missing':
            contents.pop('oc-proxy-multiport.css')
        with tarfile.open(str(self.archive), 'w:gz') as archive:
            folder = tarfile.TarInfo('release/'); folder.type = tarfile.DIRTYPE; archive.addfile(folder)
            for name, data in contents.items():
                item = tarfile.TarInfo('release/' + name); item.size = len(data); item.mode = 0o644
                archive.addfile(item, io.BytesIO(data))
            if bad == 'traversal':
                item = tarfile.TarInfo('release/../escape'); item.size = 1
                archive.addfile(item, io.BytesIO(b'x'))
            if bad == 'symlink':
                item = tarfile.TarInfo('release/link'); item.type = tarfile.SYMTYPE; item.linkname = '/etc/passwd'
                archive.addfile(item)

    def run(self, *args, ok=True, stdin=None, script_name='install.sh', **extra):
        command_path = self.commands.as_posix()
        if os.name == 'nt':
            command_path = '/' + command_path[0].lower() + command_path[2:]
        env = dict(os.environ, HOME=self.home.as_posix(), MOCK_BASE=self.base.as_posix(), COLUMNS='120',
                   MOCK_ARCHIVE=self.archive.as_posix(), **extra)
        result = subprocess.run([SHELL, '-c', 'PATH="$1:/usr/bin:/bin"; export PATH; shift; exec sh "$@"',
            'fixture', command_path, str(self.package / script_name), *args],
            cwd=self.base, env=env, input=stdin.encode() if stdin else None, capture_output=True, timeout=45)
        output = (result.stdout + result.stderr).decode('utf-8', errors='replace')
        assert (result.returncode == 0) == ok, (args, result.returncode, output)
        assert not (self.router / 'tmp/openclash-multiport-install.lock').exists(), 'lock released'
        assert not list(self.package.glob('.oc-mp-update-*')), 'temporary files cleaned up'
        assert self.data.read_text() == '{"fixture":"keep proxy configuration"}\n'
        return output

    def source_state(self):
        return {p.relative_to(self.package).as_posix(): p.read_bytes() for p in self.package.rglob('*')
                if p.is_file() and not any(part.startswith('openclash-multiport-') or part.startswith('.oc-mp-update-')
                                          for part in p.relative_to(self.package).parts)}

    def deployed_state(self):
        return {p.relative_to(self.router).as_posix(): p.read_bytes() for p in self.router.rglob('*') if p.is_file()}


with tempfile.TemporaryDirectory(prefix='.installer-', dir=str(ROOT / 'tests')) as temp:
    base = Path(temp).resolve()
    def fixture(name):
        return Router(base / name)

    t = fixture('success'); t.release()
    original = t.source_state()
    output = t.run(stdin='2\n\n4\n')
    assert '运行环境' not in output
    assert '按 [ Enter ] 返回菜单' in output
    backup = t.package / 'openclash-multiport-v1.0.1'
    assert backup.is_dir() and (backup / '.oc-mp-source-backup').read_text().strip() == 'v1.0.1'
    for name, data in original.items():
        if not name.startswith('.git/'):
            assert (backup / name).read_bytes() == data, name
    assert not (backup / '.git').exists()
    assert not list(backup.glob('openclash-multiport-*')), 'no nested historical backups'
    assert not (t.package / 'obsolete.txt').exists(), 'removed release files do not linger'
    assert (t.package / '.git/sentinel').read_text() == 'keep repository metadata\n'
    assert (t.package / '.oc-mp-release').read_text().strip() == 'v1.0.2'
    for name, path in FILES.items():
        assert (t.router / path).read_bytes() == (t.package / name).read_bytes(), path
    snapshots = list((t.home / 'openclash-multiport-back').glob('*'))
    assert len(snapshots) == 1
    assert sorted(p.name for p in snapshots[0].iterdir()) == ['.complete', '.kind', 'status.htm']
    assert 'OC_MULTIPORT_HOOK_BEGIN' in t.custom.read_text()
    t.run('update', MOCK_TAG='v1.0.2')  # same version
    t.run('update', MOCK_TAG='v1.0.0')  # no downgrade
    assert len(list(t.package.glob('openclash-multiport-v1.0.1*'))) == 1
    assert (t.base/'running').exists() and (t.base/'enabled').exists()
    t.run('restore', snapshots[0].name)
    assert not (t.base/'running').exists() and not (t.base/'enabled').exists()
    assert t.status.read_text() == 'original page\n'
    assert not (t.router / FILES['oc-proxy-multiport.js']).exists()
    assert 'OC_MULTIPORT_HOOK_BEGIN' not in t.custom.read_text()

    t = fixture('collision'); t.release()
    write(t.package / 'openclash-multiport-v1.0.1/sentinel', 'do not overwrite\n')
    local_output = t.run('install')
    assert '运行环境' not in local_output and 'OpenClash：' not in local_output
    assert len(local_output.splitlines()) == 2
    old_deployed = (t.router / FILES['oc-proxy-multiport.js']).read_bytes()
    t.run('update')
    assert (t.package / 'openclash-multiport-v1.0.1/sentinel').read_text() == 'do not overwrite\n'
    assert (t.package / 'openclash-multiport-v1.0.1-1/install.sh').is_file()
    plugin_backups = [p for p in (t.home / 'openclash-multiport-back').iterdir() if (p / '.kind').read_text().strip() == 'plugin']
    assert len(plugin_backups) == 1 and (plugin_backups[0] / 'oc-proxy-multiport.js').read_bytes() == old_deployed
    t.run('restore', plugin_backups[0].name)
    assert (t.router / FILES['oc-proxy-multiport.js']).read_bytes() == old_deployed

    assert (t.base/'running').exists()
    before = t.deployed_state()
    t.run('install', ok=False, MOCK_MODE='start-failure')
    assert before == t.deployed_state() and (t.base/'running').exists()
    for file in ('oc-multiport', 'openclash_multiport_failover.rb'):
        (plugin_backups[0]/file).unlink()
    t.run('restore', plugin_backups[0].name)
    assert not (t.base/'running').exists() and not (t.base/'enabled').exists()
    assert not (t.router / FILES['backend/oc-multiport']).exists()
    t = fixture('first-failure')
    before = t.deployed_state()
    t.run('install', ok=False, MOCK_HOOK_FAIL='1')
    assert before == t.deployed_state()

    t = fixture('deployed-newer'); t.release()
    write(t.router / FILES['backend/openclash_proxy_multiport.lua'], '-- OC_MULTIPORT_BACKEND_VERSION: v1.0.3\n')
    before_source, before_deployed = t.source_state(), t.deployed_state()
    assert '避免降级' in t.run('update')
    assert t.source_state() == before_source and t.deployed_state() == before_deployed

    for mode in ('offline', 'download', 'checksum', 'manifest', 'missing', 'traversal', 'symlink', 'script'):
        t = fixture(mode); t.release(bad=mode)
        before_source, before_deployed = t.source_state(), t.deployed_state()
        t.run('update', ok=False, MOCK_MODE=mode)
        assert t.source_state() == before_source and t.deployed_state() == before_deployed, mode
        assert not (t.package / 'openclash-multiport-v1.0.1').exists(), 'validation before backups/mutation'

    for mode, extra in [('hook', {'MOCK_HOOK_FAIL':'1'}), ('rpcd', {'MOCK_RPCD_FAIL':'1'}),
                        ('source-copy', {'MOCK_MODE':'source-copy'})]:
        t = fixture(mode); t.release()
        before_source, before_deployed = t.source_state(), t.deployed_state()
        output = t.run('update', ok=False, **extra)
        assert t.source_state() == before_source, mode + ': source rollback'
        assert t.deployed_state() == before_deployed, mode + ': deployment rollback'
        assert (t.package / 'openclash-multiport-v1.0.1/.oc-mp-source-backup').is_file()
        assert '已恢复更新前' in output

    t = fixture('handoff'); t.release(extended=True)
    before_source, before_deployed = t.source_state(), t.deployed_state()
    t.run('install', '--from-update', 'invalid', ok=False)
    assert before_source == t.source_state() and before_deployed == t.deployed_state()
    result = t.run('update')
    assert 'release installer active' in result and t.extra.read_bytes() == b'from the new release\n'
    assert (t.package / 'openclash-multiport-v1.0.1/install.sh').read_bytes() == before_source['install.sh']
    assert len(list((t.home / 'openclash-multiport-back').glob('*'))) == 1

    for mode in ('unlisted', 'start-failure', 'hook-existing'):
        t = fixture('new-' + mode); t.release(extended=True, bad=mode)
        t.run('install')
        if mode == 'hook-existing':
            write(t.extra, 'previous content\n')
        before_source, before_deployed = t.source_state(), t.deployed_state()
        result = t.run('update', ok=False, MOCK_MODE=mode, MOCK_HOOK_FAIL='1' if mode == 'hook-existing' else '0')
        assert ('release installer active' in result) == (mode != 'unlisted')
        assert t.source_state() == before_source and t.deployed_state() == before_deployed, mode
        assert (t.base/'running').exists() and (t.base/'enabled').exists(), (mode, result)

    # Bootstrap a five-file installation without replacing its original script before backup.
    t = fixture('legacy'); t.release()
    write(t.package / 'upgrade.sh', t.script)
    write(t.package / 'install.sh', '#!/bin/sh\nexit 99\n')
    for name, target in FILES.items():
        if name in ('backend/oc-multiport', 'backend/openclash_multiport_failover.rb'):
            (t.package / name).unlink()
        else:
            write(t.router / target, (t.package / name).read_text(encoding='utf-8'))
    legacy = t.source_state()
    t.run('update', script_name='upgrade.sh')
    backup = t.package / 'openclash-multiport-v1.0.1'
    assert (backup / 'install.sh').read_bytes() == legacy['install.sh']
    assert all((t.router / target).read_bytes() == (t.package / name).read_bytes() for name, target in FILES.items())
    assert (t.base/'running').exists() and (t.base/'enabled').exists()
    print('PASS: new installer handoff, lock, extended file list, rollback and five-file upgrade')

    t = fixture('menu'); t.release()
    output = t.run(stdin='4\n')
    assert all(label in output for label in ('最新版本', '安装版本', '本地安装', '在线更新', '恢复备份'))
    title = next(line for line in output.splitlines() if 'OpenClash Multiport' in line)
    assert '最新版本：v1.0.1' in title and '安装版本：未安装' in title
    assert '安装与维护' not in output and '源码版本' not in output and '已安装版本' not in output
    assert 'Mihomo Meta' in output and 'Use tags' in output and 'with_gvisor' in output
    for line in output.splitlines():
        if line.startswith('  |') or line.startswith('  +'):
            cells = sum(2 if unicodedata.east_asian_width(c) in ('W', 'F') else 1 for c in line)
            assert cells == 118, (cells, line)
    t.run(stdin='3\n\n4\n')  # empty backup list returns to menu
    t.run(stdin='1\n\n4\n')  # local install remains available
    t.run(stdin='3\nq\n4\n')  # cancelled selection returns immediately

print('PASS: boxed UTF-8 menu, local install, online download/install, version guards, complete source backups, collision handling, deployed backups/restores, archive/checksum rejection, rollback and cleanup')
