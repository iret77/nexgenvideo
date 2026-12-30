# Project storage model

How NexGenVideo stores a project, where transient data lives, and how unsaved work
survives a crash. Modeled on Final Cut Pro (self-contained library) and ACE Studio
(continuous autosave + crash-restore prompt), and Apple's file-system guidance
(Application Support vs Caches).

## Principles

1. **One self-contained container per project.** Portable project truth and history live inside the
   `.ngv` package. Copying or moving it takes the complete editable project. The sole host-bound
   exception is single-use authority for already approved generation batches; it cannot travel with
   a copied package or create project truth by itself.
2. **The projects folder holds only projects.** `~/Documents/NexGenVideo/` (user-set)
   contains `*.ngv` and nothing else. No per-project subdirectories, ever.
3. **Transient/runtime data never touches the project or the projects folder.** It goes
   to Caches (recreatable) or a Recovery store (unsaved work), keyed per project/session.

## Where each thing lives

| Data | Location |
|------|----------|
| A project (timeline, media, chat, thumbnail, generation-log, **and** the engine data root: bible, treatment, storyboard, shotlist, frames, renders, import, `project.yaml`, `gates.yaml`, + active pack dirs) | inside the `.ngv` package |
| Registry of known projects (`project-registry.json`), app-global config | `~/Library/Application Support/NexGenVideo/` |
| Installed format-pack versions | `~/Library/Application Support/NexGenVideo/Plugins/<id>/<version>.ngvpack` |
| Single-use authority for approved generation batches, retained exact inputs, spend/provider receipts and completed output bytes | `~/Library/Application Support/NexGenVideo/ApprovedGenerationExecutions/<hostId>/<projectId>/<batchId>/` |
| Addresses of delivered generation results that are not saved in the project yet, readable only by the user and removed once the result is saved or deleted | `~/Library/Application Support/NexGenVideo/PendingGenerationDownloads/<projectId>/` |
| Render scratch, decode caches, preview proxies, in-flight generation staging, thumbnails/waveforms | `~/Library/Caches/NexGenVideo/…` and `NSTemporaryDirectory()` |
| Live working copy of the open project (unsaved work) | Recovery store: `~/Library/Application Support/NexGenVideo/Recovery/<projectId>/` |

The engine data root is the directory named **`pipeline`**.

## Working-copy lifecycle (crash recovery)

The engine and editor never write into the `.ngv` package during editing. Instead:

1. **Open** — the package's `pipeline/` is materialized into the Recovery working copy
   `Recovery/<projectId>/`. The editor's `workingRoot` points here.
2. **Edit** — the engine + agent tools read/write only the working copy. The package in
   the projects folder is untouched, so it can never be left half-written.
3. **Autosave** — the working copy is the live journal; a lightweight marker records that
   it is dirty relative to the last package save.
4. **Save (⌘S)** — the durable working state is synced atomically into the `.ngv` package.
   On clean save the dirty marker is cleared.
5. **Clean quit** — after a successful save the working copy/marker is cleared.
6. **Crash** — no clean save ran, so the working copy + dirty marker survive. On next
   launch NexGenVideo finds a working copy newer than its package and offers to restore
   the unsaved work (ACE Studio model).

Timeline, media list and editor state are written to the working copy together, and choosing a song
adds the song folder to the same step. The change is staged in the copy, decided by one rename and
then applied; a crash before the rename leaves the previous state, a crash after it is completed on
the next access. A change that fails while the app runs is taken back completely; until that succeeds,
nothing else is written. Staged changes never enter the package. When an interrupted change is damaged
and neither state can be proven complete, the whole working copy moves to the Trash as a project of its
own, and the saved project opens again.

Choosing a song is one undoable step. The song file it retires stays in the working copy, outside the
media list and the saved package, while undo can bring its clip back. Save As takes it along into the new working copy.

## Project identity

`<projectId>` above is a UUID stored INSIDE the package (`ngv.json`), not a hash of the
file path. It is minted when the project is created and travels with the package, so:

- moving or renaming the `.ngv` keeps the same working copy;
- a brand-new project — even one saved where a deleted project once lived — gets a fresh
  id, so it can never inherit the old project's pipeline;
- Save As / duplicate mints a new id for the copy (a distinct project).

A package without an id gets one on first open.

A new project saved over an existing one moves the existing project to the Trash before anything is
written, and puts it back when creating the new one fails. An open project, or one on a volume without
a Trash, is not replaced.

## Approved generation execution lifetime

Approval of an immutable generation manifest creates host-owned execution authority before any item
can enter submission. The authority is keyed by stable host identity, project UUID and batch UUID. It
retains the exact compiled packages and input bytes, the single-use execution journal, append-only
spend events, provider request receipts and verified completed output bytes. The project package and
Recovery copy keep a portable history projection, but neither can mint or restore authority.

The host record is authoritative when an older saved package or a replaced Recovery copy contains an
earlier projection. A relaunch can join or resume the same queued/submitted provider job without a new
approval. Unknown or missing provider evidence blocks resubmission. Completed bytes are hydrated back
into the working copy only after their receipt and digest match.

Save As mints a new project UUID, so the copy can inspect inherited history but cannot execute the
source project's approval. A different Mac likewise has no authority. Explicitly canceling queued
items consumes their authority; discarding editing changes never erases already incurred spend or
turns a submitted item back into a fresh request.

## Idle cleanup (launch)

A crash leaves a working copy behind (step 6 above); one that's never reopened would sit
forever. On launch NexGenVideo retires Recovery working copies untouched — no read *or*
write — for more than 14 days, sparing any project that is open or in Recents. It never
inspects a source path, so a file the user merely moved is never mistaken for deleted.

## Production contract on open

`ngv.json` declares what governs a production: a format-pack binding or the host's own production
contract (`productionContract`). A project that holds production data but declares neither is refused
at open and stays unchanged: nothing is converted, no working copy is created and no file is written.
A project without production data needs no declaration and opens as a plain editing project.

## Format-pack binding and schema

`ngv.json` pins `activePlugin`, `activePluginVersion`, and
`activePluginProjectSchema`. Updating the global pack library does not change an
existing project. Old and new pack versions remain installed in parallel, and open/save
fail closed unless the exact project binding is live.

A project that names a pack without its version and schema is refused. So is one whose media list or
planning files come from a newer NexGenVideo.

A cross-schema pack upgrade requires an explicit user action and a migration declared in
both bundle metadata and the loaded pack runtime; a version-only upgrade on the same
schema updates only the binding. The host copies the complete Recovery working copy to a
transaction directory, runs the pack migration, writes the new binding, validates the
host-owned project files, and atomically replaces the working copy only when every step
succeeds. The source `.ngv` is the rollback source and stays byte-for-byte untouched
until Save. Upgrade intent remains durable until Save; a crash resumes the target
Recovery copy, while closing without saving cancels the upgrade. The upgrade is refused when the
Recovery copy changed after the transaction copied it.

Cancelling an interrupted upgrade returns a version-only upgrade's Recovery copy, with its unsaved
work, to the previous version. Work that can't continue on the saved project, because it was converted
or its format settings are damaged, moves to the Trash before the Recovery copy is removed: as a project
with its own identity, or, with damaged settings, as a copy that keeps the files. A Recovery copy that
changed meanwhile stays. The saved project stays unchanged.

When the pinned version is damaged, NexGenVideo offers to reinstall exactly that version. When it
can't run in this NexGenVideo, it offers an upgrade only from a pack that declares one for the project;
otherwise the project stays closed and opens in the NexGenVideo version it was last saved with.
