#!/usr/bin/env bash
# The post-quantum allowlist (tn-release-signing issue #6, pull request 1): release.sh loads
# keys/<handle>.pq.pem, an SLH-DSA-SHA2-128s public key, with keys/<handle>.pq.pem.asc, the
# holder's OpenPGP signature over it, refuses the broken cases and applies the post-quantum
# threshold of KEYS.md, release.conf and RELEASE_PQ_SIG_THRESHOLD. Every check runs check-tag
# or parse with RELEASE_DRY_RUN=1 on fixtures of mkfixture.sh; nothing reaches GitHub, a remote
# or a YubiKey. The loader checks use RELEASE_ALLOWLIST_DIR on one fixture; the threshold
# checks use the submodule layout on two more, whose release.conf sets MIN_PQ_SIGNATURES. The
# public key is the static tests/pq-fixture.pub, since CI's OpenSSL 3.0 cannot generate one.
#
#   bash tests/pq_allowlist_test.sh [DIR]
#
# DIR (new or empty) keeps the fixtures for inspection; without it a temp dir is removed.

set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=SCRIPTDIR/lib.sh
. "$here/lib.sh"
# shellcheck source=SCRIPTDIR/mkfixture.sh
. "$here/mkfixture.sh"

t_setup "${1:-}"
rel() { env RELEASE_DRY_RUN=1 "$@"; }

# The key id of tests/pq-fixture.pub: the lowercase hex sha256 of its DER.
pq_id=6d527348cc1607a02f8dbf59d2430141a852ed9428a6561f845ed529221487ea

# keys_dir NAME HANDLE...: T_DIR/NAME holding the OpenPGP key of every HANDLE, the directory
# RELEASE_ALLOWLIST_DIR names; prints its path.
keys_dir() {
    local d=$T_DIR/$1 h
    shift
    mkdir "$d"
    for h in "$@"; do cp "$FX/$h.asc" "$d/$h.asc"; done
    printf '%s\n' "$d"
}

# check_tag_with DIR: check-tag v1.2.3 in the clone with DIR as the allowlist.
check_tag_with() {
    step "$clone" rel RELEASE_ALLOWLIST_DIR="$1" ./release/release.sh check-tag v1.2.3
}

# ---------------------------------------------------------------------------------------------
# Fixture 1: the loader, with RELEASE_ALLOWLIST_DIR. The clone's main is the release commit of
# v1.2.3, which alice tags.

mkfixture "$T_DIR/fx"
clone=$FX/clone
fx_tag alice v1.2.3 "$(git -C "$clone" rev-parse HEAD)"

# 1. A keys directory with zero post-quantum files loads, from the directory and from main.
d=$(keys_dir keys-none alice)
check_tag_with "$d"
expect_rc 0 "1: a keys directory with no post-quantum file loads"
expect_err "post-quantum allowlist: 0 key(s), 0 required" "1: the loader reports zero post-quantum keys"
step "$clone" rel ./release/release.sh check-tag v1.2.3
expect_rc 0 "1: the submodule layout with no post-quantum file loads"
expect_err "post-quantum allowlist: 0 key(s), 0 required" "1: main's KEYS.md line PQ signatures required: 0 parses"

# 2. A good .pq.pem with its binding signature loads, and the log names the key id.
good=$(keys_dir keys-good alice)
fx_pq_key "$good" alice
check_tag_with "$good"
expect_rc 0 "2: a good .pq.pem with its binding signature loads"
expect_err "post-quantum key: @alice $pq_id" "2: the loader prints alice's key id"
expect_err "post-quantum allowlist: 1 key(s), 0 required" "2: the loader counts one post-quantum key"

# 3. The binding signature is missing; and a binding signature without its public key.
d=$(keys_dir keys-nosig alice)
fx_pq_key "$d" alice
rm "$d/alice.pq.pem.asc"
check_tag_with "$d"
expect_rc 1 "3: a .pq.pem without its .asc is refused"
expect_err "alice.pq.pem: binding signature alice.pq.pem.asc missing" "3: the refusal names the missing binding signature"
d=$(keys_dir keys-orphan alice)
fx_pq_key "$d" alice
rm "$d/alice.pq.pem"
check_tag_with "$d"
expect_rc 1 "3: a .pq.pem.asc without its .pq.pem is refused"
expect_err "binding signature without its public key" "3: the refusal names the missing public key"

# 4. One key byte changed after signing: the structure holds, the signature does not.
d=$(keys_dir keys-tampered alice)
fx_pq_key "$d" alice alice tampered
check_tag_with "$d"
expect_rc 1 "4: a tampered .pq.pem is refused"
expect_err "alice.pq.pem: binding signature does not verify" "4: the refusal says the binding signature does not verify"

# 5. The binding signature is by Bob, another allowlisted holder.
fx_key Bob
d=$(keys_dir keys-bob alice Bob)
fx_pq_key "$d" alice Bob
check_tag_with "$d"
expect_rc 1 "5: a binding signature by another holder is refused"
expect_err "alice.pq.pem: binding signature is not by alice" "5: the refusal names the handle the signature is not by"

# 6. carol has a .pq.pem, bound by alice's key, but no carol.asc.
d=$(keys_dir keys-carol alice)
fx_pq_key "$d" carol alice
check_tag_with "$d"
expect_rc 1 "6: a .pq.pem for a handle without an OpenPGP key is refused"
expect_err "carol.pq.pem: no OpenPGP key" "6: the refusal says the handle has no OpenPGP key"

# 7. One byte of the DER prefix changed: not an SLH-DSA-SHA2-128s key.
d=$(keys_dir keys-prefix alice)
fx_pq_key "$d" alice alice prefix
check_tag_with "$d"
expect_rc 1 "7: a .pq.pem with the wrong DER prefix is refused"
expect_err "alice.pq.pem: not an SLH-DSA-SHA2-128s public key" "7: the refusal says the key is not SLH-DSA-SHA2-128s"

# 10. RELEASE_PQ_SIG_THRESHOLD raises the effective threshold for one run, up to the number of
# keys the directory holds.
step "$clone" rel RELEASE_PQ_SIG_THRESHOLD=1 RELEASE_ALLOWLIST_DIR="$good" ./release/release.sh check-tag v1.2.3
expect_rc 0 "10: RELEASE_PQ_SIG_THRESHOLD=1 with one key loads"
expect_err "post-quantum allowlist: 1 key(s), 1 required" "10: RELEASE_PQ_SIG_THRESHOLD=1 raises the threshold to 1"
step "$clone" rel RELEASE_PQ_SIG_THRESHOLD=2 RELEASE_ALLOWLIST_DIR="$good" ./release/release.sh check-tag v1.2.3
expect_rc 1 "10: RELEASE_PQ_SIG_THRESHOLD=2 with one key is refused"
expect_err "post-quantum signature threshold 2 exceeds the 1 allowlisted post-quantum key(s)" \
    "10: the refusal names the threshold and the key count"

# ---------------------------------------------------------------------------------------------
# Fixture 2: MIN_PQ_SIGNATURES=0 in release.conf, against the KEYS.md line of the submodule.

fx_conf "$T_DIR/pq0.conf"
printf 'MIN_PQ_SIGNATURES=0\n' >>"$T_DIR/pq0.conf"
mkfixture "$T_DIR/pq0" "$T_DIR/pq0.conf"
clone=$FX/clone
fx_tag alice v1.2.3 "$(git -C "$clone" rev-parse HEAD)"

# 8. PQ signatures required: 0 parses with MIN_PQ_SIGNATURES=0.
step "$clone" rel ./release/release.sh check-tag v1.2.3
expect_rc 0 "8: MIN_PQ_SIGNATURES=0 with PQ signatures required: 0 loads"
expect_err "post-quantum allowlist: 0 key(s), 0 required" "8: the effective threshold is 0"

# 9. KEYS.md on main now requires one post-quantum signature; MIN_PQ_SIGNATURES=0 is below it.
w=$FX/signing-work
fx_keys_md "$w/KEYS.md" 1 1
git -C "$w" add KEYS.md
s=$(fx_signing_commit main 'signing: require one post-quantum signature')
fx_pin "$s" 'pin the signing repository that requires one post-quantum signature'
fx_publish main
git -C "$clone" fetch -q --no-recurse-submodules origin
step "$clone" rel ./release/release.sh check-tag v1.2.3
expect_rc 1 "9: MIN_PQ_SIGNATURES=0 below PQ signatures required: 1 is refused"
expect_err "MIN_PQ_SIGNATURES is below the KEYS.md requirement" "9: the refusal names the KEYS.md requirement"

# ---------------------------------------------------------------------------------------------
# Fixture 3: MIN_PQ_SIGNATURES=abc in release.conf; load_conf refuses it before any git read.

fx_conf "$T_DIR/abc.conf"
printf 'MIN_PQ_SIGNATURES=abc\n' >>"$T_DIR/abc.conf"
mkfixture "$T_DIR/abc" "$T_DIR/abc.conf"
step "$FX/clone" rel ./release/release.sh parse v1.2.3
expect_rc 2 "8: MIN_PQ_SIGNATURES=abc is refused"
expect_err "MIN_PQ_SIGNATURES must be a whole number" "8: the refusal names MIN_PQ_SIGNATURES"

finish
