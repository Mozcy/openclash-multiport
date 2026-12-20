"""Feed raw keys to the selector with terminal state changes mocked."""
from pathlib import Path
import os
import re
import shutil
import subprocess
import tempfile
import unicodedata

root = Path(__file__).resolve().parent.parent
source = (root / 'install.sh').read_text(encoding='utf-8')
prefix = source.split('files() {', 1)[0]
guard = '[ -t 0 ] && [ -t 1 ] && [ "${TERM:-dumb}" != dumb ] && command -v stty >/dev/null 2>&1'
assert guard in prefix
prefix = prefix.replace(guard, 'true')
stub = '''
awk() {
    # Emulate the BusyBox awk format restriction on development hosts using GNU awk.
    case "$*" in *'%*'*|*'%-*'*) echo 'unsupported dynamic awk width' >&2; return 2 ;; esac
    command awk "$@"
}
stty() {
    printf '%s\n' "$*" >> "$STTY_LOG"
    [ "$1" != -g ] || printf 'saved-state\n'
    return 0
}
if select_item '运行环境
OpenClash：0.48.002
内核：Mihomo Meta alpha-example Linux amd64 with a long version string that wraps
Use tags: with_gvisor

恢复备份' "$OPTIONS" "${DEFAULT_ITEM:-1}" backup; then
    printf '\nRESULT=%s\n' "$SELECTED"
else
    printf '\nCANCELLED\n'
fi
'''
with tempfile.TemporaryDirectory(prefix='.installer-menu-', dir=str(root / 'tests')) as temp:
    base = Path(temp)
    script = base / 'selector.sh'; script.write_bytes((prefix + stub).encode('utf-8'))
    options = '\n'.join('20261106-1200%02d plugin' % n for n in range(1, 13))
    cases = [(b'\x1b[B\n', 'RESULT=2'), (b'\x1b[A\r', 'RESULT=12'),
             (b'\x1bOB\n', 'RESULT=2'), (b'4\n', 'RESULT=4'),
             (b'\x1b[B\x1b[B\x1b[A\n', 'RESULT=2'),
             (b'\x1b[A\x1b[B\n', 'RESULT=1'), (b'xq', 'CANCELLED'),
             (b'q', 'CANCELLED'), (b'\x1b', 'CANCELLED'), (b'', 'CANCELLED')]
    for i, (keys, expected) in enumerate(cases):
        log = base / ('stty-%s' % i)
        env = dict(os.environ, STTY_LOG=log.as_posix(), OPTIONS=options, COLUMNS='120')
        result = subprocess.run([shutil.which('sh'), str(script)], input=keys, env=env,
                                capture_output=True, timeout=15)
        output = result.stdout.decode('utf-8', errors='replace')
        assert result.returncode == 0 and expected in output, output
        assert log.read_text().splitlines()[-1] == 'saved-state'
        assert b'\x1b[?25h' in result.stdout
        assert output.count('\x1b[2J') == 1, 'navigation must not clear the screen again'
        assert output.count('OpenClash Multiport') == 1, 'navigation keeps the header intact'
        assert '2026-11-06' in output and '[plugin]' in output
        plain = re.sub(r'\x1b\[[0-9;?]*[A-Za-z]', '', output)
        assert '[ ↑↓ 选择 ]   [ Enter 确认 ]   [ Esc 返回 ]' in plain
        assert 'Esc / q' not in plain
        if expected.startswith('RESULT='):
            selected = expected.split('=')[1]
            assert '[ Esc 返回 ]   %s / 12' % selected in plain, 'counter follows selection'
        if keys == b'\x1b[A\r':
            assert output.count('\r\x1b[K\n') >= 8, 'short final page clears stale list rows'
        if keys == b'xq':
            assert plain.count('[ Enter 确认 ]') == 1, 'unrelated keys do not redraw'
        for line in plain.splitlines():
            if line.startswith('  |') or line.startswith('  +'):
                cells = sum(2 if unicodedata.east_asian_width(c) in ('W', 'F') else 1 for c in line)
                assert cells == 118, (cells, line)
            if '[plugin]' in line:
                assert not line.startswith('  |'), 'choices have no border'
        assert 'that wraps' in output, 'wide frame keeps the core version on one line'
    env['COLUMNS'] = '64'
    result = subprocess.run([shutil.which('sh'), str(script)], input=b'q', env=env,
                            capture_output=True, timeout=15)
    assert result.returncode == 0
    plain = re.sub(r'\x1b\[[0-9;?]*[A-Za-z]', '', result.stdout.decode('utf-8'))
    for line in plain.splitlines():
        if line.startswith('  |') or line.startswith('  +'):
            cells = sum(2 if unicodedata.east_asian_width(c) in ('W', 'F') else 1 for c in line)
            assert cells == 62, (cells, line)
    main_probe = source.split('\ncase "${1:-menu}" in menu|', 1)[0] + '''
source_version() { echo v1.0.1; }
installed_version() { echo v1.0.1; }
version=0.48.002
core_version='Mihomo Meta alpha-gbc76c13 linux amd64 with go1.26.9 Mon Oct 12 03:44:17 UTC 2026
Use tags: with_gvisor'
main_menu
'''
    script.write_bytes(main_probe.encode('utf-8'))
    env['COLUMNS'] = '120'
    result = subprocess.run([shutil.which('sh'), str(script)], input=b'4\n', env=env,
                            capture_output=True, timeout=15)
    output = result.stdout.decode('utf-8')
    assert result.returncode == 0, result.stderr
    title = next(line for line in output.splitlines() if 'OpenClash Multiport' in line)
    assert '最新版本：v1.0.1  安装版本：v1.0.1' in title
    assert '安装与维护' not in output and '源码版本' not in output and '已安装版本' not in output
    assert 'with go1.26.9 Mon Oct 12 03:44:17 UTC 2026' in output
    assert sum(line.startswith('  +') for line in output.splitlines()) == 2, 'only the information block is framed'
    choices = [line for line in output.splitlines() if any(s in line for s in ('本地安装', '在线更新', '恢复备份', '退出'))]
    assert len(choices) == 4 and all(not line.startswith('  |') for line in choices)
    assert '在线更新最新正式版' not in output
    action_probe = source.split('\ncase "${1:-menu}" in menu|', 1)[0] + '''
source_version() { echo v1.0.1; }
installed_version() { echo v1.0.1; }
version=0.48.002; core_version='Mihomo fixture'
calls=0
select_item() {
    calls=$((calls+1))
    if [ "$calls" = 1 ]; then SELECTED=$ACTION_NUMBER; else SELECTED=4; fi
}
list_backups() { echo '20261109-192813 plugin'; }
choose_backup() { choice=20261109-192813; return 0; }
sh() {
    if [ "${MOCK_FAILURE:-0}" = 1 ]; then echo '错误：fixture failure' >&2; return 1; fi
    echo '已备份（original）：/root/openclash-multiport-back/20261109-192813'
    echo '安装完成，请重新登录 LuCI，并按 Ctrl+F5 刷新。'
}
main_menu
'''
    script.write_bytes(action_probe.encode('utf-8'))
    for action, failed in [('1', '0'), ('2', '0'), ('3', '0'), ('2', '1')]:
        action_env = dict(env, ACTION_NUMBER=action, MOCK_FAILURE=failed)
        result = subprocess.run([shutil.which('sh'), str(script)], input=b'\n', env=action_env,
                                capture_output=True, timeout=15)
        assert result.returncode == 0, result.stderr
        final = result.stdout.decode('utf-8').rsplit('\x1b[2J', 1)[-1]
        assert '运行环境' not in final
        assert ('fixture failure' if failed == '1' else '已备份（original）') in final
        assert '按 Enter 返回菜单' not in final
        prompt = next(line for line in final.splitlines() if '按 [ Enter ] 返回菜单' in line)
        cells = sum(2 if unicodedata.east_asian_width(c) in ('W', 'F') else 1 for c in prompt)
        assert cells == 118, 'return prompt aligns with right edge of result box'
        result_lines = [line for line in final.splitlines() if 'fixture failure' in line or '已备份（original）' in line or '安装完成' in line]
        assert result_lines and all(line.startswith('  |') for line in result_lines), 'all results/errors inside box'
print('PASS: boxed selector, arrow/alternate keys, wrap/paging, numeric shortcuts, Enter/Esc/q/EOF, terminal and cursor restoration')
print('PASS: no dynamic awk width; wide/narrow frames, Chinese alignment and borderless choices')
print('PASS: one-line title versions, complete core version and unframed main menu')
print('PASS: bracketed footer; navigation updates rows/counter without clearing or redrawing the header')
print('PASS: action result/error boxes, simplified update label and right-aligned return prompt')
