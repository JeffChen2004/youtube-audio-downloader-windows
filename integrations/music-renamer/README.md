# Music Renamer folder handoff

Downloader downloads and preserves metadata/cover art; Music Renamer previews
and safely renames batches after explicit user confirmation. The old Phase 1-4
Core adapter, runtime bootstrap, automatic post-download hook, settings and GUI
tab have been removed. B1/B2 folder handoff remains.

## Retired automatic-naming compatibility

`data/music-renamer.json` is not loaded, even if enabled or malformed. It and
`tools/music-renamer-runtime/` remain ignored and are never deleted or rewritten
by this version. Neither resource is needed for downloading or headless tracking.
The retired `-EnableMusicRenamer` and `-MusicRenamerConfigPath` options are kept
only to reject explicit use before startup with an explanatory message and exit 2.
Headless retains inert `rename_requested=false`, `rename_results=[]`, and
`requires_attention=false` fields. Download success still depends on ordinary
item/process/auth/provider/stop accounting, never a rename outcome.

## Manual batch organization handoff (B2)

The Download tab also provides **使用 Music Renamer 整理目前資料夾** near the
folder-opening controls. Automatic post-download naming has been removed. This entry only opens the
independent Renamer GUI; it does not rename files or change download accounting.

The first click asks you to select a trusted Music Renamer **PowerShell** launcher
(`啟動 Music Renamer.ps1`, B1 or later). Selecting a script authorizes executing
it; the file name alone does not establish trust. The selection is remembered
only for this Downloader session, never in `data/music-renamer.json`. Cancelling
the picker does not start a process or save anything. No Core manifest lookup,
automatic script search, shared installer, or GUI runtime installation is used.

The handoff captures the exact current output-folder text. It requires an
existing absolute directory: no creation, default `downloads` fallback, tracker
path inference, or assumption that this is the last job's destination. The
Renamer GUI selects this folder only. You still scan/preview and confirm the
batch yourself; Downloader does not request Scan, Rename, Undo, or settings saves.

The selected checkout's B1 launcher owns GUI Python discovery: its own `.venv`
first, then its documented Python fallback. Downloader's Core-only managed
runtime is not a GUI runtime. Windows PowerShell 5.1 is launched explicitly with
a fixed encoded bootstrap and child-only environment values; paths are not shell
code, and no Batch bridge is involved. Effective Execution Policy still applies;
this helper does not override it or change machine/user policy. A blocked script,
missing GUI runtime, or other launch error is reported in the GUI handoff status
and `[Renamer GUI]` log, separately from download/rename result events. Process
creation is an opening request, not proof that the GUI is ready. Exit code zero
does not prove that files were renamed.

Handoff is available only when idle, without an active download process or a
tracker batch/queue. The picker and owned Renamer process block new downloads
and tracker batches in this GUI, including direct handler admission. After exit
and diagnostic collection, these controls become available again. GUI polling
does not block on the Renamer lifetime. Closing Downloader stops its polling,
but does not kill Renamer or put it in the download kill-on-close Job Object.
This coordination does not lock folders against separate scheduled workers,
other Downloader/Renamer instances, or external tools. If the selected launcher
is moved, restart this session to choose its new location.

Focused verification uses empty folders, fake launchers, isolated application
data, and (optionally) the separate Renamer checkout's committed B1 test probe:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File tests/music-renamer/B2.Tests.ps1 `
  -EvidenceRoot D:\isolated-tests\b2-new-run `
  -RenamerRoot D:\path\to\music-renamer
```

`EvidenceRoot` must be a new directory. This test command's policy bypass is
process-local; the production helper has no policy override. Reports distinguish
PowerShell transport, actual Python validation, and native Qt GUI folder
selection. No media or real download is required.

## Lean download regression

Run `tests/music-renamer/LeanStage1.Tests.ps1 -EvidenceRoot <new-absolute-directory>`
from Windows PowerShell 5.1 (a process-local policy bypass may be needed).
It uses a generated fake executable, actual native download process control,
isolated app data and a relocated checkout without any Core runtime. It covers
retired options/settings, metadata/cover arguments, headless compatibility,
and Pause/Resume/Stop. Lifecycle tests use generated tones and local HTTP only;
see `tests/lifecycle/README.md` for the retained accounting/media contract.
