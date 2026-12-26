"""Explicit offline compatibility run. Pass yt-dlp path, expected version and fresh evidence directory."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_lifecycle as t
import mutagen

exe, version, output = sys.argv[1:]
out = Path(output).resolve()
out.mkdir(parents=True)
for key in ('TEMP', 'TMP', 'APPDATA', 'LOCALAPPDATA'):
    os.environ[key] = str(out)
t.EXE = Path(exe).resolve()
t.EXPECTED_VERSION = version
source = (t.ROOT / 'YoutubeAudioDownloader.ps1').read_text('utf-8-sig')
template = re.search(r"Join-Path \$destination '(%\(playlist_index[^']+)'", source)[1]
selector = re.search(r'\$formatSelector = "([^"]+)"', source)[1]
fixture = out / 'fixture/yt_dlp_plugins/extractor/lifecycle_fixture.py'
fixture.parent.mkdir(parents=True)
fixture.write_text((Path(__file__).parent / 'yt_dlp_plugins/extractor/lifecycle_fixture.py').read_text().replace(
    'return self.playlist_result', '''import json, os
        rows = json.loads(os.environ['YAD_ROWS'])
        entries = [dict(entries[0], id=f"fixture{i:04}", title=title, format_id=fid, acodec=codec,
                        vcodec=video, ext=ext, url=f"{base}/{stem}.{ext}")
                   for i,(fid,ext,codec,video,title,stem) in enumerate(rows)]
        for entry, spec in zip(entries, rows):
            if isinstance(spec[0], list):
                for k in ('format_id','acodec','vcodec','url','ext'):
                    entry.pop(k)
                entry['formats'] = [dict(format_id=f, ext=e, acodec=a, vcodec=v, url=f"{base}/{s}.{e}")
                                    for f,e,a,v,_,s in spec[0]]
        if os.getenv('YAD_SINGLE'):
            return entries[0]
        return self.playlist_result'''), encoding='utf8')
T = t.LifecycleTests
T.silence = True
T.setUpClass()
ff = str(t.ROOT / 'tools/ffmpeg.exe')
def row(fid, ext='webm', codec='opus', video='none', title='測試 日本 [774] & Song', stem='tone'):
    return [fid, ext, codec, video, title, stem]

def run(name, rows, target=None, directory=None, archive=None):
    dest = out / (directory or name)
    dest.mkdir(exist_ok=True)
    opts = ['-f', 'bestaudio/best', '-x', '--audio-format', target, '--audio-quality', '0'] if target else [
        '-f', selector, '--remux-video', 'webm>opus']
    if '--no-overwrites' in source:
        opts.append('--no-overwrites')
    if not target:
        opts += ['--use-postprocessor', re.search(r"'(SourceAudioFilter:when=\w+)'",source)[1]]
    else:
        opts += ['--use-postprocessor', re.search(r"'(SourceAudioFilter:when=\w+;preserve=false)'",source)[1]]
    if archive:
        opts += ['--download-archive', str(out / archive)]
    if name.startswith('single'):
        opts += ['--no-playlist','--break-match-filters','!playlist_id & id = fixture0000']
    else:
        opts += ['--yes-playlist']
    for pp, stage in [('SourceMetadataPrepare','video'), ('SourceMetadata','after_move')]:
        if name == 'failure' and stage == 'after_move':
            opts += ['--use-postprocessor', 'FailWriter:when=after_move']
        else:
            opts += ['--use-postprocessor', f'{pp}:when={stage};client=fixture;preserve={str(not target).lower()}'
                     + (';target='+ (target or 'opus') if stage=='video' else '')]
    before = 'ITEM_START' if target else 'PREFERRED_FORMAT'
    args = [str(t.EXE), '--ignore-config', '--no-cache-dir', '--proxy', '', '--no-plugin-dirs',
            '--plugin-dirs', str(out), '--plugin-dirs', str(t.ROOT/'plugins'), '--no-update',
            '--ffmpeg-location', str(t.ROOT/'tools'), '--newline','--no-mtime','--no-quiet',
            '--abort-on-error' if name.startswith('single') else '--ignore-errors',
            '--windows-filenames', *opts, '--embed-metadata','--embed-thumbnail','--convert-thumbnails','jpg',
            '--print',re.search(r"'(before_dl:__YAD_"+before+r"__[^']+)'",source)[1],
            '--print','after_video:__YAD_ITEM_SUCCESS__%(.{id,playlist_index,playlist_count,n_entries,format_id})j',
            '--progress','-o',str(dest/template),'--print',
            'playlist:__YAD_PLAYLIST_FINISHED__%(.{id,playlist_count,n_entries})j','--',
            f'lifecyclefixture:{T.server.server_port}/webm']
    r = subprocess.run(args, capture_output=True, encoding='utf8', errors='replace', timeout=90,
                       env=dict(os.environ, YAD_ROWS=json.dumps(rows), YAD_SINGLE='1' if name.startswith('single') else ''))
    for stream in ('stdout','stderr'):
        (out/f'{name}.{stream}').write_text(getattr(r,stream), encoding='utf8')
    print(name, r.returncode, r.stdout.count('__YAD_FINALIZED__'), r.stderr[-250:], flush=True)
    return r

def digest(f):
    return hashlib.sha256(f.read_bytes()).hexdigest()

try:
    for stem, args in [('vorbis.webm',['-i',str(T.media/'tone.opus'),'-c:a','libvorbis']),
                       ('video.mp4',['-f','lavfi','-i','color=s=16x16:d=0.1','-i',str(T.media/'tone.m4a'),'-c:v','mpeg4','-c:a','copy'])]:
        subprocess.run([ff,'-loglevel','error',*args,str(T.media/stem)], check=True)
        T.hashes[stem] = digest(T.media/stem)
    failure = fixture.parent.parent / 'postprocessor/failure.py'
    failure.parent.mkdir()
    failure.write_text("""from yt_dlp_plugins.postprocessor.source_metadata import SourceMetadataPP
from yt_dlp.utils import PostProcessingError
class FailWriterPP(SourceMetadataPP):
    def _write_opus(self, *args):
        raise PostProcessingError('fixture metadata save failed')
""")
    if os.getenv('YAD_REVIEW'):
        a,b,c,d = row('774'),row('141','m4a','aac'),row('251','opus'),row('140','m4a','aac')
        bad = row('774','webm','aac')
        video = row('141','mp4','aac','mpeg4',stem='video')
        result = run('priority',[row([a,b,c,d]),row([bad,b,c]),row([bad,video,c]),row([bad,video,d]),
                                 row('774','m4a','aac'),row('251','webm',None)])
        assert result.returncode and result.stdout.count('__YAD_FINALIZED__') == 5
        for i, fid in enumerate(('774','141','251','140','774')):
            assert any(f'[{fid}] [fixture{i:04}].' in f.name for f in (out/'priority').iterdir())
        assert run('partial',[video,a,video,c]).stdout.count('__YAD_FINALIZED__')==2
        protected = out/'protected'
        protected.mkdir()
        extensions = ['webm','OPUS','webm.part','jpg','png','temp.opus','opus']
        for i,ext in enumerate(extensions):
            (protected/f'{i+1} - collision [774] [fixture{i:04}].{ext}').write_bytes(b'fixture' if i!=6 else b'')
        hashes = {f:digest(f) for f in protected.iterdir()}
        result = run('conflict',[row('774',title='collision')]*len(extensions)+[b],directory='protected',archive='protected.txt')
        assert result.stderr.count('YAD destination already exists')==len(extensions)
        assert (out/'protected.txt').read_text().splitlines()==['lifecyclefixture fixture0007']
        for f,h in hashes.items():
            print(f.name,h,digest(f))
            assert digest(f)==h
        for mode,target in [('single',None),('mp3','mp3')]:
            assert run(mode,[a],target).returncode==0
            f, = (out/mode).iterdir()
            h = digest(f)
            assert run(mode+'Repeat',[a],target,directory=mode).returncode
            print(f.name,h,digest(f))
            assert digest(f)==h
        titles = ('CON','a:*?"<>|/\\. ','🎵 [fixture0000] [774]','字'*159+'🎵x','字'*159+'🎵y')
        assert run('names',[row('251',title=x) for x in titles]).returncode==0
        for i,title in enumerate(titles):
            f, = [f for f in (out/'names').iterdir() if f.name.endswith(f' [251] [fixture{i:04}].opus')]
            # Standard title mapping has always trimmed surrounding whitespace.
            assert mutagen.File(f)['title']==[title.strip()]
            assert '�' not in f.name
        # Both supported yt-dlp builds expose bad/path as the selector ID bad_path.
        ids = ('NA','None','unknown','null','0','bad/path','x'*33,'','123-4')
        result = run('ids',[row(x) for x in ids])
        assert result.returncode==0
        for i, expected in enumerate(('','','','','','bad_path','','','123-4')):
            f, = [f for f in (out/'ids').iterdir() if f.name.endswith(
                f' [{expected or "unknown"}] [fixture{i:04}].opus')]
            assert mutagen.File(f)['source_format_id']==[expected]
            if expected:
                assert f'Downloading 1 format(s): {expected}' in result.stdout
        print('Review PASS',version)
        sys.exit()
    bad = run('unsafe',[row('18','mp4','aac','mpeg4',stem='video'),row('171','webm','vorbis',stem='vorbis')])
    print('unsafe files', list((out/'unsafe').iterdir()),flush=True)
    rows = [row('774'),row('141','m4a','aac'),row('251'),row('140','m4a','aac'),row('NA'),
            row('audio-42',title='長'*320),row('None'),row('x'*90)]
    dst = out/'mix'
    dst.mkdir()
    old = dst/'1 - 測試 日本 [774] & Song [fixture0000].opus'
    old.write_bytes(b'old')
    assert run('mix',rows,archive='archive.txt').returncode == 0
    archived = digest(out/'archive.txt')
    assert run('archive',[row('251')]+rows[1:],archive='archive.txt').stdout.count('recorded in the archive') == len(rows)
    assert digest(out/'archive.txt') == archived
    run('mp3',[row('774')],'mp3')
    run('convert',[row('141','m4a','aac')],'opus')
    assert old.read_bytes()==b'old'
    assert bad.returncode and not list((out/'unsafe').glob('*'))
    for mode, items in [('mix',rows),('mp3',[row('774')]),('convert',[row('141','m4a','aac')])]:
        for i,(fid,ext,codec,*_) in enumerate(items):
            suffix = 'mp3' if mode=='mp3' else 'opus' if mode=='convert' or ext=='webm' else 'm4a'
            label = fid if fid not in ('NA','None','x'*90) else 'unknown'
            vid = f'fixture{i:04}'
            f, = [f for f in (out/mode).iterdir() if f.name.endswith(f' [{label}] [{vid}].{suffix}')]
            m = mutagen.File(f)
            def tag(key):
                if suffix=='mp3':
                    return str(m.get('TXXX:'+key,''))
                if suffix=='m4a':
                    return bytes(m.get('----:com.apple.iTunes:'+key,[b''])[0]).decode()
                return m.get(key,[''])[0]
            assert tag('SOURCE_FORMAT_ID') == ('' if label=='unknown' else fid) and tag('YOUTUBE_ID')==vid
            assert tag('SOURCE_URL') and tag('SOURCE_CODEC').lower()==codec
            if suffix=='opus':
                assert m['title']==[items[i][4]] and m['artist']==['Fixture Artist'] and m['album']==['Fixture Album']
            assert m.get('metadata_block_picture') or m.get('covr') or m.tags.getall('APIC')
            probe = json.loads(subprocess.check_output(['ffprobe','-v','error','-show_streams','-show_format','-of','json',str(f)]))
            audio = next(s for s in probe['streams'] if s['codec_type']=='audio')
            assert audio['codec_name']==('mp3' if suffix=='mp3' else 'aac' if suffix=='m4a' else 'opus')
            print(f.name, audio['codec_name'], probe['format']['format_name'], digest(f))
            if mode=='mix':
                def packets(path):
                    return subprocess.check_output([ff,'-v','error','-i',str(path),'-map','0:a','-c','copy','-f','hash','-'])
                assert packets(f)==packets(T.media/f'tone.{ext}')
    hashes = {f:digest(f) for f in dst.iterdir()}
    repeated = run('repeat',rows[:2],directory='mix')
    assert repeated.returncode and repeated.stderr.count('YAD destination already exists')==2
    assert hashes=={f:digest(f) for f in dst.iterdir()}
    assert run('different',[row('251')],directory='mix').returncode==0
    assert all(digest(f)==h for f,h in hashes.items()) and len(list(dst.iterdir()))==len(hashes)+1
    failed = run('failure',[row('774')],archive='failure.txt')
    assert failed.returncode and '__YAD_OUTPUT_FAILED__' in failed.stdout and '__YAD_FINALIZED__' not in failed.stdout
    assert run('single',[row('774')]).returncode==0
    assert (out/'single'/'測試 日本 [774] & Song [774] [fixture0000].opus').is_file()
    print('PASS',version,'failure archive exists:',(out/'failure.txt').exists())
finally:
    T.tearDownClass()
