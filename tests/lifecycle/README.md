# Offline metadata, archive and accounting contracts

For the source naming matrix, run from the checkout with an explicit Python
interpreter containing mutagen, ffprobe on PATH and a fresh external directory.
Pass the exact expected executable version separately from the historical pin.

```powershell
& $TestPython -B tests/lifecycle/check_source_names.py $Exe $ExpectedVersion $EvidenceRoot
& ./tests/lifecycle/SourceNames.Tests.ps1 -EvidenceRoot $EvidenceRoot
```

Uses loopback silence and generated art. Checks selected IDs, final names,
audio packet hashes, tags, covers, explicit conversions, refusal of video
and Vorbis WebM, existing files, archive skips and injected writer failure.
The PowerShell replay settles the resulting events with production Accounting.

Set `$env:YAD_REVIEW='1'` for a separate run in a fresh directory to exercise
mixed candidates, partial failures, file collisions, unsafe IDs and Unicode.
Clear the variable before running the original matrix. The ID is the selector
ID exposed by yt-dlp, which can already have normalized punctuation. Stream-copy
hashes compare encoded payloads, not container bytes or decoded sample counts.

The runner uses the bundled `tools/yt-dlp.exe` and `tools/ffmpeg.exe`, an explicit
test Python interpreter with mutagen, and PowerShell. No Downloader-managed Core
runtime is required. Tests create tiny synthetic Opus/M4A/WebM tones and cover
art, serve only 127.0.0.1, and remove their own disposable fixture directory.
No YouTube, authentication, real music, Core adapter, Rename or Undo is used.
Set APPDATA/LOCALAPPDATA/TEMP/TMP to isolated test directories before running.

```powershell
$env:PYTHONDONTWRITEBYTECODE = '1'
& $TestPython -B -m unittest discover -s tests/lifecycle -p test_lifecycle.py -v
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/lifecycle/Accounting.Tests.ps1
```

The executable baseline is **2026.10.26**, explicitly pinned in the test runner.
Stage 1 compared the original HEAD and lean lifecycle matrices on that same
already-installed executable before updating the old 2026.08.19 test pin; both
passed. No runtime binary was installed, updated or replaced. A version
change fails before the matrix; review the observed lifecycle before changing
the test pin. This is not a production restriction or a runtime updater.

Retained coverage:

- SourceMetadata stale marker removal, writer failure, invalid media and tags.
- Final metadata/cover admission, Opus/M4A decoded-audio integrity and WebM remux.
- The private finalization flag is absent from embedded tags and clean info JSON.
- Registration order alone does not establish metadata finalization.
- PP errors versus raw exceptions, ignore-errors versus abort-on-error, and later
  playlist item isolation through the real executable.
- yt-dlp owns archive writes; the observer only reads them.
- Actual Downloader accounting functions and Complete-DownloadSession consume
  fixture logs. Nonzero child exit fails the tracker/job even if after_video ran.

The original ERROR → after_video regression is covered in Accounting.Tests.ps1.
Success requires a matching start, SourceMetadata finalization and after_video.
Late unassigned errors can leave multiple items unknown. Explicit output failure
wins over completion. Archive membership is never inferred from these counts.

Automatic-rename domain/path projection cases were removed with the retired
feature. The downstream fixture is now a read-only metadata consumer, not a
production hook. It never renames or moves a file. Use LeanStage1.Tests.ps1 and
B2.Tests.ps1 for the independent download controller and GUI handoff regressions.
