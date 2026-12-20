# Cloud KMS signing setup

This page is the one-time setup for a maintainer's post-quantum signing key.
When you finish it you have:

- an SLH-DSA-SHA2-128s key in Google Cloud KMS that only you can sign with and that never leaves Cloud KMS;
- its public key and binding signature on the release allowlist in [`keys/`](../keys/) and a row in [`KEYS.md`](../KEYS.md);
- a laptop ready for the post-quantum half of `release.sh sign` once the second pull request lands.

The key is a software key at protection level SOFTWARE, the only level Cloud KMS offers for post-quantum algorithms.
The custody question in [Post-quantum signing](pq-signing.md#custody) is open.

## What you need

- The OpenPGP key already on the allowlist in `keys/<handle>.asc`, the setup in [YubiKey signing setup](yubikey-setup.md), and gpg able to sign with it.
- The Google Cloud SDK (`gcloud`) installed and logged in with `gcloud auth login`.
- A Google Cloud project with the Cloud KMS API enabled (`gcloud services enable cloudkms.googleapis.com --project <project>`), in which the holder may create key rings and keys and set their IAM policy (`roles/cloudkms.admin`), and may read the project IAM policy for the audit log check.
- `git`, `awk`, `base64`, `od` and `shasum` or `sha256sum`.
- A checkout of this repository, a clone or a consumer's submodule.
- About twenty minutes.

## Scripted setup

[`kms-setup.sh`](../kms-setup.sh) at the root of this repository runs the steps from [Key ring](#key-ring) through [The KEYS.md row](#the-keysmd-row).
Run it from the root of a checkout of this repository, a clone or a consumer's submodule:

```sh
cd release
./kms-setup.sh run
```

The environment variables are:

| Variable | Default | What it is |
| --- | --- | --- |
| `KMS_PROJECT` | gcloud's configured project | The Cloud KMS project. |
| `KMS_LOCATION` | `global` | The key ring location. |
| `KMS_KEYRING` | `release-signing` | The key ring name. |
| `KMS_KEY` | `<handle>-slh-dsa` | The key name. |
| `HANDLE` | The GitHub login, else `git config github.user`, else a prompt | The handle for the key files. |
| `GPG_FPR` | The holder's allowlisted OpenPGP primary key fingerprint, 40 hex characters | The fingerprint for the binding signature. |

`./kms-setup.sh check` reports one line per item without writing anything.
The items are gcloud present and authenticated (`gcloud auth list`), the project, gpg present and able to sign with the fingerprint, git present, `keys/<handle>.asc` present and holding the fingerprint, the key ring, the key, the IAM binding, the audit logs, the exported file, the binding signature, and the `KEYS.md` row.
The script never reads or exports private key material.
The script never commits or pushes.
The script never changes the project audit policy.
It prints every mutating gcloud command before running it.
It stops on a non-zero exit with gcloud's error.
It can be run again to resume.

## Key ring

Step 1 creates the key ring when missing.

```sh
gcloud kms keyrings create release-signing --location global --project <project>
```

## Key

Step 2 creates the key.

```sh
gcloud kms keys create <handle>-slh-dsa --keyring release-signing --location global --project <project> \
    --purpose asymmetric-signing --default-algorithm pq-sign-slh-dsa-sha2-128s --protection-level software
```

The value of the `--default-algorithm` flag is unverified on a real project.
A gcloud error here means the flag or its value needs correcting in this document.
The gcloud name of the algorithm is `pq-sign-slh-dsa-sha2-128s`.
Read back with `gcloud kms keys describe`, expecting purpose `ASYMMETRIC_SIGN`, algorithm `PQ_SIGN_SLH_DSA_SHA2_128S`, protection level `SOFTWARE`.

## Signer role

Step 3 adds the IAM binding, `roles/cloudkms.signer` on that one key for the holder's account only.

```sh
gcloud kms keys add-iam-policy-binding <handle>-slh-dsa --keyring release-signing --location global --project <project> \
    --member user:<holder email> --role roles/cloudkms.signer
```

The active gcloud account is the only member.
There is no project-wide role and no second member.

## Audit logs

Step 4 turns on Data Access audit logs (Data Read and Data Write) for the Cloud Key Management Service (KMS) API on the project, in the console under IAM & Admin, Audit Logs, or by adding an `auditConfigs` entry for `cloudkms.googleapis.com` with `DATA_READ` and `DATA_WRITE` to the policy from `gcloud projects get-iam-policy <project>` and applying it with `gcloud projects set-iam-policy`.
The script prints this instruction and does not change the project policy; every signature then leaves a log entry naming the account.

## Export the public key

Step 5 exports version 1 of the key.

```sh
gcloud kms keys versions get-public-key 1 --key <handle>-slh-dsa --keyring release-signing --location global --project <project> \
    --output-file keys/<handle>.pq.pem
```

The format of the output of `gcloud kms keys versions get-public-key` is unverified on a real project.
Step 6 performs the structural check (D3) of the exported file.

```sh
awk 'NR == 2 || NR == 3' keys/<handle>.pq.pem | base64 -d | od -An -v -tx1 | tr -d ' \n'
```

Expect 100 hex characters starting with `3030300b0609608648016503040314032100`, and the file to be four lines, header, 64 base64 characters, 3 base64 characters and `=`, footer.
The script keeps output that fails the structural check as `keys/<handle>.pq.raw`, prints both paths and stops, so the raw output can be inspected and the export step corrected in this document.

## Binding signature

Step 7 makes the binding signature, with the YubiKey plugged in (pinentry asks for the PIN, the key may need a touch).

```sh
gpg --armor --detach-sign --local-user <GPG_FPR>! --output keys/<handle>.pq.pem.asc keys/<handle>.pq.pem
gpg --verify keys/<handle>.pq.pem.asc keys/<handle>.pq.pem
```

The binding signature is the armored detached OpenPGP signature over the exact bytes of `keys/<handle>.pq.pem`, made by the holder's allowlisted key (`keys/<handle>.asc`).
`release.sh` verifies it in the allowlist keyring, which holds every `keys/<handle>.asc`, and requires the signer to map to the same handle.

## The KEYS.md row

Step 8 computes the key id and prints the row.

The key id is the lowercase hex SHA-256 of the DER SubjectPublicKeyInfo.
On Linux use `sha256sum` instead of `shasum`.
The script stages the two files with `git add` and never commits or pushes.

```sh
awk 'NR == 2 || NR == 3' keys/<handle>.pq.pem | base64 -d | shasum -a 256
```

The row is:

```
| @<handle> | SLH-DSA-SHA2-128s | <key id> | Cloud KMS projects/<project>/locations/global/keyRings/release-signing/cryptoKeys/<handle>-slh-dsa/cryptoKeyVersions/1 | <YYYY-MM-DD> | active |
```

## The pull request

Holder side:

- One pull request per holder, adding `keys/<handle>.pq.pem`, `keys/<handle>.pq.pem.asc` and the row.
- On a branch; in a consumer's submodule the checkout is a detached HEAD, so create a branch there first, and the pull request goes to this repository, not the consumer.
- The key id is confirmed with the owner over a call, as the fingerprint is for an OpenPGP key.

Reviewer side:

- The reviewer is a maintainer other than the key's owner.
- The reviewer checks the structural check, the binding signature (`gpg --verify` after importing `keys/<handle>.asc`), the key id against the row, the custody resource (`gcloud kms keys versions describe 1 --key ... --keyring ... --location ... --project ...` shows algorithm `PQ_SIGN_SLH_DSA_SHA2_128S`, state `ENABLED`), and the IAM policy of the key (one member with `roles/cloudkms.signer`).

## Rotation and revocation

Rotation and revocation disable the key version in Cloud KMS.

```sh
gcloud kms keys versions disable 1 --key <handle>-slh-dsa --keyring release-signing --location global --project <project>
```

Set the row's Status to `revoked YYYY-MM-DD`, delete `keys/<handle>.pq.pem` and `keys/<handle>.pq.pem.asc`, all in the same pull request, keep the row, then move the pointer in every consumer.
A new key or version means a new pull request as for a new key.

## Unverified items

The value of the `--default-algorithm` flag of the key create command is unverified on a real project.
The format of the output of `gcloud kms keys versions get-public-key` for a post-quantum key is unverified on a real project.
When either fails, correct this page and `kms-setup.sh` in the first holder key pull request.
