# Maintainer release keys

This directory is the allowlist of OpenPGP keys that may sign a release tag and its `SHA256SUMS.asc`, and of the post-quantum keys that will sign `SHA256SUMS.<handle>.slh`, for every project that consumes this repository.
The tables of these keys, the signature thresholds and the co-signer policy are in [KEYS.md](../KEYS.md).

## Format

Each file is named `<handle>.asc`, where `<handle>` is the maintainer's GitHub login and matches `^[A-Za-z0-9-]+$`.
Its content is the output of `gpg --armor --export --export-options export-minimal <PRIMARY_FPR>`: the key as it was generated on the maintainer's YubiKey, the primary key and its subkeys.
A spare YubiKey holds a key of its own, which is appended to the same file by listing both primary fingerprints in that command.
Signatures are matched on the primary key fingerprint, and a primary fingerprint may appear in only one file.

## Post-quantum keys

A holder's post-quantum key is two files beside their `<handle>.asc`, with the same `<handle>`:

- `<handle>.pq.pem` is the SLH-DSA-SHA2-128s public key as a SubjectPublicKeyInfo PEM, exported once from Google Cloud KMS.
  It is four lines: `-----BEGIN PUBLIC KEY-----`, one line of 64 base64 characters, one line of 3 base64 characters and `=`, `-----END PUBLIC KEY-----`.
  Its decoded body, the DER, is exactly 50 bytes: the 18-byte prefix `30 30 30 0b 06 09 60 86 48 01 65 03 04 03 14 03 21 00`, which is SEQUENCE { SEQUENCE { OID 2.16.840.1.101.3.4.3.20, id-slh-dsa-sha2-128s }, BIT STRING of 33 bytes with 0 unused bits }, followed by the 32-byte public key.
- `<handle>.pq.pem.asc` is an armored detached OpenPGP signature over the exact bytes of `<handle>.pq.pem`, made by a key in the holder's `<handle>.asc`: `gpg --armor --detach-sign --local-user <PRIMARY_FPR>! --output <handle>.pq.pem.asc <handle>.pq.pem`.
  It binds the post-quantum key to the holder, in place of the `https://github.com/<handle>.gpg` cross-check, which has no post-quantum equivalent.

The key id in [KEYS.md](../KEYS.md) is the lowercase hex SHA-256 of the DER: `awk 'NR == 2 || NR == 3' <handle>.pq.pem | base64 -d | shasum -a 256` (`sha256sum` on Linux).
[Cloud KMS signing setup](../docs/kms-setup.md) covers producing the two files, whose steps `kms-setup.sh` at the root of this repository runs; by hand, export the public key with `gcloud kms keys versions get-public-key` and sign it with the command above.

`release.sh` accepts a `.pq.pem` only when the file is exactly that one PEM block, the DER is 50 bytes and its hex starts with `3030300b0609608648016503040314032100`; anything else is refused as not an SLH-DSA-SHA2-128s public key.
It then verifies `<handle>.pq.pem.asc` over `<handle>.pq.pem` in the keyring that holds every `<handle>.asc` of this directory, and requires the signer to be a key in the same holder's `<handle>.asc`.
It refuses the whole allowlist, with exit 1, on any of these:

- `keys/<handle>.pq.pem: not an SLH-DSA-SHA2-128s public key`
- `keys/<handle>.pq.pem: no OpenPGP key keys/<handle>.asc for this handle`
- `keys/<handle>.pq.pem: binding signature <handle>.pq.pem.asc missing`
- `keys/<handle>.pq.pem: binding signature does not verify`
- `keys/<handle>.pq.pem: binding signature is not by <handle>` (signed by another holder's key)
- `keys/<handle>.pq.pem: duplicate post-quantum key for <other handle>` (the same key id under two handles)
- `keys/<handle>.pq.pem.asc: binding signature without its public key`
- any other name in this directory, as today: a file must be `<handle>.asc`, `<handle>.pq.pem` or `<handle>.pq.pem.asc`

A directory with no post-quantum file loads as before.
A release check prints `post-quantum allowlist: N key(s), M required` and one `post-quantum key: @<handle> <key id>` line per key; compare the key id with the row in [KEYS.md](../KEYS.md).

## Readers

- `release.sh` and each consumer's release workflow read this directory, the OpenPGP and the post-quantum files, at the commit of this repository that the consumer's `main` records for its submodule, never from the tagged tree or the checked-out submodule, so a release cannot vouch for its own signer.
- Operators read it at that same commit too, by cloning the consumer's `main` with its submodule, verify `SHA256SUMS.asc` against it, and compare the fingerprints with the table in [KEYS.md](../KEYS.md).
- Every reader uses the files at that commit, so once a consumer's `main` moves its pointer past a change here, a signature by a key that has since expired, been revoked or been removed stops verifying there, older releases included.

## Rules

- When an expiry date changes or a spare YubiKey's key is added, re-export the keys and update the file in place.
- Extend a key before it expires, even a spare's that is rarely used, or the releases it signed stop verifying.
- When a key is revoked, delete it from the file, or delete the file when no other key remains, and mark its row in [KEYS.md](../KEYS.md) as revoked.
- Never add a placeholder for a new maintainer; add the file only once the real key exists.
- Never edit a `.pq.pem` in place: a changed byte breaks its binding signature; replace both files together.
- When a post-quantum key is rotated or revoked, disable its key version in Cloud KMS, delete both `<handle>.pq.pem` and `<handle>.pq.pem.asc`, and mark its row in [KEYS.md](../KEYS.md) as revoked, all in one pull request.

Provisioning a key on a YubiKey is covered in [YubiKey signing setup](../docs/yubikey-setup.md), whose steps `yubikey-setup.sh` at the root of this repository runs, and a post-quantum key in Cloud KMS in [Cloud KMS signing setup](../docs/kms-setup.md), whose steps `kms-setup.sh` runs.
