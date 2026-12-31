from __future__ import annotations

import json
import os
import re
from datetime import datetime
from pathlib import Path

from yt_dlp.dependencies import mutagen
from yt_dlp.postprocessor.common import PostProcessor
from yt_dlp.utils import DownloadCancelled, ExtractorError, PostProcessingError

if mutagen:
    from mutagen.flac import FLAC
    from mutagen.id3 import TXXX
    from mutagen.mp3 import MP3
    from mutagen.mp4 import MP4, MP4FreeForm
    from mutagen.oggopus import OggOpus
    from mutagen.wave import WAVE


# Process-local admission signal, not an embedded tag or public metadata field.
# yt-dlp's clean info serialization removes double-underscore private keys.
SOURCE_METADATA_SUCCESS_KEY = '__yad_source_metadata_finalized_v1'


def _reject(info, reason):
    identity = {k: info.get(k) for k in ('id', 'playlist_index')}
    raise ExtractorError(f'YAD {reason} ' + json.dumps(identity), expected=True)


def _compatible(fmt):
    ext, codec = fmt.get('ext'), fmt.get('acodec') or ''
    if fmt.get('vcodec') != 'none' or not isinstance(codec, str):
        return False
    if ext in ('webm', 'opus'):
        return codec == 'opus'
    if ext in ('m4a', 'mp4'):
        return codec in ('aac', 'opus') or codec.startswith('mp4a.')
    return (ext == 'wav' and codec.startswith('pcm_')) or ext == codec in ('mp3', 'flac')


def _safe_id(raw):
    if type(raw) is int:
        raw = str(raw) if raw > 0 else ''
    return raw if (
        isinstance(raw, str) and re.fullmatch(r'[A-Za-z0-9_-][A-Za-z0-9_.-]{0,31}', raw)
        and raw.lower() not in ('na', 'none', 'null', 'unknown', '0')
    ) else ''


class SourceAudioFilterPP(PostProcessor):
    """Discard unsafe pairs before evaluating the per-item priority selector."""

    def __init__(self, downloader=None, preserve='true', guard='off'):
        super().__init__(downloader)
        self.guard = guard
        if guard in ('resume', 'manual'):
            self._downloader.params['yad_resume'] = True
        self.next_index = None
        self._preserve = preserve == 'true'

    def run(self, info):
        if self.guard != 'off':
            # Abort the playlist even under --ignore-errors, before media or artwork.
            if self.next_index is None:
                self.identity = json.loads(os.environ.pop('YAD_PLAYLIST_GUARD'))
                self.next_index = self.identity['From']
            plan = self.identity
            # An unavailable entry may be skipped before pre_process runs.
            position = info.get('playlist_index')
            offset = position - plan['First'] if type(position) is int else -1
            if self.guard == 'manual':
                # Use the original playlist index, never the ordinal in this run.
                positions = plan.get('Positions', [])
                if position not in positions or not plan.get('BoundaryV3'):
                    self._downloader.to_stdout('__YAD_UNSAFE_PLAYLIST__')
                    raise DownloadCancelled()
                offset = positions.index(position)
            if (info.get('playlist_id') != plan['Id']
                    or info.get('playlist_count') != plan['Total']
                    or type(position) is not int or position < self.next_index
                    or not 0 <= offset < len(plan['Ids'])
                    or info.get('id') != plan['Ids'][offset]):
                self._downloader.to_stdout('__YAD_UNSAFE_PLAYLIST__')
                raise DownloadCancelled()
            if self.guard == 'manual' or (self.guard == 'resume' and position == plan['From']):
                self._downloader.params['yad_resume_position'] = position
            # Initial and manual jobs report entry into pre_process.
            # Publish before any media/artwork work. This is never a success marker.
            if self.guard in ('initial', 'manual') and plan.get('BoundaryV3'):
                try:
                    import mmap
                    import sys
                    # Shared pages survive a killed writer while the worker owns
                    # the mapping. No paths, identities or credentials are stored.
                    import uuid
                    name = plan['BoundaryV3']
                    stamp = uuid.UUID(hex=name[-32:]).bytes_le
                    with mmap.mmap(-1, len(plan['Ids']) + 17, tagname=name) as marks:
                        if marks[0] != 168 or marks[-16:] != stamp or marks[offset + 1]:
                            raise DownloadCancelled()
                        marks[offset + 1] = 1
                    self._downloader.to_stdout(f'__YAD_BOUNDARY__{position}')
                    sys.stdout.flush()
                except Exception:
                    raise DownloadCancelled() from None
            self.next_index = position + 1
        formats = info.get('formats')
        # yt-dlp may synthesize indexes or replace selector punctuation later.
        for fmt in formats or [info]:
            fmt['yad_source_id'] = _safe_id(fmt.get('format_id'))
        if not self._preserve:
            return [], info
        if formats:
            formats[:] = [fmt for fmt in formats if _compatible(fmt)]
            if not formats:
                _reject(info, 'unsupported audio format')
        elif not _compatible(info):
            _reject(info, 'unsupported audio format')
        return [], info


class SourceMetadataPP(PostProcessor):
    """Persist the exact selected YouTube audio format in the output file."""

    def __init__(self, downloader=None, client='Auto', preserve='false', target=''):
        super().__init__(downloader)
        self._target = target
        self._client = client or 'Unknown'
        self._preserve = str(preserve).lower() in ('1', 'true', 'yes')

    @staticmethod
    def _selected_audio(info):
        def find_audio(candidates):
            for candidate in candidates or []:
                nested = candidate.get('requested_formats') or []
                if nested:
                    yield from find_audio(nested)
                elif candidate.get('acodec') not in (None, 'none'):
                    yield candidate

        candidates = info.get('requested_downloads') or info.get('requested_formats')
        if not candidates:
            return info
        streams = list(find_audio(candidates))
        return streams[0] if len(streams) == 1 else {}

    @staticmethod
    def _codec_name(value):
        codec = str(value or '').strip()
        lowered = codec.lower()
        if 'opus' in lowered:
            return 'opus'
        if lowered == 'aac' or lowered.startswith('mp4a'):
            return 'aac'
        return codec

    @staticmethod
    def _abr_value(value):
        if value in (None, ''):
            return ''
        try:
            return f'{float(value):.3f}'.rstrip('0').rstrip('.')
        except (TypeError, ValueError):
            return str(value)

    @staticmethod
    def _quality(format_id):
        return {
            '774': 'Premium Opus',
            '141': 'Premium AAC',
            '251': 'Standard Opus',
        }.get(format_id, 'Fallback')

    @staticmethod
    def _merge_comment(existing, source_line):
        def render(value):
            if isinstance(value, bytes):
                return value.decode('utf-8', errors='replace')
            return str(value)

        values = existing if isinstance(existing, (list, tuple)) else [existing]
        text = '\n'.join(render(value) for value in values if value)
        if source_line in text:
            return text
        return f'{text}\n{source_line}' if text else source_line

    @staticmethod
    def _standard_tags(info):
        def text(value):
            if isinstance(value, (list, tuple)):
                return ', '.join(str(item) for item in value if item)
            return str(value or '').strip()

        artist = next((text(info.get(key)) for key in (
            'artist', 'artists', 'creator', 'creators', 'uploader', 'channel')
            if text(info.get(key))), '')
        date = text(info.get('release_date') or info.get('upload_date') or info.get('release_year'))
        return {
            'title': text(info.get('track') or info.get('title')),
            'artist': artist,
            'album': text(info.get('album')),
            'track': text(info.get('track_number')),
            'date': date,
        }

    @staticmethod
    def _write_opus(path, tags, standard):
        media = OggOpus(path)
        for key, value in tags.items():
            media[key] = [value]
        mapping = {'title': 'TITLE', 'artist': 'ARTIST', 'album': 'ALBUM', 'track': 'TRACKNUMBER', 'date': 'DATE'}
        for field, key in mapping.items():
            if standard[field]:
                media[key] = [standard[field]]
        has_cover = bool(media.get('METADATA_BLOCK_PICTURE'))
        media.save()
        return has_cover

    @staticmethod
    def _write_m4a(path, tags, standard):
        media = MP4(path)
        if media.tags is None:
            media.add_tags()
        for key, value in tags.items():
            atom = f'----:com.apple.iTunes:{key}'
            media.tags[atom] = [MP4FreeForm(value.encode('utf-8'))]
        standard_atoms = {'title': '\xa9nam', 'artist': '\xa9ART', 'album': '\xa9alb', 'date': '\xa9day'}
        for field, atom in standard_atoms.items():
            if standard[field]:
                media.tags[atom] = [standard[field]]
        if standard['track']:
            try:
                media.tags['trkn'] = [(int(standard['track']), 0)]
            except ValueError:
                pass
        has_cover = bool(media.tags.get('covr'))
        media.save()
        return has_cover

    @staticmethod
    def _write_flac(path, tags, standard):
        media = FLAC(path)
        for key, value in tags.items():
            media[key] = [value]
        mapping = {'title': 'TITLE', 'artist': 'ARTIST', 'album': 'ALBUM', 'track': 'TRACKNUMBER', 'date': 'DATE'}
        for field, key in mapping.items():
            if standard[field]:
                media[key] = [standard[field]]
        has_cover = bool(media.pictures)
        media.save()
        return has_cover

    @staticmethod
    def _write_mp3(path, tags):
        media = MP3(path)
        if media.tags is None:
            media.add_tags()
        for key, value in tags.items():
            media.tags.delall(f'TXXX:{key}')
            media.tags.add(TXXX(encoding=3, desc=key, text=[value]))
        has_cover = bool(media.tags.getall('APIC'))
        media.save(v2_version=3)
        return has_cover

    @staticmethod
    def _write_wave(path, tags):
        media = WAVE(path)
        if media.tags is None:
            media.add_tags()
        for key, value in tags.items():
            media.tags.delall(f'TXXX:{key}')
            media.tags.add(TXXX(encoding=3, desc=key, text=[value]))
        has_cover = bool(media.tags.getall('APIC'))
        media.save(v2_version=3)
        return has_cover

    def _source_details(self, info):
        selected = self._selected_audio(info)
        format_id = info.get('yad_format', selected.get('format_id')) or ''
        codec = self._codec_name(selected.get('acodec') or info.get('acodec'))
        abr = self._abr_value(selected.get('abr') if selected.get('abr') is not None else info.get('abr'))
        source_url = str(info.get('webpage_url') or info.get('original_url') or '').strip()
        youtube_id = str(info.get('id') or '').strip()
        quality = self._quality(format_id)
        standard = self._standard_tags(info)
        tags = {
            'SOURCE_FORMAT_ID': format_id,
            'SOURCE_CODEC': codec,
            'SOURCE_ABR': abr,
            'SOURCE_CLIENT': self._client,
            'SOURCE_QUALITY': quality,
            'YOUTUBE_ID': youtube_id,
            'SOURCE_URL': source_url,
            'DOWNLOAD_DATE': datetime.now().astimezone().date().isoformat(),
        }
        playlist_title = str(info.get('playlist_title') or info.get('playlist') or '').strip()
        playlist_index = info.get('playlist_index')
        playlist_id = str(info.get('playlist_id') or '').strip()
        if playlist_title:
            tags['PLAYLIST_TITLE'] = playlist_title
        if playlist_index not in (None, ''):
            tags['PLAYLIST_INDEX'] = str(playlist_index)
        if playlist_id:
            tags['PLAYLIST_ID'] = playlist_id
        abr_display = f'{abr} kbps' if abr else 'Unknown'
        source_line = (
            f'Source: YouTube | Format: {format_id or "Unknown"} | '
            f'Codec: {codec or "Unknown"} | ABR: {abr_display} | Client: {self._client}'
        )
        return tags, standard, source_line, format_id, codec, abr_display

    def run(self, info):
        identity = json.dumps({k: info.get(k) for k in ('id', 'playlist_index')})
        try:
            result = self._finalize_output(info)
        except Exception:
            self._downloader.to_stdout('__YAD_OUTPUT_FAILED__' + identity)
            raise
        self._downloader.to_stdout('__YAD_FINALIZED__' + identity)
        return result

    def _finalize_output(self, info):
        # A reused info dictionary must not retain success from an earlier run.
        info.pop(SOURCE_METADATA_SUCCESS_KEY, None)
        if not mutagen:
            raise PostProcessingError('yt-dlp build does not include mutagen; source metadata was not written')

        tags, standard, source_line, format_id, codec, abr_display = self._source_details(info)

        path = info.get('filepath')
        if not path or not Path(path).is_file():
            raise PostProcessingError('final media file was not found for source metadata tagging')
        ext = str(info.get('ext') or Path(path).suffix.lstrip('.')).lower()
        if ext == 'opus':
            has_cover = self._write_opus(path, tags, standard)
        elif ext in ('m4a', 'mp4', 'mov'):
            has_cover = self._write_m4a(path, tags, standard)
        elif ext == 'flac':
            has_cover = self._write_flac(path, tags, standard)
        elif ext == 'mp3':
            has_cover = self._write_mp3(path, tags)
        elif ext == 'wav':
            has_cover = self._write_wave(path, tags)
        else:
            raise PostProcessingError(f'custom source metadata is not supported for .{ext}')

        self.to_screen('[Metadata] Title/artist metadata and source tags embedded')
        self.to_screen('[Thumbnail] Cover embedded' if has_cover else '[Thumbnail] Cover unavailable')
        self.to_screen(
            f'[Source] format={format_id or "Unknown"}; codec={codec or "Unknown"}; '
            f'abr={abr_display}; client={self._client}')
        if self._preserve:
            self.to_screen(f'[Output] .{ext}; audio stream copied without re-encoding')
        else:
            self.to_screen(f'[Output] .{ext}; metadata tagging added no further audio re-encoding')
        info[SOURCE_METADATA_SUCCESS_KEY] = True
        return [], info


class SourceMetadataPreparePP(SourceMetadataPP):
    """Prepare actual selected-format fields before yt-dlp embeds metadata."""

    def run(self, info):
        # Snapshot the selected stream before extraction/remux changes ext or codec.
        selected = self._selected_audio(info)
        info['yad_format'] = _safe_id(selected.get('yad_source_id', selected.get('format_id')))
        if '%(yad_format' in self._downloader.params['outtmpl']['default']:
            if self._preserve and not _compatible(info):
                _reject(info, 'unsupported audio format')
            if not isinstance(info.get('title'), str) or not info['title'].strip():
                _reject(info, 'missing title')
            info['yad_title'] = info['title'].encode('utf-16-le')[:320].decode('utf-16-le', 'ignore')
            # --no-overwrites alone does not prevent postprocessors retagging an existing file.
            path = Path(self._downloader.prepare_filename(info))
            target = ('opus' if info['ext'] == 'webm' else info['ext']) if self._preserve else self._target
            final = path.with_suffix('.' + target)
            paths = {path, final, Path(str(path) + '.part'), Path(str(path) + '.ytdl'),
                     Path(str(path) + '.part.ytdl')}
            for media in (path, final):
                if self._downloader.params.get('yad_resume'):
                    paths.update(Path(str(media) + ext) for ext in ('.part', '.ytdl', '.part.ytdl'))
                for suffix in ('temp', 'orig'):
                    paths.add(media.with_suffix('.' + suffix + media.suffix))
            if self._preserve or target != 'wav':
                for ext in ('png', 'jpg', 'jpeg', 'webp', 'avif'):
                    paths.add(path.with_suffix('.' + ext))
                    paths.add(path.with_suffix('.' + ext + '.part'))
            # A retry can select another source format or title. Only reject
            # collisions, never infer success or delete files from a name.
            interrupted = self._downloader.params.get('yad_resume_position')
            residual = False
            if interrupted and info.get('playlist_index') == interrupted:
                suffix = re.compile(r'^0*' + str(interrupted) + r' - .* \[[^\]]+\] \['
                                    + re.escape(info['id']) + r'\]\.', re.DOTALL)
                try:
                    with os.scandir(path.parent) as entries:
                        residual = any(suffix.match(entry.name) for entry in entries)
                except OSError:
                    residual = True
            if residual or any(os.path.lexists(candidate) for candidate in paths):
                if self._downloader.params.get('yad_resume'):
                    self._downloader.to_stdout('__YAD_RESIDUAL__')
                    raise DownloadCancelled()
                _reject(info, 'destination already exists')
        tags, _standard, source_line, _format_id, _codec, _abr_display = self._source_details(info)
        for key, value in tags.items():
            info[f'meta_{key}'] = value
        existing_comment = (
            info.get('meta_comment')
            or info.get('comment')
            or info.get('webpage_url')
            or info.get('original_url')
        )
        info['meta_comment'] = self._merge_comment(existing_comment, source_line)
        return [], info
