# Post-quantum signing

This page records the design of the second, post-quantum signature per holder, this repository's part of the RFC in Telcoin-Association/telcoin-network Discussion #1947.
The design is tracked here as issue #6.
The status as of 2026-12-19 is the first pull request, with key formats, loader, thresholds at 0, this document, `docs/kms-setup.md`, and `kms-setup.sh`; the second pull request is pending.
See [Cloud KMS signing setup](kms-setup.md), [`KEYS.md`](../KEYS.md), and [`keys/README.md`](../keys/README.md).

## Why dual signing

The issue summary keeps the YubiKey OpenPGP signature on the tag and on `SHA256SUMS.asc`.
It adds a second signature per holder from an SLH-DSA-SHA2-128s key held in Google Cloud KMS, as a raw file `SHA256SUMS.<handle>.slh` that OpenSSL 3.5 verifies.
Each signature set counts distinct holders against its own threshold.
The post-quantum threshold starts at 0, so the key files can land before any release needs them.
This repository has no Discussions, so the design thread lives in Telcoin-Association/telcoin-network Discussion #1947.
The consumer changes in tn-node-deployment, tn-p2p-allow-sync, and telcoin-network are out of scope here and follow once this repository ships.

## Key files

The file formats are decisions D1 to D4.
### Public key
- D1 makes `keys/<handle>.pq.pem` hold the SLH-DSA-SHA2-128s public key as SubjectPublicKeyInfo PEM (`-----BEGIN PUBLIC KEY-----`).
- `keys/<handle>.pq.pem.asc` is an armored detached OpenPGP signature over the exact bytes of `keys/<handle>.pq.pem`, made by the holder's allowlisted key (`keys/<handle>.asc`).
- `<handle>` is the GitHub login, `[A-Za-z0-9-]+`, the same rule as the OpenPGP files.
- The binding signature replaces the `https://github.com/<handle>.gpg` cross-check, which has no post-quantum equivalent.
### Key id
- D2 defines the key id as the lowercase hex SHA-256 of the DER SubjectPublicKeyInfo, which is the base64-decoded PEM body.
- No OpenSSL 3.5 is needed to compute it: `awk 'NR == 2 || NR == 3' keys/<handle>.pq.pem | base64 -d | shasum -a 256` (`sha256sum` on Linux).
- The example key from the structural check run has key id `6d527348cc1607a02f8dbf59d2430141a852ed9428a6561f845ed529221487ea`.
### Structural check
- D3 verifies the structure without OpenSSL 3.5, and the check was verified on OpenSSL 3.5.9 with `openssl genpkey -algorithm SLH-DSA-SHA2-128s` followed by `openssl pkey -pubout`.
- The DER is exactly 50 bytes and starts with the 18-byte prefix `30 30 30 0b 06 09 60 86 48 01 65 03 04 03 14 03 21 00`, followed by the 32-byte public key.
- The prefix is SEQUENCE(48) { SEQUENCE(11) { OID 2.16.840.1.101.3.4.3.20 (id-slh-dsa-sha2-128s) }, BIT STRING(33, 0 unused bits) }.
- The PEM is four lines: the header, one 64-character base64 line, one 4-character base64 line ending in `=`, and the footer.
- The loader accepts a `.pq.pem` only when the file has exactly one PEM block with that header and footer and nothing else, the decoded body is 50 bytes, and its hex starts with `3030300b0609608648016503040314032100`.
- Anything else is refused as not an SLH-DSA-SHA2-128s public key.
- The example key from that run has its private key discarded:

```
-----BEGIN PUBLIC KEY-----
MDAwCwYJYIZIAWUDBAMUAyEADSnzX0foFYdZe9OpjdNP3Q4P7ZoAOPjTOIqUi/lo
Tzo=
-----END PUBLIC KEY-----
```

### Binding signature
- D4 has `release.sh` verify `keys/<handle>.pq.pem.asc` over `keys/<handle>.pq.pem` in the allowlist keyring, which holds every `keys/<handle>.asc`, and requires the signer to map to the same handle.
- A signature by another holder's key, a bad one, or a missing one is refused.
- By hand, `gpg --verify keys/<handle>.pq.pem.asc keys/<handle>.pq.pem` works after importing `keys/<handle>.asc`.

## What release.sh checks

- `allowlist_name` accepts `<handle>.asc`, `<handle>.pq.pem` and `<handle>.pq.pem.asc`, and refuses every other name as today.
- `load_pq_allowlist` runs the D3 check, requires `keys/<handle>.asc` for the handle, verifies the binding, computes the key id, refuses a key id that two handles share, and records handle, key id and PEM path.
- The refusal messages are below, all exit 1, with `$where` the keys directory and `$name` the file:

```
$where/$name: not an SLH-DSA-SHA2-128s public key
$where/$name: no OpenPGP key $where/$handle.asc for this handle
$where/$name: binding signature $name.asc missing
$where/$name: binding signature does not verify
$where/$name: binding signature is not by $handle
$where/$name: duplicate post-quantum key for $other
$where/$name: binding signature without its public key
```

- It prints `post-quantum allowlist: N key(s), M required` and one `post-quantum key: @<handle> <key id>` per key.
- It refuses a threshold above the number of keys, with the message `post-quantum signature threshold M exceeds the N allowlisted post-quantum key(s)`.
- `release.sh notes` renders a second table `Holder | Algorithm | Key ID` when at least one post-quantum key is loaded.
- A `keys/` directory with zero post-quantum files loads exactly as before.
- Every consumer is in that state today.
- `base64` and `od` are required only when a `.pq.pem` exists.

## Thresholds

- `KEYS.md` carries `PQ signatures required: 0.` beside `Signatures required: 1.`.
- `check_keys_threshold` reads it the same way, at the submodule commit the consumer's `main` records.
- A missing PQ line is fatal (exit 1) like a missing classical line, so a consumer pinned to this commit or later always has it.
- `MIN_PQ_SIGNATURES` in `release.conf` is optional, unset takes the line's value, set must be a whole number, 0 is allowed, and it is never below the line.
- `MIN_PQ_SIGNATURES must be a whole number` is the error for a set value that is not a whole number, exit 2.
- `MIN_PQ_SIGNATURES is below the KEYS.md requirement` is the error for a set value below the line, exit 1.
- `RELEASE_PQ_SIG_THRESHOLD` raises the value for one run the way `RELEASE_SIG_THRESHOLD` does, never below `MIN_PQ_SIGNATURES` (exit 2).
- The effective value is what the `post-quantum allowlist` line prints.
- Nothing counts post-quantum signatures until the second pull request.
- `examples/release.conf` and `examples/cargo.release.conf` carry `MIN_PQ_SIGNATURES=0`.

## Custody

- Correction to the RFC: every post-quantum signing algorithm in Cloud KMS is available at protection level SOFTWARE only.
- The HSM column of the algorithms table is empty for them.
- The RFC assumed HSM.
- The key is a software key behind IAM, and that changes the custody question.
- A software key behind IAM means one signer per key with audit logs on.
- The Custody column of the `KEYS.md` second table names the Cloud KMS key version the signatures come from.
- Is a software key behind IAM, one signer per key with audit logs on, acceptable as the second signature next to the YubiKey?
- If not, the alternative is a holder-generated key on an offline machine with `openssl genpkey -algorithm SLH-DSA-SHA2-128s`.
- That changes the provisioning document and the Custody column, not the file formats or the verify path.
- The `KEYS.md` second table is `## Post-quantum keys`, with columns Holder, Algorithm, Key ID, Custody, Added and Status.
- That table is empty until the first holder key pull request.
- Rotation and revocation disable the key version in Cloud KMS, set the row's Status to `revoked YYYY-MM-DD`, delete `keys/<handle>.pq.pem` and `keys/<handle>.pq.pem.asc`, all in the same pull request, keep the row, then move the pointer in every consumer.

## Verifying a post-quantum signature by hand

- The Cloud KMS algorithm is `PQ_SIGN_SLH_DSA_SHA2_128S`.
- The gcloud name is `pq-sign-slh-dsa-sha2-128s`.
- The purpose is asymmetric sign sequence, the variant is the pure one.
- It signs the `data` field only, capped at 64 KiB.
- `SHA256SUMS` fits with room to spare.
- Do not use `PQ_SIGN_HASH_SLH_DSA_SHA2_128S_SHA256`.
- OpenSSL 3.5 `pkeyutl`: SLH-DSA sign and verify take neither `-rawin` nor `-digest`.
- Verify by hand with:

```sh
openssl pkeyutl -verify -pubin -inkey keys/<handle>.pq.pem -in SHA256SUMS -sigfile SHA256SUMS.<handle>.slh
```

- `.slh` files only exist after the second pull request.

## The loader naming conflict

- The old `load_allowlist` takes every `keys/` entry whose name contains `.asc`.
- `allowlist_name` then refuses any name that is not exactly `<login>.asc`.
- So the binding file `keys/<handle>.pq.pem.asc` would stop every consumer's release check with exit 1 as soon as its submodule pointer reaches that file, unless the same commit changes the loader.
- Two ways out exist.
- Option 1: change the loader in the pull request that adds the first post-quantum key, so it accepts `<handle>.pq.pem` and `<handle>.pq.pem.asc` and still refuses every other name. `release.sh` checks that the running script equals the one at the recorded pointer and reads the keys at that same pointer, so one commit changes both together.
- Option 2: keep the binding signature out of the `.asc` namespace, for example `keys/<handle>.pq.pem.sig` as a binary detached signature, so the old loader skips it.
- Option 1 was taken: it keeps the armored convention and the strict name check.
- This pull request carries the loader change before any key file exists, so the first holder key pull request needs no loader change at all.

## Rollout

- (1) This pull request, with `PQ signatures required: 0`.
- (2) The holder key pull requests, one per holder, each adding `keys/<handle>.pq.pem`, `keys/<handle>.pq.pem.asc` and a `KEYS.md` row, reviewed by someone other than the key's owner.
- (3) The second pull request.
- (4) Consumers move their pointer and set `MIN_PQ_SIGNATURES=0`.
- Then tn-node-deployment ships its verifier in warn mode.
- Then the threshold line moves to 1.
- Those are separate issues in the consumer repositories.

## Open questions

- The custody question is open.
- One association Cloud project, or one per holder, is open.
- The post-quantum threshold 1 or 2 once enforced is open.
- A post-quantum signature over the tag object is not part of this issue.
- The three unverified gcloud items are the `--default-algorithm pq-sign-slh-dsa-sha2-128s` flag value of `gcloud kms keys create`, the format `gcloud kms keys versions get-public-key` returns for a post-quantum key, and the `gcloud kms asymmetric-sign` flags for pure SLH-DSA, each unverified on a real project. The first holder key pull request confirms the first two. The second pull request confirms the sign flags.

## The second pull request

The second pull request adds:

- `check_extra_assets` reserves the `SHA256SUMS.<handle>.slh` names.
- `check_release_assets`, `fetch_release_files` and `check_release_files` treat the `.slh` files as optional assets on a draft.
- `verify` and `publish` require as many distinct holders as `MIN_PQ_SIGNATURES`.
- A `count_pq_sigs` counterpart to `count_sigs`, one `openssl pkeyutl -verify` per `.slh` file against the `.pq.pem` of the handle in its name, where a `.slh` whose handle is not allowlisted, or whose signature fails, refuses the whole release, the rule the OpenPGP side applies today.
- A second resolver beside `resolve_signing_key` for `RELEASE_KMS_KEY`, the full key version resource name, whose exported public key must match an allowlisted `.pq.pem` by key id, which gives the handle, and that handle must be the OpenPGP signer's.
- `cmd_sign` signs `SHA256SUMS` with `gcloud kms asymmetric-sign` after the OpenPGP signature when `RELEASE_KMS_KEY` is set, verifies the new `.slh` locally with OpenSSL before upload, uploads it, reads it back and recounts, as the `.asc` path does, refuses a second `.slh` for the same handle, and runs on the holder's laptop where the gcloud credentials are, never on a build server.
- `cmd_verify` prints both counts, `signatures=N/M pq=N/M`, and fails below either threshold.
- The printed verify-by-hand recipe and `docs/signing.md` carry the `openssl pkeyutl -verify` line.
- `need openssl` with a version floor of 3.5 whenever a `.slh` is counted or `MIN_PQ_SIGNATURES` is above 0, and `gcloud` only in `sign` with `RELEASE_KMS_KEY` set.
- `tests/mkfixture.sh` makes an SLH-DSA key pair per fixture holder with `openssl genpkey` and `.slh` signatures with `openssl pkeyutl -sign`.
- CI's three jobs run on `ubuntu-24.04`, whose OpenSSL 3.0.13 has no SLH-DSA, so the verify paths need OpenSSL 3.5 or newer: an `ubuntu-26.04` runner, or OpenSSL installed in the job, and the Alpine container job needs an image with OpenSSL 3.5 or newer. Which Alpine release carries it is unverified.
