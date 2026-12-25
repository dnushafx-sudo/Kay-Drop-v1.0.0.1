# Verification checklist (KAY Drop 1.1)

Run these on two real devices (Windows PC + Android phone) on the same Wi-Fi. Install builds from the same release.

## 0. Setup
- Windows: open PowerShell where you start the app and set `$env:KAYDROP_TEST = ''` (clear) before normal tests.
- Make test files: `fsutil file createnew C:\temp\big20.bin 21474836480` (20 GB), `fsutil file createnew C:\temp\big2.bin 2147483648` (2 GB), a folder with ~2000 small files, and one 0-byte file.
- Note the SHA-256 of each source: `Get-FileHash C:\temp\big20.bin -Algorithm SHA256` (Android: any hash app).

## 1. Large files (no crash, bounded memory)
1. Send `big20.bin` PC -> phone with **Browse storage** on the phone (or phone -> PC). Check the phone has 25 GB free.
2. While it runs: Task Manager (Windows) memory of kay_drop.exe must stay roughly flat (tens of MB), not grow with the file.
3. Lock the phone screen for 2 minutes mid-transfer. The notification "KAY Drop" must stay, and the transfer must continue.
4. When it finishes: the receiver shows "Verifying the file..." for a while (it re-reads the stored file), then Done.
5. Compare SHA-256 of source and received file: they must be identical. Folder `KAY Drop` must contain NO `.kdpart` file.

## 2. Intentional corruption (must be caught)
Windows sender, set before starting the app: `$env:KAYDROP_TEST = 'corrupt_block:3'` (damages block 4 once in transit).
- Expected: transfer succeeds; the receiver rejected block 4 (checksum), the sender resent it. Final hash identical.

`$env:KAYDROP_TEST = 'corrupt_always:3'`
- Expected: after 3 damaged attempts the transfer FAILS with "Checksum mismatch: Block 4 kept arriving damaged". No final file exists, only (resumable) partial data.

Windows receiver, `$env:KAYDROP_TEST = 'tamper_part'` (damages the stored file right before verification)
- Expected: sender shows FAILED "Checksum mismatch" (NOT "Finished"); receiver deletes the partial file; no file with the final name exists.

## 3. Disconnects, retry, resume
1. Start a 2 GB transfer. Turn Wi-Fi off on the phone for 20 s, then on. Expected: the tile shows "Connection lost. Retrying in ..." and continues by itself.
2. `$env:KAYDROP_TEST = 'drop_block:5'` on the sender: one simulated connection drop; expected: automatic retry, success.
3. Force-close the RECEIVER app at ~50 %. Reopen it. On the sender: the tile retries, you approve again on the receiver, and the transfer RESUMES (progress starts near 50 %, not 0). The sender shows "Checking the part that was already sent...".
4. Force-close the SENDER at ~50 %, reopen, History > the failed entry > Retry. Expected: resumes.
5. Edit the source file between attempts: the transfer must restart from 0 (or fail with "File changed while sending"), never produce a mixed file.

## 4. Failure reasons (History shows the exact reason)
- Disk full: send a big file to a small/full volume (e.g. a 1 GB VHD) -> "Not enough storage".
- Permission: make the save folder read-only -> "Permission denied".
- Decline the transfer -> "Declined". Ignore the dialog for 60 s -> "Declined" (timeout).
- Pull the network cable/Wi-Fi for > 5 minutes -> "Connection lost ... gave up after 12 tries".
- Wrong PIN -> asks again; 5 wrong PINs -> "Too many attempts".

## 5. Queue and controls
- Send 5 files/folders quickly: at most "Transfers at once" (Settings) run; the rest show "Queued".
- Pause, wait 30 s, Resume: speed returns, transfer completes. Cancel: receiver partial data is deleted.
- Speed/ETA: the speed number changes smoothly (8 s moving average); ETA roughly matches reality.

## 6. History
- Filters (Completed / Failed / Sent / Received) combine as expected.
- Clear failed / older than 30 days / all work; received files are never deleted.
- Tap a failed outgoing entry > Retry sends the same files again.

## 7. Updates (needs two published releases, e.g. v1.1.0+2 and v1.1.0+3)
- Install the older release. Settings > Check for updates shows the newer one.
- Android: download shows progress, checksum verified, system installer opens, update installs OVER the old app (history, paired devices, settings still there). If Android says "App not installed / conflicts": the two APKs were signed with different keys (see RELEASING.md).
- Windows installer build: update runs silently, app restarts, data kept. Windows portable build: app closes, files are replaced, app restarts, data kept.
- Tamper test: edit SHA256SUMS.txt on a draft release so a hash is wrong: the app must show "Checksum mismatch ... Nothing was installed".

## 8. Data migration
- Install the old 1.0.x build, make a few transfers, then install 1.1.x over it: the History list is still there (it was migrated from schema 1; a backup `history_v1_backup.json` is kept in the app data folder).
