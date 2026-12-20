# tn-release-signing

This repository holds the release script, the YubiKey and Cloud KMS provisioning scripts and the maintainer keys that every signed Telcoin project shares.
Each project consumes it as a git submodule, so one allowlist and one signing procedure cover every release.

`release.sh` was imported from telcoin-network `etc/release.sh` at commit `a0d6e6e26` (2222 lines) on 2026-11-05.
`yubikey-setup.sh` was imported from `etc/yubikey-setup.sh` at the same commit, with its paths moved to this repository's layout.
Their history before that date lives in the telcoin-network repository.

## Layout

| Path | What it is |
|------|------------|
| `release.sh` | The release pipeline, from `prep` and `tag` through `build`, `sign`, `verify` and `publish`; bash 3.2. |
| `yubikey-setup.sh` | One-time setup of a maintainer's signing key on a YubiKey; macOS only. |
| `kms-setup.sh` | One-time setup of a maintainer's post-quantum signing key in Google Cloud KMS, exported into `keys/`. |
| `keys/` | The allowlist, one `<handle>.asc` per maintainer, plus `<handle>.pq.pem` and `<handle>.pq.pem.asc` for a post-quantum key, with the formats and rules in `keys/README.md`. |
| `KEYS.md` | The tables of maintainer keys, the signature thresholds and the co-signer policy. |
| `docs/` | The maintainer guides: [YubiKey signing setup](docs/yubikey-setup.md), [Signing a release](docs/signing.md) with key rotation, [Post-quantum signing](docs/pq-signing.md) and [Cloud KMS signing setup](docs/kms-setup.md). |
| `examples/` | The `release.conf` files a consumer starts from. |

## How a consumer uses this repository

A consumer adds this repository as a submodule at `release/` and runs `release/release.sh <subcommand> <TAG>` from its own root.
It keeps its own values and release steps in a `release.conf` in its repository root, the parent of the directory that holds `release.sh`, with `KEYS_PATH=release/keys` and `SELF_REPO_PATH=release`.
`examples/cargo.release.conf` is the `release.conf` to start from in this layout: a plain cargo package with this repository at `release/`, the values of tn-p2p-allow-sync and a sketch of a reproducible `hook_build`.
`examples/release.conf` lists every key at more length, with the values telcoin-network used when the script was imported, for its committed `etc/release.sh`, and its release steps sketched as hooks.
`release.sh` reads the keys and itself at the commit of this repository that the consumer's `main` records for `release/`, so a change here reaches a consumer only when its `main` moves that pointer, and every consumer needs a CODEOWNERS rule that puts each move in front of a maintainer.
A maintainer runs `yubikey-setup.sh` from a checkout of this repository, a clone or a consumer's `release/` submodule, and opens the pull request that adds the key here.
[Signing a release](docs/signing.md) covers the steps, the operator's verify recipe, moving the pointer and rotating keys, and [YubiKey signing setup](docs/yubikey-setup.md) covers creating a key.

[Post-quantum signing](docs/pq-signing.md) records the second, post-quantum signature per holder that a later `release.sh` will count, the key files under `keys/` and their thresholds, which this `release.sh` already loads and checks.
[Cloud KMS signing setup](docs/kms-setup.md) covers creating that key in Google Cloud KMS and exporting it into `keys/`, which `kms-setup.sh` runs from the same checkouts as `yubikey-setup.sh`.
