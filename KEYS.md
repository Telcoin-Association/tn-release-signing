# Maintainer release keys

The keys in [`keys/`](keys/) may sign a release of every project that consumes this repository: its tag and its `SHA256SUMS.asc`.
Each OpenPGP key is generated on a YubiKey and never leaves it.
The fingerprint is the primary key's, and every check matches signatures on it.

| Holder | Primary key fingerprint | Role | YubiKey serial | Added | Status |
|--------|-------------------------|------|----------------|-------|--------|
| @grantkee | 95A38484E1CBD31D773F6AF928FD56AD2F9FAE47 | main | 37853185 | 2026-11-17 | active |
| @MavenRain | 32F886ADE9C3A88218E4B67CA0A69159FC76DBFD | main | 16753241 | 2026-11-11 | active |
| @sstanfield | 9D72ECBEE3AA983FA8671DA511423DE08DDE052C | main | 17995570 | 2026-11-20 | active |

Holder is the maintainer's GitHub login, which names their file in `keys/`.
Role is `main` for the key on the maintainer's everyday YubiKey and `spare` for the key on a spare YubiKey; both keys sit in the holder's one file.
Status is `active`, or `revoked YYYY-MM-DD` for a key that may no longer sign; treat a revoked key as untrusted.
Compare these fingerprints with the ones a release check prints and with the holder's keys on GitHub at `https://github.com/<handle>.gpg`.

## Post-quantum keys

These keys give the second, post-quantum signature over `SHA256SUMS`, the file `SHA256SUMS.<handle>.slh`, which a later `release.sh` will count; this `release.sh` loads and checks them and counts nothing yet.
Each is an SLH-DSA-SHA2-128s key in Google Cloud KMS at protection level SOFTWARE, the only level Cloud KMS offers for post-quantum algorithms, with one holder as its only signer and Data Access audit logs on.
The private key is generated inside Cloud KMS and never leaves it; nothing in this table is generated on a YubiKey.
The public key is `keys/<handle>.pq.pem`, bound to the holder's OpenPGP key in the table above by the detached signature `keys/<handle>.pq.pem.asc`; [keys/README.md](keys/README.md) has the formats and [Post-quantum signing](docs/pq-signing.md) the design.

| Holder | Algorithm | Key ID | Custody | Added | Status |
|--------|-----------|--------|---------|-------|--------|

No post-quantum key is listed yet; the first holder's pull request adds the first row.

Holder is the maintainer's GitHub login, the same as in the table above, and names the holder's two files in `keys/`.
Key ID is the lowercase hex SHA-256 of the DER SubjectPublicKeyInfo, the decoded body of the `.pq.pem`, which a release check prints as `post-quantum key: @<handle> <key id>`.
Custody is the Cloud KMS key version the signatures come from, in the form `Cloud KMS projects/<project>/locations/<location>/keyRings/<key ring>/cryptoKeys/<key>/cryptoKeyVersions/<n>`.
Status is `active`, or `revoked YYYY-MM-DD` for a key that may no longer sign; treat a revoked key as untrusted.

## Threshold

Signatures required: 1.

A release needs good signatures over `SHA256SUMS` from at least this many distinct holders, so a holder's main and spare keys count once.
Each consumer's `release.conf` sets `MIN_SIGNATURES`, which `release.sh` enforces, and it may be higher than the line above but never lower.
`release.sh` reads the line above at the commit of this repository that the consumer's `main` records, and stops with exit 1 when `MIN_SIGNATURES` is lower or the line is missing, so keep it in the form `Signatures required: N`.
`RELEASE_SIG_THRESHOLD` raises the requirement for one run, up to the number of holders in the table, and never lowers it.

PQ signatures required: 0.

A release will need good post-quantum signatures over `SHA256SUMS` from at least this many distinct holders once `release.sh` counts them; 0 means none is required, so the key files can land before any release needs them.
Each consumer's `release.conf` may set `MIN_PQ_SIGNATURES`, a whole number, 0 allowed, which may be higher than the line above but never lower; left unset, it takes the value of the line.
`release.sh` reads the line above at the same commit as the classical line, and stops with exit 1 when `MIN_PQ_SIGNATURES` is lower or the line is missing, so keep it in the form `PQ signatures required: N`, on exactly one line.
`RELEASE_PQ_SIG_THRESHOLD` raises the requirement for one run, up to the number of holders in the post-quantum table, and never lowers it.

## Co-signer policy

A release tag carries exactly one signature, a good one by a key in `keys/`.
Every signature in `SHA256SUMS.asc` must be a good one by a key in `keys/` as well.
`release.sh` refuses the whole file when any signature in it is bad, unverifiable, expired, revoked or by a key off the allowlist, even next to enough good ones, and an operator who verifies a release by hand applies the same rule.
tn-node-deployment's own release check differs today: it only warns on a signature by an unknown key (`NO_PUBKEY` or `ERRSIG 9`).
Reconciling that check with this policy is part of tn-node-deployment's move to this repository.

## Changing this table

- To add a maintainer, open one pull request that adds `keys/<handle>.asc` and a row here, and have it reviewed by someone other than the key's owner.
  [YubiKey signing setup](docs/yubikey-setup.md) covers creating and exporting the key.
  `yubikey-setup.sh run` writes `keys/<handle>.asc` and stages it; when this table already has a row for the handle it fills that row in and stages it too, and otherwise it prints the row for you to add.
- Every YubiKey holds a key of its own.
  A spare YubiKey's key is added to the holder's `.asc` file with a row of its own here, Role `spare`.
  A replaced or lost YubiKey means a new key: add it to the `.asc` file with a new row, set the old row's Status to `revoked YYYY-MM-DD`, and delete the old key from the file.
- When a key is revoked, keep its row, set Status to `revoked YYYY-MM-DD`, and delete the key from its `.asc` file, deleting the file when no other key remains.
- A change here reaches a consumer when its `main` moves the submodule pointer to a commit that carries it, because release checks read the keys at the pointer recorded on the consumer's `main`.
  After a revocation, move the pointer in every consumer; the key is accepted there until that change merges.
- To require more signatures, raise the Signatures required line above and the value in every consumer's `release.conf` in the same round of pull requests.
  A consumer raises `MIN_SIGNATURES` no later than the pull request that moves its pointer to the commit with the raised line, because `release.sh` refuses the lower value from then on.
  The threshold cannot exceed the number of holders in the table.
- To add a post-quantum key, open one pull request that adds `keys/<handle>.pq.pem`, `keys/<handle>.pq.pem.asc` and a row in the post-quantum table, and have it reviewed by someone other than the key's owner.
  [Cloud KMS signing setup](docs/kms-setup.md) covers creating the key in Cloud KMS; `kms-setup.sh run` exports and signs the two files, stages them and prints the row for you to add.
- To rotate a post-quantum key, create the new key or key version in Cloud KMS and open the pull request for it as for a new key, then revoke the old one.
- To revoke a post-quantum key, disable its key version in Cloud KMS (`gcloud kms keys versions disable 1 --key <key> --keyring <key ring> --location <location> --project <project>`), set its row's Status to `revoked YYYY-MM-DD`, and delete `keys/<handle>.pq.pem` and `keys/<handle>.pq.pem.asc`, all in the same pull request; keep the row.
  Move the pointer in every consumer afterwards, as for an OpenPGP key.
- To require post-quantum signatures, raise the PQ signatures required line above and `MIN_PQ_SIGNATURES` in every consumer's `release.conf` in the same round of pull requests, as for the classical threshold.
  That threshold cannot exceed the number of holders in the post-quantum table.
