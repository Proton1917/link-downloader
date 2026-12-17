import concurrent.futures
import fcntl
import filecmp
import json
import os
import plistlib
import queue
import shutil
import signal
import sqlite3
import stat
import subprocess
import sys
import tempfile
import threading
import time
from contextlib import contextmanager
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BUILD = ROOT / 'build'
URI = 'linkdownloader://tasks'
KEYCHAIN_SERVICE = 'io.github.Proton1917.LinkDownloader'


def wait_for(probe, predicate, timeout=35):
    end = time.monotonic() + timeout
    while True:
        result = probe()
        if predicate(result):
            return result
        if time.monotonic() >= end:
            raise TimeoutError(f'等待状态超时，最后一次结果为 {result}')
        time.sleep(0.12)


@contextmanager
def process(*command):
    child = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    try:
        yield child
    finally:
        child.stdin.close()
        if child.poll() is None:
            child.terminate()
        child.wait(timeout=10)
        child.stdout.close()


class MCP:
    def __init__(self, child):
        self.child = child
        self.index = 0
        self.events = []
        self.lines = queue.Queue()
        threading.Thread(target=self.read, daemon=True).start()
        result = self.request('initialize', {
            'protocolVersion': '2025-11-25',
            'capabilities': {},
            'clientInfo': {'name': 'link-downloader-integration', 'version': '1'},
        })
        assert result['protocolVersion'] == '2025-11-25', result
        self.write({'method': 'notifications/initialized'})

    def read(self):
        for line in self.child.stdout:
            self.lines.put(json.loads(line))
        self.lines.put(None)

    def write(self, fields):
        self.child.stdin.write(json.dumps({'jsonrpc': '2.0', **fields}) + '\n')
        self.child.stdin.flush()

    def request(self, method, params=None):
        self.index += 1
        self.write({'id': self.index, 'method': method, 'params': params or {}})
        while True:
            msg = self.lines.get(timeout=35)
            assert msg, f'MCP 已退出，状态码为 {self.child.poll()}'
            if 'method' in msg:
                self.events.append(msg)
                continue
            assert msg['id'] == self.index and 'result' in msg, msg
            return msg['result']

    def tool(self, name, **args):
        result = self.request('tools/call', {'name': name, 'arguments': args})
        assert not result.get('isError'), result
        return result['structuredContent']

    def snapshot(self):
        result = self.request('resources/read', {'uri': URI})
        return json.loads(result['contents'][0]['text'])


def cli(*args, **options):
    output = subprocess.check_output([BIN / 'linkctl', *args], timeout=40, **options)
    return json.loads(output)


def settings(**changes):
    current = cli('settings')
    return cli('call', 'saveSettings', json.dumps({'settings': {**current, **changes}}))


def added(result):
    assert not result['errors'] and len(result['added']) == 1, result
    return result['added'][0]['id']


def wait_status(task, status):
    return wait_for(lambda: cli('task', task), lambda result: result['status'] == status)


def same_file(task, source):
    assert task['status'] == 'completed', task
    assert task['size'] == task['downloaded'] == source.stat().st_size
    assert filecmp.cmp(task['filePath'], source, shallow=False)


def share(mcp, torrent):
    link = mcp.tool('detect', text=str(torrent))['shares'][0]
    assert link['provider'] == 'torrent'
    result = mcp.tool('open_share', link=link)
    sid = result['sessionId']
    assert result['title'] == 'Sintel'
    assert result['entries'] == cli('list-dir', sid)
    assert cli('list-tree', sid)['dirs'][''] == result['entries']
    files = mcp.tool('filter_files', sessionId=sid, extensions=['.MP4'], minSize=1)['result']
    assert files and all(f['name'].lower().endswith('.mp4') and f['size'] > 0 for f in files), files
    assert cli('filter-files', sid, '--extension', 'mp4', '--min-size', '1') == files
    mcp.tool('close_share', sessionId=sid)
    failed = mcp.request('tools/call', {'name': 'list_dir', 'arguments': {'sessionId': sid}})
    assert failed['isError'] and failed['structuredContent']['code'] == 'session_expired'
    print('分享解析、目录遍历、文件筛选及关闭会话通过')


def launch_job(home):
    job = plistlib.loads((home / 'service.plist').read_bytes())
    assert job['EnvironmentVariables']['LINK_DOWNLOADER_HOME'] == str(home)
    assert job['ProgramArguments'] == [str(BIN / 'linkd')]
    return f'gui/{os.getuid()}/{job["Label"]}'


def crash_and_reconnect(home):
    socket = home / 'service.sock'
    before = socket.stat().st_ino
    subprocess.run(['launchctl', 'kill', 'SIGKILL', launch_job(home)], check=True)
    wait_for(lambda: socket.stat().st_ino if socket.exists() else None,
             lambda inode: inode and inode != before)


def engine_pid(home):
    process = subprocess.run(['lsof', '-t', str(home / 'pan/engine.lock')],
                             capture_output=True, text=True, timeout=8, check=False)
    return int(process.stdout) if process.stdout.strip() else None


def unlocked(path):
    with path.open('rb') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return False
        return True


def remove_test_key(home):
    subprocess.run(['security', 'delete-generic-password', '-s', KEYCHAIN_SERVICE, '-a', str(home)],
                   stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, check=True, timeout=15)


@contextmanager
def standalone(home):
    with process(BIN / 'linkd') as child:
        def listening():
            assert child.poll() is None, '故障导致下载服务退出'
            return (home / 'service.sock').exists()
        wait_for(listening, bool, timeout=15)
        yield


def partial_queue(component, task):
    snapshot = cli('call', 'taskSnapshot')
    assert set(snapshot['issues']) == {component}
    assert any(row['id'] == task for row in snapshot['tasks'])
    with process(BIN / 'link-mcp') as child:
        mcp = MCP(child)
        result = mcp.tool('list_tasks')
        assert result['unavailable'] == [component] and result['result'] == mcp.snapshot()
        assert mcp.tool('task', id=task)['status'] == 'completed'


def isolation(home, server, assets):
    os.environ['LINK_DOWNLOADER_HOME'] = str(home)
    try:
        with standalone(home):
            assert cli('list-tasks') == []
        database = home / 'videos.sqlite'
        saved = home / 'closed.sqlite'
        database.rename(saved)
        database.mkdir()
        with standalone(home):
            task = added(cli('download', server + '/LICENSE', '--save-dir', str(home / 'direct')))
            same_file(wait_status(task, 'completed'), assets / 'LICENSE')
            partial_queue('video', task)
            database.rmdir()
            saved.rename(database)
            assert cli('call', 'taskSnapshot')['issues'] == {}
            print('SQLite 路径冲突时直链仍可下载，修复路径后视频队列恢复')
        with (home / 'pan/engine.lock').open('rb') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            with standalone(home):
                task = added(cli('download-video', server + '/trailer.mp4', '--save-dir', str(home / 'video')))
                same_file(wait_status(task, 'completed'), assets / 'trailer.mp4')
                partial_queue('pan', task)
                fcntl.flock(lock, fcntl.LOCK_UN)
                snapshot = cli('call', 'taskSnapshot')
                assert snapshot['issues'] == {} and len(snapshot['tasks']) == 2, snapshot
                print('引擎目录占用时视频仍可下载，解锁后两类任务都能查到')
    finally:
        remove_test_key(home)


def direct(mcp, server, folder, home):
    source = folder / 'pan-engine'
    task = added(mcp.tool('download', url=f'{server}/{source.name}'))
    progress = wait_for(lambda: cli('task', task),
                        lambda row: row['status'] == 'running' and row['downloaded'] > 0 and row['speed'] > 0)
    cli('pause', task)
    paused = wait_status(task, 'paused')
    assert 0 < paused['downloaded'] < source.stat().st_size
    assert mcp.tool('task', id=task)['status'] == 'paused'
    assert any(r['id'] == task and r['status'] == 'paused' for r in mcp.snapshot())
    assert any(n['method'] == 'notifications/resources/updated' and n['params']['uri'] == URI for n in mcp.events)
    assert progress['id'] == task
    wait_for(lambda: json.loads((home / 'pan/tasks.json').read_bytes()) if (home / 'pan/tasks.json').is_file() else {},
             lambda data: any(t['id'] == task and t['status'] == 'paused' for t in data.get('tasks', [])))
    crash_and_reconnect(home)
    assert cli('task', task)['downloaded'] == paused['downloaded']
    assert mcp.tool('task', id=task)['status'] == 'paused'
    mcp.tool('resume', id=task)
    wait_for(lambda: cli('task', task), lambda row: row['downloaded'] > paused['downloaded'])
    before = engine_pid(home)
    assert before
    os.kill(before, signal.SIGKILL)
    wait_for(lambda: engine_pid(home), lambda pid: pid and pid != before)
    wait_for(lambda: cli('task', task), lambda row: row['status'] in ('running', 'completed'))
    settings(speedLimitKB=0)
    same_file(wait_status(task, 'completed'), source)
    assert mcp.tool('task', id=task)['status'] == 'completed'
    print(f'服务强制退出后 launchd 自动恢复，CLI 和 MCP 共用进度，续传 {paused["downloaded"]} 字节')

    batch = mcp.tool('download_batch', urls=[f'{server}/LICENSE', f'{server}/README.md'])
    assert len(batch['added']) == 2 and not batch['errors']
    for row in batch['added']:
        same_file(wait_status(row['id'], 'completed'), folder / row['name'])

    missing = folder / 'common.txt'
    failed = added(cli('download', f'{server}/{missing.name}'))
    wait_status(failed, 'failed')
    shutil.copyfile(ROOT / 'notices/common.txt', missing)
    mcp.tool('retry', id=failed)
    same_file(wait_status(failed, 'completed'), missing)
    settings(speedLimitKB=512)
    cancelled = added(cli('download', f'{server}/{source.name}'))
    wait_status(cancelled, 'running')
    mcp.tool('cancel', id=cancelled)
    assert all(row['id'] != cancelled for row in cli('list-tasks'))
    same_file(cli('task', task), source)
    settings(speedLimitKB=0)
    print('批量下载、404 后重试、同名任务取消及原文件保护通过')


def video(mcp, server, folder, home):
    tools = BIN.parent / 'Resources/video/bin'
    ffmpeg, ffprobe = tools / 'ffmpeg', tools / 'ffprobe'
    sample = os.getenv('LINK_DOWNLOADER_TEST_VIDEO')
    source = folder / 'trailer.mp4'
    if sample:
        shutil.copyfile(sample, source)
    else:
        subprocess.run(['curl', '--fail', '--max-time', '80', '--max-filesize', '6000000', '-sSL',
                        'https://media.w3.org/2010/05/sintel/trailer.mp4', '-o', source], check=True)
    manifest = folder / 'sintel.mpd'
    subprocess.run([ffmpeg, '-v', 'error', '-i', source, '-map', '0:v:0', '-map', '0:a:0',
                    '-c', 'copy', '-f', 'dash', manifest], check=True)
    url = f'{server}/{manifest.name}'
    choices = mcp.tool('video_formats', url=url)['formats']
    chosen = next(option for option in choices if option['height'] > 0)
    task = added(mcp.tool('download_video', url=url, format=chosen['id']))
    row = wait_status(task, 'completed')
    assert row['size'] == Path(row['filePath']).stat().st_size
    actual = json.loads(subprocess.check_output([
        ffprobe, '-v', 'error', '-show_entries', 'stream=codec_type,height', '-of', 'json', row['filePath']
    ]))
    assert {(s['codec_type'], s.get('height')) for s in actual['streams']} == {('video', chosen['height']), ('audio', None)}
    subprocess.run([ffmpeg, '-v', 'error', '-xerror', '-i', row['filePath'], '-f', 'null', '-'], check=True)
    with sqlite3.connect(f'file:{home}/videos.sqlite?mode=ro', uri=True) as db:
        rows = db.execute('SELECT id, url, task FROM videos').fetchall()
        assert len(rows) == 1 and rows[0][0] == task
        assert url.encode() not in rows[0][1] and url not in rows[0][2]
    print(f'包内 yt-dlp 和 FFmpeg 完成 {chosen["height"]}p 视频及音轨合并，整片解码通过')

    transfer = added(cli('download-video', f'{server}/trailer.mp4'))
    wait_for(lambda: cli('task', transfer), lambda row: row['downloaded'] > 0)
    mcp.tool('pause', id=transfer)
    paused = wait_status(transfer, 'paused')
    assert 0 < paused['downloaded'] < source.stat().st_size
    crash_and_reconnect(home)
    assert mcp.tool('task', id=transfer)['status'] == 'paused'
    mcp.tool('resume', id=transfer)
    same_file(wait_status(transfer, 'completed'), source)
    assert not (Path(paused['saveDir']) / '.link-downloader' / transfer).exists()
    print('视频暂停、SQLite 持久化、钥匙串解密、重启续传和成品比对通过')


def run(work):
    home = work / 'data'
    os.environ['LINK_DOWNLOADER_HOME'] = str(home)
    assets = work / 'assets'
    assets.mkdir()
    for file in (BIN / 'pan-engine', ROOT / 'LICENSE', ROOT / 'README.md'):
        shutil.copyfile(file, assets / file.name)
    module = subprocess.check_output(['go', 'list', '-mod=readonly', '-m', '-f', '{{.Dir}}',
                                      'github.com/anacrolix/torrent'], cwd=ROOT / 'pan', text=True).strip()
    torrent = Path(module) / 'testdata/sintel.torrent'
    try:
        with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
            assert all(item['running'] for item in pool.map(cli, ['ensure'] * 3))
        assert stat.S_IMODE((home / 'service.sock').stat().st_mode) == 0o600
        settings(downloadDir=str(work / '下载 文件'), connsPerTask=1, maxAutoRetries=0, speedLimitKB=2048)
        with process(BUILD / 'bin/serve-files', assets) as http, process(BIN / 'link-mcp') as child:
            server = http.stdout.readline().strip()
            assert server.startswith('http://127.0.0.1:')
            mcp = MCP(child)
            assert URI in {row['uri'] for row in mcp.request('resources/list')['resources']}
            mcp.request('resources/subscribe', {'uri': URI})
            assert mcp.snapshot() == []
            accounts = mcp.tool('accounts')['result']
            assert {row['provider'] for row in accounts} == {'baidu', 'quark', 'pan123', 'mega', 'pikpak'}
            assert all('uid' not in row and 'token' not in row for row in accounts)
            assert not mcp.tool('telegram_status')['loggedIn']
            share(mcp, torrent)
            direct(mcp, server, assets, home)
            video(mcp, server, assets, home)
            mcp.request('resources/unsubscribe', {'uri': URI})
            if os.getenv('RUN_WINDOW_TEST') == '1':
                destination = work / 'App 下载'
                settings(downloadDir=str(destination), speedLimitKB=400, theme='light')
                subprocess.run([ROOT / 'macos/tests/window.sh', server, torrent, BIN.parent], check=True, timeout=120)
                completed = [row for row in mcp.snapshot() if row['saveDir'] == str(destination)]
                assert len(completed) == 2
                for row in completed:
                    same_file(row, assets / row['name'])
                print('MCP 已读到 App 发起并在关窗后完成的任务')
            with tempfile.TemporaryDirectory(prefix='iso-', dir=BUILD) as directory:
                isolation(Path(directory), server, assets)
    finally:
        if (home / 'service.plist').exists():
            subprocess.run(['launchctl', 'bootout', launch_job(home)], timeout=20, check=True)
            wait_for(lambda: (home / 'service.sock').exists(), lambda exists: not exists, timeout=12)
            for lock in (home / 'service.lock', home / 'pan/engine.lock'):
                wait_for(lambda path=lock: unlocked(path), bool, timeout=12)
            remove_test_key(home)


if __name__ == '__main__':
    BIN = (Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / 'dist/LinkDownloader.app').resolve() / 'Contents/MacOS'
    with tempfile.TemporaryDirectory(prefix='ipc-', dir=BUILD) as directory:
        run(Path(directory))
