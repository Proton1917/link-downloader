import ctypes
import errno
import fcntl
import json
import logging
import os
import re
import shutil
import signal
import stat
import sys
import threading
import time
from pathlib import Path
from urllib.parse import urlsplit

VIDEO_DIR = Path(__file__).resolve().parent
BUNDLED = (VIDEO_DIR.parent / 'app' / 'core').is_dir()
PROJECT_ROOT = VIDEO_DIR.parents[1]
APP_ROOT = VIDEO_DIR.parent if BUNDLED else PROJECT_ROOT / 'build' / 'video-core'
URL = re.compile(r'https?://[^\s<>"\']+', re.IGNORECASE)
TASK_ID = re.compile(r'[a-zA-Z0-9_-]{1,128}\Z')
RENAME_EXCL = 0x00000004
NETWORK_WAIT = 180


class WorkerError(Exception):
    pass


def configure():
    if not (APP_ROOT / 'app' / 'core').is_dir():
        raise WorkerError('请先准备视频解析组件')
    sys.path[:0] = [str(APP_ROOT), str(VIDEO_DIR / 'site-packages')]
    sys.dont_write_bytecode = True
    runtime_data = (Path.home() / 'Library' / 'Application Support' / 'LinkDownloader' if BUNDLED
                    else PROJECT_ROOT / 'build' / 'video-data')
    runtime_data = Path(os.environ.get('LINK_DOWNLOADER_VIDEO_DATA') or runtime_data)
    temp = runtime_data / 'tmp'
    temp.mkdir(parents=True, exist_ok=True)
    os.environ['APPDATA'] = str(runtime_data)
    os.environ['TMPDIR'] = str(temp)
    os.environ['PATH'] = os.pathsep.join((
        str(VIDEO_DIR / 'bin'), os.environ.get('PATH', ''), '/opt/homebrew/bin', '/usr/local/bin', '/usr/bin',
    ))


def validated_request(request):
    if not isinstance(request, dict):
        raise WorkerError('请求须为 JSON 对象')
    action = request.get('action')
    if action not in ('formats', 'download'):
        raise WorkerError('请选择查询格式或下载视频')
    url = request.get('url')
    parsed = urlsplit(url) if isinstance(url, str) else None
    if not parsed or parsed.scheme not in ('http', 'https') or not parsed.hostname:
        raise WorkerError('请输入 HTTP 或 HTTPS 视频链接')
    return action, url


def media_options(core, info):
    options = core.build_options(info)
    return {option.format: option for option in options
            if option.format and option.kind in ('video', 'audio') and not option.convert}


def describe(info, options):
    from yt_dlp.utils import get_compatible_ext

    formats = {item['format_id']: item for item in info.get('formats') or [info] if item.get('format_id')}
    choices = []
    for key, option in options.items():
        streams = [formats[stream] for stream, _ in option.streams if stream in formats]
        video = streams[0] if streams else info
        ext = video.get('ext') or ''
        if len(streams) == 2:
            audio = streams[1]
            ext = get_compatible_ext(vcodecs=[video.get('vcodec')], acodecs=[audio.get('acodec')],
                                     vexts=[ext], aexts=[audio.get('ext')])
        choices.append({'id': key, 'label': clean_text(option.label), 'ext': ext,
                        'height': int(video.get('height') or 0), 'size': option.size})
    return choices


def clean_text(text):
    from app.core.redaction import redact

    return URL.sub('…', redact(text))


def title_of(info):
    return clean_text(info.get('title') or info.get('id') or '视频')


class Progress:
    def __init__(self, name, streams, emit):
        self.name = name
        self.emit = emit
        self.downloaded = {}
        self.sizes = dict(streams)
        self.last_update = 0.0

    def send(self, phase, speed):
        downloaded = sum(self.downloaded.values())
        size = max(downloaded, sum(self.sizes.values())) if all(self.sizes.values()) else 0
        self.emit({'progress': {'downloaded': downloaded, 'size': size, 'speed': speed,
                                'phase': phase, 'name': self.name}})

    def downloading(self, event):
        if event['status'] not in ('downloading', 'finished'):
            return
        key = event['info_dict']['format_id']
        downloaded = int(event.get('downloaded_bytes') or 0)
        if event['status'] == 'finished':
            self.sizes[key] = int(event.get('total_bytes') or downloaded)
        else:
            self.sizes[key] = int(event.get('total_bytes') or event.get('total_bytes_estimate')
                                  or self.sizes.get(key, 0))
        self.downloaded[key] = downloaded
        now = time.monotonic()
        if event['status'] == 'finished' or now - self.last_update >= 0.25:
            self.send('downloading', int(event.get('speed') or 0))
            self.last_update = now

    def processing(self, event):
        if event['postprocessor'] == 'Merger' and event['status'] == 'started':
            self.send('merging', 0)


def exclusive_rename(source, target):
    rename = ctypes.CDLL(None, use_errno=True).renamex_np
    rename.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
    rename.restype = ctypes.c_int
    if rename(os.fsencode(source), os.fsencode(target), RENAME_EXCL):
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error), target)


def completed_file(save_dir, marker):
    try:
        entry = json.loads(marker.read_text(encoding='utf-8'))
        name, expected_identity = entry['name'], entry['identity']
        if not name or name != Path(name).name or name in ('.', '..'):
            return None
        output = save_dir / name
        identity = output.lstat()
    except (FileNotFoundError, ValueError, KeyError, TypeError):
        return None

    if (stat.S_ISREG(identity.st_mode)
            and [identity.st_dev, identity.st_ino, identity.st_size] == expected_identity):
        return {'filePath': str(output), 'name': output.name, 'size': identity.st_size}
    return None


def publish(source, save_dir, marker, title):
    from yt_dlp.utils import sanitize_filename

    stem = sanitize_filename(title).encode('utf-8', 'replace')[:180].decode('utf-8', 'ignore').strip(' .') or '视频'
    identity = source.stat()
    if identity.st_size == 0:
        raise WorkerError('下载结果为空，请重试')
    sequence = 0
    while True:
        suffix = f' ({sequence})' if sequence else ''
        name = f'{stem}{suffix}{source.suffix}'
        output = save_dir / name
        temporary = marker.with_suffix('.tmp')
        # 进程退出前记住原文件身份，重启时可判断独占改名是否已完成。
        with temporary.open('w', encoding='utf-8') as stream:
            json.dump({'name': name, 'identity': [identity.st_dev, identity.st_ino, identity.st_size]}, stream)
        temporary.replace(marker)
        try:
            exclusive_rename(source, output)
        except FileExistsError:
            sequence += 1
            continue
        return {'filePath': str(output), 'name': name, 'size': identity.st_size}


def download(core, opts, info, selected, stage, emit):
    ffmpeg = shutil.which('ffmpeg')
    if not ffmpeg or not shutil.which('ffprobe', path=str(Path(ffmpeg).parent)):
        raise WorkerError('需要在同一目录安装 FFmpeg 和 ffprobe')
    progress = Progress(title_of(info), selected.streams if selected else (), emit)
    fragment_state = core.fragfix.FragState()
    options = {**opts,
               'ffmpeg_location': str(Path(ffmpeg).parent),
               'outtmpl': {'default': str(stage).replace('%', '%%') + '/media.%(format_id)s.%(ext)s'},
               'continuedl': True, 'nopart': False, 'overwrites': False, 'skip_unavailable_fragments': False,
               'vd_frag': fragment_state,
               'progress_hooks': [progress.downloading], 'postprocessor_hooks': [progress.processing]}
    if selected:
        options['format'] = selected.format
    elif info.get('requested_formats'):
        progress.sizes = {f['format_id']: core._size(f, info.get('duration')) for f in info['requested_formats']}
    progress.send('downloading', 0)
    chosen_ids = [fid for fid, _ in selected.streams if fid] if selected else list(progress.sizes)
    checkpoint, deadline, attempts = -1, 0.0, 0
    while True:
        fragment_state.next_round()
        try:
            with core.new_ydl(dict(options)) as ydl:
                core.pick_fast_urls(info, chosen_ids, ydl)
                result = ydl.process_ie_result(info, download=True)
            break
        except core.yt().DownloadError as failure:
            if not (fragment_state.offline and fragment_state.reconnect):
                raise
            downloaded = sum(progress.downloaded.values())
            if downloaded > checkpoint:
                checkpoint, deadline, attempts = downloaded, time.monotonic() + NETWORK_WAIT, 0
            progress.send('reconnecting', 0)
            with core.new_ydl(dict(opts)) as check:
                while True:
                    delay = core._retry_sleep(attempts)
                    if time.monotonic() + delay + core.fragfix.ASK_TIMEOUT > deadline:
                        raise WorkerError('网络连接尚未恢复，可以重试接着下载') from failure
                    time.sleep(delay)
                    attempts += 1
                    if core.fragfix.probe(check, *fragment_state.reconnect) != 'disconnected':
                        break
    path = (result.get('requested_downloads') or [{}])[0].get('filepath') or result.get('filepath')
    source = Path(path).resolve() if path else None
    if not source or source.parent != stage or not source.is_file():
        raise WorkerError('下载结束后找不到视频文件，请重试')
    return source


def parse(core, opts, url):
    info = core.extract(opts, url)
    if info.get('_type') in ('playlist', 'multi_video'):
        entries = [entry for entry in info.get('entries') or [] if entry]
        if len(entries) != 1 or not entries[0].get('formats'):
            raise WorkerError('请提供单个视频的链接')
        info = entries[0]
    if info.get('is_live'):
        raise WorkerError('请提供点播视频链接')
    return info


def process(core, settings, action, url, request, emit):
    opts = {**core.base_options(settings, core._Logger()), 'cachedir': False}
    if action == 'formats':
        info = parse(core, opts, url)
        return {'title': title_of(info), 'formats': describe(info, media_options(core, info))}

    job_id = request.get('id')
    save_dir = request.get('saveDir')
    if not isinstance(job_id, str) or not TASK_ID.fullmatch(job_id):
        raise WorkerError('下载任务 ID 无效')
    if not isinstance(save_dir, str) or not Path(save_dir).is_absolute():
        raise WorkerError('请选择绝对路径作为保存目录')
    selected_id = request.get('format') or 'best'
    save_dir = Path(save_dir).resolve()
    staging_root = save_dir / '.link-downloader'
    staging_root.mkdir(parents=True, exist_ok=True, mode=0o700)
    stage = staging_root / job_id
    if staging_root.is_symlink() or stage.is_symlink():
        raise WorkerError('视频暂存目录需要是保存位置内的实际文件夹')
    stage.mkdir(exist_ok=True, mode=0o700)
    marker = stage / 'publication.json'
    with (stage / 'lock').open('a') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise WorkerError('下载任务正在运行') from None
        if result := completed_file(save_dir, marker):
            return result
        info = parse(core, opts, url)
        options = media_options(core, info)
        if not options:
            raise WorkerError('链接里没有可下载的视频或音频格式')
        selected = options.get(selected_id) if isinstance(selected_id, str) else None
        if selected_id != 'best' and not selected:
            raise WorkerError(core.FORMAT_GONE)
        source = download(core, opts, info, selected, stage, emit)
        return publish(source, save_dir, marker, title_of(info))


def error_message(core, failure, url, action):
    if isinstance(failure, WorkerError):
        return str(failure)
    if isinstance(failure, ModuleNotFoundError) or core is None:
        return '视频解析组件未完整安装'
    hint, raw = core.friendly_error(failure, url)
    if action == 'formats':
        hint = core.parse_message(hint, raw)
    if hint in core.HINTS or hint in {
        core.FORMAT_GONE, core.DISK_FULL, core.NO_WRITE_ACCESS, core.FILE_TOO_BIG, core.DISK_ERROR,
        core.OUTDATED_TEXT, core.OUTDATED_LATEST_TEXT, core.FILE_LOCKED,
    }:
        return hint
    if match := re.search(r'HTTP Error ([1-5][0-9]{2})\b', raw):
        return f'视频服务返回 HTTP {match[1]}'
    if isinstance(failure, OSError) and failure.errno == errno.ENOTSUP:
        return '保存位置的文件系统不支持安全保存，请换一个目录'
    if re.search(r'Unsupported URL', raw, re.IGNORECASE):
        return '暂未支持此视频链接'
    if re.search(r'Private video|Login required|Sign in', raw, re.IGNORECASE):
        return '此视频需要登录后访问'
    return '解析视频失败，请检查链接和网络后重试' if action == 'formats' else '下载视频失败，请重试'


def watch_parent(finished):
    pid = os.getpid()
    if os.getpgrp() != pid:
        raise WorkerError('视频下载进程需要独立的进程组')

    def watch():
        # 用文件描述符等 EOF，避免线程退出时占着 Python 的输入缓冲锁。
        while os.read(sys.stdin.fileno(), 1):
            if finished.is_set():
                return
        if not finished.is_set():
            os.killpg(pid, signal.SIGTERM)

    threading.Thread(target=watch, daemon=True).start()


def main():
    protocol = os.fdopen(os.dup(sys.stdout.fileno()), 'w', encoding='utf-8', buffering=1)
    with open(os.devnull, 'wb') as sink:
        os.dup2(sink.fileno(), sys.stdout.fileno())
        os.dup2(sink.fileno(), sys.stderr.fileno())
    logging.disable(logging.CRITICAL)
    finished = threading.Event()

    def emit(message):
        if 'progress' not in message:
            finished.set()
        print(json.dumps(message), file=protocol)

    core, url, action = None, '', ''
    try:
        request = json.loads(sys.stdin.buffer.readline())
        action, url = validated_request(request)
    except (ValueError, WorkerError) as failure:
        emit({'error': str(failure) if isinstance(failure, WorkerError) else '视频请求格式无效'})
        return 1
    try:
        if os.environ.get('LINK_DOWNLOADER_VIDEO_WATCH_STDIN') == '1':
            watch_parent(finished)
        configure()
        from app import core
        from app.config import Settings

        emit({'result': process(core, Settings(cookie_mode='none'), action, url, request, emit)})
        return 0
    except Exception as failure:  # noqa: BLE001 - 进程边界只输出经过筛选的错误信息
        emit({'error': error_message(core, failure, url, action)})
        return 1


if __name__ == '__main__':
    sys.exit(main())
