# Shared native. Setup v3 pilot

This branch checks the real product package against SDK commit
6ea46237316e0280f25d5ad70cd5cfb167760852. It does not modify production or
Preview publication, the in-app updater, app identity, recipe, or Windows defaults.
The candidate Setup executable stays in a disposable runner scratch directory.
Only actual HWND screenshots and a JSON receipt are uploaded as an Actions artifact.

Expected branch is pilot/setup-v3; the read-only workflow runs only on its explicit
push (or a dispatch after GitHub knows the workflow). It builds the normal app in
release mode for the existing SDK Preview installer, with the original companion
registration, licenses and retained configuration. A virtual GitHub-hosted desktop
is required. The script refuses when a stable Inno or Preview ARP record, running app,
known published path or existing component Catalog binding is present. It does not
attempt the other installer's removal. This is a runner guard, not a feature of the EXE.

The fixture proves these independently:

- Cancellation before install writes no app files, ARP or Catalog state.
- Real GUI install registers its exact binary, native Preview ARP, Catalog and valid
  Start menu link. Opening after setup is unchecked and the real app does not open.
- Quiet repair at the same version respects profile/file data, followed by an installed
  app operation. For Clip, this is its functional sample/history panel. For Flow, it
  exercises the actual transfer engine through Bridge, including byte equality.
- Quiet removal removes the owned package and shortcuts, preserving kept data.
  The existing recipe has no Catalog unregistration command; the receipt reports a
  lingering marker if present. Catalog ignores a marker whose binary no longer exists.
- It then seeds the official older SDK Preview at its known identity, checking exact
  GitHub-published SHA-256, never launching an older Inno installer. The interactive actual
  upgrade must show the expected version transition and retain profile/files after removal.

Prior public artifact: https://github.com/native-rs/clip/releases/expanded_assets/v0.9.4
Prior SHA-256: 6671e41bc7a2a25f42d2528c834b55be59412810c3d9c68db1f7e0cbe33a4457
Current app is built from the given branch/commit. The receipt gives exact hashes of
the new installer, the SDK program, app binary and manifest. Successful CRC/packaging or
an image is not a recorded successful Windows run by itself.

## Not a stable Inno migration

Stable and SDK Preview are different install/ARP identities, but share the app's local
user data and one component binding. Two executable install paths do not isolate
Clip clipboard history / Win+V preference or Flow queue. A second same-id registration
can repoint Hub's catalog and the two installers can undo the wrong links/settings.
Never run this pilot alongside an existing install or relabel its EXE as a stable release.

The Inno version uses Buffer.Clipboard_is1 and a BUFFERUPDATE/BUFFERPID wait/restart
handshake. The Preview feature delegates its updates to Hub. The app enables Win+V
when no keep-system-win-v marker exists, so View/Launch and setter policy need an
explicit stable-release check before replacing the old Inno-compatible package. This
pilot does not write a preference on installation. Its test seeds a pre-existing
keep-system-win-v marker in a private profile to verify that repair/upgrade preserves it.

Before offering a stable transition, design an explicit user-approved uninstall/migration
for the exact discovered Inno identity and its real install location. Verify no active
Clip use or Flow transfer, preserve and verify the actual app data, establish route and
shortcut ownership, and prove how rollback and uninstall are handled in both channels.
Keep installed stable packages on their current updater until that path and Hub handling
are tested; the pilot does not remove, add or reinterpret Inno updater flags.
