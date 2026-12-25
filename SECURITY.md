# Security notes

KAY Drop moves files directly between devices on your local network. Nothing is sent to the internet.

## How it protects you
- Transfers use TLS. Each device has its own self-signed certificate; senders only talk to a receiver whose
  certificate fingerprint matches the one that device announced.
- Only local-network addresses are served (10.x, 172.16-31.x, 192.168.x, 169.254.x, 100.64-127.x). Public IPs are refused.
- Every incoming offer needs your approval, unless the sender is a favorite (Quick Save for Favorites) or you turned on Quick Save for everyone.
- Favorites are verified by calling the sender back and checking its certificate, so copying a fingerprint is not enough.
- Optional PIN (6-8 digits, stored salted + hashed). Wrong PINs lock the sender out for longer and longer.
- Offers are rate limited, request bodies are capped, a file can never exceed the size that was approved, and
  received file names are sanitised (no path traversal, no hidden direction characters, no reserved Windows names).
- Android backups of app data are disabled so the device's private key is not copied off the phone.

## Integrity of files
- Every 8 MiB block is checked against its SHA-256 before it is written. Damaged blocks are rejected and resent.
- After the last block the receiver re-reads the stored file, checks length and SHA-256 and only then renames it from `.kdpart` to its final name. A file with its final name is therefore always complete and verified.
- Updates are downloaded over HTTPS and refused unless they match the checksum published in the release (`SHA256SUMS.txt`). Android additionally refuses APKs signed with a different key.

## Known limits
- Discovery packets are not authenticated. Another device on your Wi-Fi can pretend to be "Alice's phone" by name.
  Check the name in the approval dialog and use the PIN on shared Wi-Fi.
- On first contact with a device found by the subnet scan, its certificate is trusted as seen (trust on first use).
- Anything you accept is saved as-is. Do not open program files from people you do not know.
- Release builds from GitHub Actions are signed with a throw-away debug key and Windows builds are unsigned.

## Reporting a vulnerability
Please open a private security advisory on the GitHub repository (Security tab > Report a vulnerability).
