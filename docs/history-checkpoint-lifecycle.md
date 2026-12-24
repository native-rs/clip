# Experimental clipboard journal: release gate

**Candidate only, not a released storage format.** No installer manifest, SDK or Hub has been changed in this branch.

## Why

Both published Clip 0.9.9 and 0.9.12 rewrite the complete DPAPI-encrypted `BUFFER01` snapshot after a captured item. In the fixed synthetic Windows Server 2025 x64 workload, six PNG+DIB clipboard images occupied 61.15 MiB in history. A burst of ten short text copies left another 122.3 MiB of logical write traffic after the producer stopped; the working set peaked around 298 MiB. True settled hidden periods wrote zero bytes. Process counters measure logical transfers, not physical disk write throughput or Task Manager private active working set. [Raw baseline run](https://github.com/native-rs/clip/actions/runs/51569425334).

The candidate writes authenticated, DPAPI-encrypted journal frames referencing immutable payload IDs. Metadata changes and small new items do not rewrite older pictures. The latest pending snapshot replaces the previous pending snapshot without adding a debounce delay. An append must flush before reporting success. The bounded journal is periodically checkpointed. Corrupt complete frames, unexpected baseline change and failed repairs preserve files and fail closed. Partial tails can be recovered to the preceding authenticated generation. Clean exit persists all acknowledged and latest pending history in legacy `BUFFER01` via a checkpoint marker plus atomic rename. Startup after a hard crash with a newer reader replays the journal. **Older readers cannot replay the new journal.**

## Installer lifecycle is a release blocker

The installed Clip 0.9.12 supports `--exit`, but ordinary panel WM_CLOSE hides the resident. In SDK revision `fc69e9a6fe23a2d7a948acb10bf26d4eac58a2ea` the default setup `close_programs` waits four seconds after WM_CLOSE then calls `TerminateProcess` when not patient. Clip's released manifest has no `patient` setting. A forced close happens before our legacy checkpoint; a previous executable would see the older baseline. Do not publish a WAL-enabled installer until the cooperative protocol is implemented and tested in each supported installer lane.

Proposed explicit protocol, scoped to native.clip only:

1. Determine the already-installed owned Buffer.exe, ARP identity, path and exact supported installer family; reject wrong path, unexpected target and ambiguous running instances.
2. For authenticated existing legacy Clip versions that support `--exit`, invoke that command on the owned executable and wait for its original PID to exit. If a version cannot cooperate, refuse until the user closes it voluntarily; never force termination to make a storage test pass.
3. For new Clip declaring checkpoint-v1, run `--native-prepare-exit` on the owned executable. This sends a synchronous prepare request to the same executable's resident controller, not an ordinary panel WM_CLOSE. Exit code 0 means no resident or acknowledged checkpoint and requested quit. Exit code 3 means the resident refused a storage finalizer; 4 means busy, unavailable or mismatched controller. The installer must still wait on the exact resident PID. A timeout/refusal means no binary replacement, not a retry by kill.
4. Install the new manifest with `patient:true`; scope the cooperative close to Clip, retain existing default behavior for unrelated components. For the ordinary Inno path (including updates not launched via the in-app updater) explicitly check the owned resident and use the same cooperative wait, rather than relying on Restart Manager to force-close it. Do not broaden manifest-supplied arbitrary command execution.
5. A rollback to a new-reader build retains WAL support; rollback/downgrade to a legacy reader requires a completed compatibility checkpoint. The supported manual downgrade route is explicit cooperative Exit, then run the older installer. Older released installers cannot be retroactively taught the new protocol. A hard-killed downgrade is not claimed safe.

Release proof still required: actual installed .9.12→candidate, ordinary and native families, real consent-on/off and exact picture SHA; locked finalizer denies setup and retains original installation and full journal; unlock and retry succeeds; cooperative candidate→old .9.12 reader sees latest distinct records and original PNG; crash replay, truncated tail vs corrupted complete frame; existing rollback/locked-file gates, both native Windows 11 scales and x64 production qualification. Keep SDK/Hub release work independent until coordination.
