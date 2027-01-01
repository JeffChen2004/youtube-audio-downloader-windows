# Downloader Repository Guidance

## Architecture boundaries

- Keep authentication, provider lifecycle, yt-dlp argument construction, download-session control, and per-item accounting in the Downloader pipeline.
- Keep tracker persistence separate from downloading. The Monitor may orchestrate tracker workers, and the Task Scheduler manager may launch the Monitor, but neither should reimplement authentication, format selection, metadata, or download logic.
- GUI and headless tracker execution must use the same Downloader pipeline. Headless execution must not load or create WinForms UI, message boxes, or interactive pickers.
- GUI downloads and manual Tracker batches use a single background runspace. It owns child processes and leases through cleanup. The UI captures input, drains batched log and status messages, and sends pause, resume or stop requests. Keep waits, process control and UI access on their respective sides.

## Development verification

- When GUI acceptance is in scope, independently use an authorized isolated environment, operate the actual GUI, and preserve evidence. Keep native GUI acceptance, automated regression, and unverified cases distinct; ask the user only for steps that cannot be completed safely with available tools and authority.
- Match verification to the scope and risk. Reuse existing evidence only when the reviewed bytes and relevant conditions are unchanged; prefer focused regression and targeted re-review for small changes.
- If a change affects a compiled component used by a source checkout, verify the binary that checkout actually runs. Stop relevant processes before rebuilding. A successful Portable build verifies its output, while Host registration, Extension loading and scheduled-task changes remain explicit operations.
- Bound intermittent or hard-to-reproduce investigations with a defined scope and stopping conditions. Use retries for specific hypotheses, and leave an issue unresolved when evidence shows only non-reproduction. Autonomous acceptance does not expand authority for Git, system settings, dependencies, real user data, or publication.

## Authentication and download contract

- Authentication is fail-closed. When the selected Cookie file, browser authentication, or Cookie Bridge export or validation fails, stop the affected job; do not retry anonymously, reuse stale credentials, or silently switch authentication modes.
- Only ordinary GUI fixed playlists using Cookie Bridge may recover once from confirmed mid-download expiry. Require confirmed tree exit, fresh export and full validation, identical selected playlist snapshot and per-item identity checks before writing. Preserve completed evidence across attempts. Never apply this to Tracker or noninteractive jobs.
- Preserve-source mode selects formats independently for every item using `774 > 141 > 251 > original-audio fallback`.
- In preserve-source mode, keep original audio: formats 774 and 251 may be remuxed from WebM to Opus, while format 141 remains AAC/M4A. Audio encoding is allowed only in the explicit re-encode mode.
- Preserve-source downloads use the authenticated `web_music` path and managed PO Token provider. Provider failure must not silently downgrade the client or source quality.
- Format provenance must come from the audio format actually selected for that item, not from a probe prediction, the first playlist item, or the first selector alternative.

## Output lifecycle and naming safety

- Download-stage naming must retain a stable source identity sufficient to avoid collisions between same-title videos and to trace an output back to its source. The current implementation uses the YouTube video ID.
- Post-download consumers that require the final path, final extension, or embedded tags must run only after the output has reached the stable post-move stage. Consumers of Downloader final metadata must run after source metadata finalization and validate the fields they require.
- Keep per-item success accounting at the final per-video stage rather than download start or format selection. While `--ignore-errors` is enabled, an `after_video` marker alone is not proof that every postprocessor succeeded; changes to this error policy must verify statistics and archive behavior.
- Filename-only or path-only operations must not rewrite the audio stream or discard embedded metadata or cover art unless the task explicitly targets media mutation.

## Metadata contract

- Preserve the embedded standard metadata semantics for title, artist, album, track number, and date when reliable source values exist.
- Preserve these custom metadata keys and their meanings:
  - `SOURCE_FORMAT_ID`
  - `SOURCE_CODEC`
  - `SOURCE_ABR`
  - `SOURCE_CLIENT`
  - `SOURCE_QUALITY`
  - `YOUTUBE_ID`
  - `SOURCE_URL`
  - `DOWNLOAD_DATE`
  - conditional `PLAYLIST_TITLE`, `PLAYLIST_INDEX`, and `PLAYLIST_ID`
- Keep provenance truthful. Do not synthesize artist, album, bitrate, format ID, client, playlist position, or source quality when yt-dlp did not provide reliable data.
- Container-specific tag encoding belongs in the metadata postprocessor. Other Downloader components and integrations should consume the semantic fields rather than duplicate container-specific mapping logic.
- Preserve embedded cover art on supported outputs without re-encoding the audio stream.

## Playlist and headless semantics

- Treat tracker persistence, yt-dlp download archives, authentication modes, and headless result and exit behavior as compatibility boundaries. Changes require an explicit compatibility or migration decision.
- Tracker configuration writes must remain atomic. Temporary, backup, hidden, or invalid support files must not prevent valid trackers from running.
- Isolate ordinary item and tracker failures so unrelated later items or trackers can continue. Fatal authentication, configuration, provider, or user-stop conditions may terminate the affected job and must not fall back to a weaker mode.
- Let yt-dlp own archive membership and duplicate protection; do not infer or rewrite archive success from filenames or output-folder contents.
- Preserve noninteractive scheduled execution and single-instance Monitor behavior.
- GUI single-video download accepts an explicit YouTube video ID in a supported URL. It strips playlist context and rejects collection or mismatched item results before download. Whole-playlist and Tracker jobs retain playlist behavior.
- Tracker mutations and backup/restore share the per-store file lease. Hold it through asynchronous yt-dlp archive writes and final timestamp persistence. See `docs/tracker-backup.md` for the write boundaries and recovery contract.

## External integration boundaries

- Downloader does not perform post-download renaming or load Music Renamer Core. Retired automatic-naming settings must not authorize work; retain old user files without rewriting or deleting them, and reject retired CLI opt-in explicitly.
- Music Renamer folder handoff is an explicit GUI action using an existing absolute directory and one persisted, user-selected launch target. The recommended mode runs exactly the selected `MusicRenamer.exe`; the compatibility mode runs the fixed GUI module with the selected checkout's dedicated `.venv` Python. Do not search for executables, invoke the Renamer `.ps1`, fall back to system Python, create a folder, infer a recent/tracker destination, or request automatic Scan, Rename, Undo, or Renamer settings saves.
- Keep the independently launched Renamer outside download Job Objects and stop/close cleanup. Block this GUI's new downloads/tracker batches while picker or Renamer ownership is active; this is not a cross-instance filesystem lock.
- The selected EXE bundle or Source checkout provides its own GUI runtime. Do not substitute a Downloader runtime or load another application's GUI dependencies during Downloader/headless startup.
- Do not treat an integration design, adapter class, settings schema, transport protocol, or failure-statistics model as existing behavior until it has been implemented and verified in this repository.

## Runtime and sensitive data

- Do not silently introduce a dependency on ambient system Python or another undeclared global runtime. New runtime requirements need an explicit bootstrap, packaging, or deployment contract.
- Coordinate managed yt-dlp invocations with the per-executable lease. When both locks are needed, acquire Tracker state before the yt-dlp lease. See `docs/yt-dlp-version-management.md` for publication, cancellation, and interrupted-operation handling.
- Do not treat the runtime availability of a particular development machine as a repository invariant.
- Never log or commit Cookie values, PO Token values, browser session material, or authentication state.
- Managed Bridge credentials are per attempt. Reserve Pending before export, hold the download lease through the last consumer and identity-checked cleanup, and require sealed recovery evidence before deferred removal. Never sweep files by name, delete standalone exports or user inputs, or record credential contents or hashes.
- Cookie Bridge management requires explicit confirmation before changing the current-user host. Treat registry lookups as routing evidence and a matched Native Messaging challenge as connection evidence. Keep the diagnostic protocol and files separate from Cookie export, and preserve download/Bridge/Monitor coordination and legacy compatibility.
- Downloaded media, runtime binaries, tracker runtime state, archives, and other generated runtime artifacts must not be accidentally committed.
