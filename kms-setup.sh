#!/usr/bin/env bash
#
# One-time Cloud KMS post-quantum signing setup for release maintainers. Runs the steps of
# docs/kms-setup.md: a key ring and an SLH-DSA-SHA2-128s key in Google Cloud KMS, the signer
# role for one holder, the public key exported to keys/<handle>.pq.pem, its binding signature
# keys/<handle>.pq.pem.asc by the holder's allowlisted OpenPGP key, and the KEYS.md row, reading
# what is already in place before each step so a run can be repeated or resumed. The private
# key is generated inside Cloud KMS and never leaves it. Turning on the audit logs, rotation and
# revocation stay manual.
#
# Usage: ./kms-setup.sh check | run | help, from a checkout of this repository: a clone, or the
#        submodule a consumer carries it in (for example cd release first)
#
# Inputs (environment variables):
#   HANDLE         your GitHub login; else git config github.user, else a prompt
#   GPG_FPR        the 40-hex primary key fingerprint of your allowlisted OpenPGP key, the one
#                  in keys/<handle>.asc and KEYS.md; else a prompt
#   KMS_PROJECT    the Google Cloud project; default gcloud's configured project
#   KMS_LOCATION   default global
#   KMS_KEYRING    default release-signing
#   KMS_KEY        default <handle>-slh-dsa
#
# Flow (run):
#   1. tools      gcloud, gpg and git on PATH
#   2. auth       an active gcloud account and the project
#   3. identity   HANDLE, GPG_FPR, keys/<handle>.asc holds the fingerprint, gpg can sign with it
#   4. keyring    KMS_KEYRING in KMS_LOCATION, created when missing
#   5. key        KMS_KEY with purpose asymmetric-signing, algorithm pq-sign-slh-dsa-sha2-128s
#                 and protection level software, created when missing; the command is printed
#                 before it runs, and a gcloud error stops the script
#   6. iam        roles/cloudkms.signer on that one key for the active account only
#   7. audit      the Data Access audit logs instruction (a project policy change, by hand)
#   8. export     the public key of version 1 to keys/<handle>.pq.pem, checked structurally;
#                 output that fails the check is kept as keys/<handle>.pq.raw and the script stops
#   9. binding    keys/<handle>.pq.pem.asc by GPG_FPR (YubiKey plugged in), verified back
#  10. row        the key id and the KEYS.md row, the two files staged but not committed
#
# The key is one Cloud KMS asymmetric signing key. Cloud KMS offers the post-quantum
# algorithms at protection level SOFTWARE only, so it is a software key behind IAM: one
# signer, audit logs on. Its key id, the SHA-256 of the DER SubjectPublicKeyInfo, is what
# KEYS.md and release.sh match. A compromised or lost key means a new key ("Rotation and
# revocation" in the runbook).
#
# check runs the detection of every step and prints one line per item (ok, todo, missing).
# It writes nothing.
#
# Exit codes:
#   0  ok
#   1  a check failed, gcloud or gpg refused a step, or the checkout is in a state the script
#      does not handle
#   2  usage or precondition: missing tool, no TTY, no gcloud account or project
#
# Security rules (enforced below, not configurable):
#   - Nothing here reads, prints or exports private key material: Cloud KMS never releases its
#     key, and the OpenPGP key stays on the YubiKey (gpg's --detach-sign goes through
#     pinentry; the script never passes --passphrase and never calls --export-secret-keys).
#   - Every mutating gcloud command is printed before it runs, and a non-zero exit stops the
#     script with gcloud's error; nothing is retried.
#   - The signer role goes to the active gcloud account only, on the one key, never on the
#     key ring or the project.
#   - Every mutating step is read back from gcloud, the keyring or the file.
#   - The script never commits, pushes or opens a pull request.
#
# State: none. Everything is read from gcloud, gpg and the checkout.
#
# Portable to macOS's bash 3.2: no associative arrays, mapfile, ${x,,}, sed -i, coproc or GNU
# date.

set -euo pipefail
# Keeps -e inside $(...) on bash >= 4.4. bash 3.2 has no such option, so every function whose
# output is captured checks its own failures and calls die.
shopt -s inherit_errexit 2>/dev/null || true
umask 077

# ---------------------------------------------------------------------------------------------
# Constants

# The allowlist directory, the key table and the runbook, relative to the root of the checkout
# of this repository the script runs in. The defaults are this repository's layout.
ALLOWLIST_PATH=${KMS_ALLOWLIST_PATH:-keys}
KEYS_FILE=${KMS_KEYS_FILE:-KEYS.md}
DOC=${KMS_DOC:-docs/kms-setup.md}
KMS_PURPOSE=asymmetric-signing
# The gcloud name of PQ_SIGN_SLH_DSA_SHA2_128S, the pure variant; unverified on a real project.
KMS_ALGORITHM=pq-sign-slh-dsa-sha2-128s
# Cloud KMS offers the post-quantum algorithms at protection level SOFTWARE only.
KMS_PROTECTION=software
KMS_ROLE=roles/cloudkms.signer
PEM_HEADER='-----BEGIN PUBLIC KEY-----'
PEM_FOOTER='-----END PUBLIC KEY-----'
# The DER SubjectPublicKeyInfo of an SLH-DSA-SHA2-128s public key is 50 bytes: SEQUENCE(48) {
# SEQUENCE(11) { OID 2.16.840.1.101.3.4.3.20 }, BIT STRING(33, 0 unused bits) } and the 32-byte
# key. This is the hex of the 18-byte prefix; release.sh checks the same.
PQ_DER_PREFIX=3030300b0609608648016503040314032100
PQ_DER_HEX_LEN=100

HANDLE_RE='^[A-Za-z0-9-]+$'
FPR_RE='^[0-9A-F]{40}$'
B64_LINE_RE='^[A-Za-z0-9+/]{64}$'
B64_TAIL_RE='^[A-Za-z0-9+/]{3}=$'

# Inputs, from the environment; stage_auth fills KMS_PROJECT in, stage_identity HANDLE,
# GPG_FPR and KMS_KEY.
HANDLE=${HANDLE:-}
GPG_FPR=${GPG_FPR:-}
KMS_PROJECT=${KMS_PROJECT:-}
KMS_LOCATION=${KMS_LOCATION:-global}
KMS_KEYRING=${KMS_KEYRING:-release-signing}
KMS_KEY=${KMS_KEY:-}

# State. The functions named in the comments own each variable.
MODE=             # main: check or run
WORK=             # setup: private temp dir, removed on exit
ACCOUNT=          # stage_auth: the active gcloud account
KEY_RESOURCE=     # stage_key: projects/<p>/locations/<l>/keyRings/<r>/cryptoKeys/<k>
VERSION_RESOURCE= # stage_key: $KEY_RESOURCE/cryptoKeyVersions/1
PEMFILE=          # stage_identity: keys/<handle>.pq.pem
SIGFILE=          # stage_identity: keys/<handle>.pq.pem.asc
RAWFILE=          # stage_identity: keys/<handle>.pq.raw, kept only when the export fails
KEYID=            # stage_row: SHA-256 of the DER
STAGED=           # stage_row: files handed to git add

# ---------------------------------------------------------------------------------------------
# Helpers

die() {
    local code=$1
    shift
    printf 'error: %s\n' "$*" >&2
    exit "$code"
}

warn() { printf 'warning: %s\n' "$*" >&2; }

# Progress goes to stderr so stdout carries only results (check lines, fingerprints, summary).
info() { printf '%s\n' "$*" >&2; }

step() { if [ "$MODE" = run ]; then printf '\n== %s\n' "$*" >&2; fi; }

need() {
    local tool
    for tool in "$@"; do
        command -v "$tool" >/dev/null 2>&1 || die 2 "missing required tool: $tool"
    done
}

matches() { [[ "$1" =~ $2 ]]; }

# check mode: one line per item on stdout.
report() { printf '%-18s %-8s %s\n' "$1" "$2" "${3:-}"; }

ok() { if [ "$MODE" = check ]; then report "$1" ok "${2:-}"; fi; }

# In check mode: report the item as todo and return 1. In run mode: return 0, so the caller
# acts. Usage: if todo item "detail"; then <act>; fi
todo() {
    if [ "$MODE" = check ]; then
        report "$1" todo "${2:-}"
        return 1
    fi
    return 0
}

require_tty() { [ -t 0 ] || die 2 "a prompt is needed but stdin is not a terminal"; }

# A free-text prompt. Usage: value=$(ask "question")
ask() {
    local answer=
    require_tty
    printf '%s: ' "$1" >&2
    read -r answer || die 1 "aborted"
    printf '%s\n' "$answer"
}

sha256_hex() {
    local out
    if command -v shasum >/dev/null 2>&1; then
        out=$(shasum -a 256 "$1") || die 2 "cannot hash $1"
    else
        out=$(sha256sum "$1") || die 2 "cannot hash $1"
    fi
    printf '%s\n' "${out%% *}"
}

# The DER SubjectPublicKeyInfo of the PEM at $1, written to $2: the base64 body is lines 2 and
# 3. Old macOS base64 spells -d as -D.
pq_der() {
    local body
    body=$(awk 'NR == 2 || NR == 3' "$1")
    printf '%s\n' "$body" | base64 -d >"$2" 2>/dev/null ||
        printf '%s\n' "$body" | base64 -D >"$2" 2>/dev/null || return 1
}

pq_der_hex() { od -An -v -tx1 "$1" | tr -d ' \n'; }

# The structural check release.sh applies: four lines (header, 64 base64 characters, 3 base64
# characters and '=', footer), a 50-byte DER whose hex starts with PQ_DER_PREFIX.
pq_pem_check() {
    local der=$WORK/der hex
    [ -s "$1" ] || return 1
    [ "$(awk 'END { print NR }' "$1")" = 4 ] || return 1
    [ "$(awk 'NR == 1' "$1")" = "$PEM_HEADER" ] || return 1
    [ "$(awk 'NR == 4' "$1")" = "$PEM_FOOTER" ] || return 1
    matches "$(awk 'NR == 2' "$1")" "$B64_LINE_RE" || return 1
    matches "$(awk 'NR == 3' "$1")" "$B64_TAIL_RE" || return 1
    pq_der "$1" "$der" || return 1
    hex=$(pq_der_hex "$der")
    [ "${#hex}" = "$PQ_DER_HEX_LEN" ] || return 1
    case "$hex" in
        "$PQ_DER_PREFIX"*) return 0 ;;
    esac
    return 1
}

# The key id of the PEM at $1: lowercase hex SHA-256 of its DER.
pq_key_id() {
    local der=$WORK/der
    pq_der "$1" "$der" || die 1 "cannot decode the public key in $1"
    sha256_hex "$der"
}

# A mutating gcloud call: print the exact command, run it, stop on a non-zero exit with
# gcloud's error on the terminal.
gcloud_do() {
    printf '+ gcloud %s\n' "$*" >&2
    gcloud "$@" || die 1 "gcloud $1 $2 $3 failed with the error above; nothing after it ran"
}

preflight() {
    [ "$(id -u)" != 0 ] || die 2 "do not run this script as root"
    if [ "$MODE" = run ]; then [ -t 0 ] || die 2 "run needs a terminal"; fi
    need git awk date mktemp od tr head grep base64 cp chmod
    if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1 || [ ! -d "$ALLOWLIST_PATH" ] || [ ! -f "$KEYS_FILE" ]; then
        die 2 "not inside a checkout of the release signing repository (a clone, or a consumer's submodule): $(pwd -P) has no $ALLOWLIST_PATH/ and $KEYS_FILE; in a consumer, cd into the submodule (for example release) first"
    fi
}

# ---------------------------------------------------------------------------------------------
# 1. tools

stage_tools() {
    local missing='' tool
    step "1. tools"
    for tool in gcloud gpg git; do
        if command -v "$tool" >/dev/null 2>&1; then
            ok "tool-$tool" "$(command -v "$tool")"
        else
            missing="$missing $tool"
        fi
    done
    [ -n "$missing" ] || return 0
    if [ "$MODE" = check ]; then
        report tools missing "${missing# }; see What you need in $DOC"
        return 1
    fi
    die 2 "missing required tool(s):$missing; see What you need in $DOC"
}

# ---------------------------------------------------------------------------------------------
# 2. auth

stage_auth() {
    local configured
    step "2. auth"
    ACCOUNT=$(gcloud auth list --filter=status:ACTIVE --format='value(account)' 2>/dev/null | head -n 1 || true)
    if [ -z "$ACCOUNT" ]; then
        if [ "$MODE" = check ]; then
            report gcloud-auth todo "no active account; run gcloud auth login"
            return 1
        fi
        die 2 "gcloud has no active account; run gcloud auth login first"
    fi
    ok gcloud-auth "$ACCOUNT"
    if [ -z "$KMS_PROJECT" ]; then
        configured=$(gcloud config get-value project 2>/dev/null || true)
        case "$configured" in
            '' | '(unset)') ;;
            *) KMS_PROJECT=$configured ;;
        esac
    fi
    if [ -z "$KMS_PROJECT" ]; then
        if [ "$MODE" = check ]; then
            report gcloud-project todo "set KMS_PROJECT, or gcloud config set project <project>"
            return 1
        fi
        die 2 "no project: set KMS_PROJECT, or gcloud config set project <project>"
    fi
    ok gcloud-project "$KMS_PROJECT"
}

# ---------------------------------------------------------------------------------------------
# 3. identity

# gpg holds a secret key or subkey with the sign capability under the primary key $1.
can_sign_with() {
    gpg --batch --with-colons --list-secret-keys "$1" 2>/dev/null |
        awk -F: '($1 == "sec" || $1 == "ssb") && $12 ~ /s/ { found = 1 } END { exit !found }'
}

# The allowlist file $1 lists $2 as a primary key fingerprint.
allowlist_holds() {
    gpg --batch --with-colons --show-keys "$1" 2>/dev/null |
        awk -F: -v fpr="$2" '$1 == "pub" { want = 1; next } $1 == "fpr" && want && $10 == fpr { found = 1 } { want = 0 } END { exit !found }'
}

stage_identity() {
    local asc
    step "3. identity"
    if [ -z "$HANDLE" ]; then HANDLE=$(git config github.user 2>/dev/null || true); fi
    if [ -z "$HANDLE" ]; then
        if [ "$MODE" = check ]; then
            report handle todo "set HANDLE to your GitHub login"
            return 1
        fi
        HANDLE=$(ask "Your GitHub login")
    fi
    matches "$HANDLE" "$HANDLE_RE" || die 2 "HANDLE '$HANDLE' is not a GitHub login"
    ok handle "@$HANDLE"
    [ -n "$KMS_KEY" ] || KMS_KEY=$HANDLE-slh-dsa
    PEMFILE=$ALLOWLIST_PATH/$HANDLE.pq.pem
    SIGFILE=$ALLOWLIST_PATH/$HANDLE.pq.pem.asc
    RAWFILE=$ALLOWLIST_PATH/$HANDLE.pq.raw
    asc=$ALLOWLIST_PATH/$HANDLE.asc
    if [ ! -f "$asc" ]; then
        if [ "$MODE" = check ]; then
            report allowlist-key todo "$asc missing; set up the OpenPGP key first (docs/yubikey-setup.md)"
            return 1
        fi
        die 1 "$asc missing: the OpenPGP key must be on the allowlist before its post-quantum key; see docs/yubikey-setup.md"
    fi
    if [ -z "$GPG_FPR" ]; then
        if [ "$MODE" = check ]; then
            report gpg-fpr todo "set GPG_FPR to the primary key fingerprint of your row in $KEYS_FILE"
            return 1
        fi
        GPG_FPR=$(ask "The primary key fingerprint of your allowlisted OpenPGP key (40 hex characters)")
    fi
    GPG_FPR=$(printf '%s' "$GPG_FPR" | tr -d ' ' | tr '[:lower:]' '[:upper:]')
    matches "$GPG_FPR" "$FPR_RE" || die 2 "GPG_FPR '$GPG_FPR' is not a 40-character hex fingerprint"
    allowlist_holds "$asc" "$GPG_FPR" || die 1 "$asc does not hold the primary key $GPG_FPR"
    ok allowlist-key "$asc holds $GPG_FPR"
    if can_sign_with "$GPG_FPR"; then
        ok gpg-key "gpg can sign with $GPG_FPR"
        return 0
    fi
    if [ "$MODE" = check ]; then
        report gpg-key todo "gpg has no signing-capable secret key for $GPG_FPR; plug in the YubiKey and run gpg --card-status"
        return 1
    fi
    die 1 "gpg has no signing-capable secret key for $GPG_FPR; plug in the YubiKey and run gpg --card-status"
}

# ---------------------------------------------------------------------------------------------
# 4. keyring

keyring_exists() {
    gcloud kms keyrings describe "$KMS_KEYRING" --project "$KMS_PROJECT" --location "$KMS_LOCATION" >/dev/null 2>&1
}

stage_keyring() {
    step "4. keyring"
    if keyring_exists; then
        ok keyring "$KMS_KEYRING in $KMS_LOCATION of $KMS_PROJECT"
        return 0
    fi
    if todo keyring "$KMS_KEYRING missing in $KMS_LOCATION of $KMS_PROJECT; run creates it"; then
        gcloud_do kms keyrings create "$KMS_KEYRING" --project "$KMS_PROJECT" --location "$KMS_LOCATION"
        keyring_exists || die 1 "key ring $KMS_KEYRING does not read back after its creation"
        info "created key ring $KMS_KEYRING in $KMS_LOCATION of $KMS_PROJECT"
    fi
}

# ---------------------------------------------------------------------------------------------
# 5. key

# Purpose, algorithm and protection level of KMS_KEY on one line; gcloud's errors go to a file.
key_describe() {
    gcloud kms keys describe "$KMS_KEY" --project "$KMS_PROJECT" --location "$KMS_LOCATION" --keyring "$KMS_KEYRING" \
        --format='value(purpose,versionTemplate.algorithm,versionTemplate.protectionLevel)' 2>"$WORK/describe.err"
}

# The read-back of a key this script accepts: the asymmetric sign purpose, the SLH-DSA-SHA2-128s
# algorithm and the software protection level, whatever separates the three fields.
key_as_expected() {
    case "$1" in
        *ASYMMETRIC_SIGN*PQ_SIGN_SLH_DSA_SHA2_128S*SOFTWARE*) return 0 ;;
    esac
    return 1
}

stage_key() {
    local got
    step "5. key"
    KEY_RESOURCE=projects/$KMS_PROJECT/locations/$KMS_LOCATION/keyRings/$KMS_KEYRING/cryptoKeys/$KMS_KEY
    VERSION_RESOURCE=$KEY_RESOURCE/cryptoKeyVersions/1
    if ! got=$(key_describe); then
        grep -q NOT_FOUND "$WORK/describe.err" || die 1 "cannot describe $KEY_RESOURCE: $(cat "$WORK/describe.err")"
        got=
    fi
    if [ -n "$got" ]; then
        if key_as_expected "$got"; then
            ok key "$KEY_RESOURCE ($KMS_ALGORITHM, protection level $KMS_PROTECTION)"
            return 0
        fi
        if [ "$MODE" = check ]; then
            report key todo "$KEY_RESOURCE exists with '$got', not $KMS_PURPOSE, $KMS_ALGORITHM, $KMS_PROTECTION; pick another KMS_KEY"
            return 0
        fi
        die 1 "$KEY_RESOURCE exists with purpose, algorithm and protection level '$got'; this script needs $KMS_PURPOSE, $KMS_ALGORITHM and $KMS_PROTECTION; pick another KMS_KEY"
    fi
    if todo key "$KEY_RESOURCE missing; run creates it with $KMS_ALGORITHM at protection level $KMS_PROTECTION"; then
        info "the algorithm flag value $KMS_ALGORITHM comes from the Cloud KMS documentation and is unverified on a real project; a gcloud error here means the flag or its value needs correcting in $DOC"
        gcloud_do kms keys create "$KMS_KEY" --project "$KMS_PROJECT" --location "$KMS_LOCATION" --keyring "$KMS_KEYRING" \
            --purpose "$KMS_PURPOSE" --default-algorithm "$KMS_ALGORITHM" --protection-level "$KMS_PROTECTION"
        got=$(key_describe || true)
        key_as_expected "$got" || die 1 "$KEY_RESOURCE reads back as '$got', not $KMS_PURPOSE, $KMS_ALGORITHM, $KMS_PROTECTION"
        info "created key $KEY_RESOURCE"
    fi
}

# ---------------------------------------------------------------------------------------------
# 6. iam

# The IAM member form of the active account.
account_member() {
    case "$ACCOUNT" in
        *.gserviceaccount.com) printf 'serviceAccount:%s\n' "$ACCOUNT" ;;
        *) printf 'user:%s\n' "$ACCOUNT" ;;
    esac
}

# The active account holds KMS_ROLE on the key.
signer_bound() {
    local members member
    member=$(account_member)
    members=$(gcloud kms keys get-iam-policy "$KMS_KEY" --project "$KMS_PROJECT" --location "$KMS_LOCATION" --keyring "$KMS_KEYRING" \
        --flatten='bindings[].members' --filter="bindings.role:$KMS_ROLE" --format='value(bindings.members)' 2>/dev/null) || return 1
    printf '%s\n' "$members" | grep -qx "$member"
}

stage_iam() {
    local member
    step "6. iam"
    member=$(account_member)
    if signer_bound; then
        ok iam "$member holds $KMS_ROLE on $KMS_KEY"
        return 0
    fi
    if todo iam "$member lacks $KMS_ROLE on $KMS_KEY; run grants it"; then
        gcloud_do kms keys add-iam-policy-binding "$KMS_KEY" --project "$KMS_PROJECT" --location "$KMS_LOCATION" --keyring "$KMS_KEYRING" \
            --member "$member" --role "$KMS_ROLE"
        signer_bound || die 1 "the binding of $KMS_ROLE for $member on $KMS_KEY does not read back"
        info "granted $KMS_ROLE on $KMS_KEY to $member, and to nobody else"
    fi
}

# ---------------------------------------------------------------------------------------------
# 7. audit

# The project policy carries a Cloud KMS audit configuration with both Data Access log types.
# gcloud prints the log types of an entry before its service line, so the flags are read at that line.
audit_logs_on() {
    local policy
    policy=$(gcloud projects get-iam-policy "$KMS_PROJECT" --format=json 2>/dev/null) || return 1
    printf '%s\n' "$policy" | awk '
        /"logType": *"DATA_READ"/ { r = 1; if (kms && w) found = 1 }
        /"logType": *"DATA_WRITE"/ { w = 1; if (kms && r) found = 1 }
        /"service":/ { kms = ($0 ~ /"cloudkms\.googleapis\.com"/); if (kms && r && w) found = 1; r = 0; w = 0 }
        END { exit !found }'
}

stage_audit() {
    step "7. audit"
    if audit_logs_on; then
        ok audit-logs "Data Access audit logs for Cloud KMS are configured on $KMS_PROJECT"
        return 0
    fi
    if [ "$MODE" = check ]; then
        report audit-logs todo "turn on Data Access audit logs for Cloud KMS on $KMS_PROJECT by hand (Audit logs in $DOC)"
        return 0
    fi
    warn "Data Access audit logs for Cloud KMS are not configured on $KMS_PROJECT"
    info "Turn them on by hand; the script does not change the project policy (Audit logs in $DOC):"
    info "  console: IAM & Admin > Audit Logs > Cloud Key Management Service (KMS) API: Data Read and Data Write"
    info "  gcloud: add an auditConfigs entry for cloudkms.googleapis.com with DATA_READ and DATA_WRITE to the"
    info "          policy from gcloud projects get-iam-policy $KMS_PROJECT and apply it with gcloud projects set-iam-policy"
}

# ---------------------------------------------------------------------------------------------
# 8. export

stage_export() {
    local out=$WORK/pub.out
    step "8. export"
    if [ -f "$PEMFILE" ] && pq_pem_check "$PEMFILE"; then
        ok public-key "$PEMFILE is an SLH-DSA-SHA2-128s public key"
        return 0
    fi
    if [ -f "$PEMFILE" ]; then
        if [ "$MODE" = check ]; then
            report public-key todo "$PEMFILE is not an SLH-DSA-SHA2-128s public key PEM; move it away"
            return 0
        fi
        die 1 "$PEMFILE exists but is not an SLH-DSA-SHA2-128s public key PEM (one PUBLIC KEY block, 50-byte DER starting with $PQ_DER_PREFIX); move it away and run again"
    fi
    if todo public-key "$PEMFILE missing; run exports version 1 of $KMS_KEY"; then
        gcloud_do kms keys versions get-public-key 1 --project "$KMS_PROJECT" --location "$KMS_LOCATION" --keyring "$KMS_KEYRING" \
            --key "$KMS_KEY" --output-file "$out"
        if ! pq_pem_check "$out"; then
            cp "$out" "$RAWFILE"
            chmod 644 "$RAWFILE"
            die 1 "the exported public key is not the expected SubjectPublicKeyInfo PEM (one PUBLIC KEY block, 50-byte DER starting with $PQ_DER_PREFIX); the raw output is kept at $RAWFILE for inspection, nothing was signed or staged; the export format for post-quantum keys is unverified on a real project, see Export the public key in $DOC"
        fi
        cp "$out" "$PEMFILE"
        chmod 644 "$PEMFILE"
        pq_pem_check "$PEMFILE" || die 1 "$PEMFILE does not read back as an SLH-DSA-SHA2-128s public key"
        info "public key written to $PEMFILE (Export the public key in $DOC)"
    fi
}

# ---------------------------------------------------------------------------------------------
# 9. binding

# SIGFILE is a good signature over PEMFILE by GPG_FPR, as the signing key or the primary key.
binding_ok() {
    gpg --batch --status-fd 1 --verify "$SIGFILE" "$PEMFILE" 2>/dev/null |
        awk -v fpr="$GPG_FPR" '$1 == "[GNUPG:]" && $2 == "VALIDSIG" && ($3 == fpr || $12 == fpr) { found = 1 } END { exit !found }'
}

stage_binding() {
    local sig=$WORK/binding.asc
    step "9. binding"
    if [ -f "$SIGFILE" ] && binding_ok; then
        ok binding "$SIGFILE verifies over $PEMFILE by $GPG_FPR"
        return 0
    fi
    if [ -f "$SIGFILE" ]; then
        if [ "$MODE" = check ]; then
            report binding todo "$SIGFILE does not verify over $PEMFILE by $GPG_FPR; move it away"
            return 0
        fi
        die 1 "$SIGFILE exists but does not verify over $PEMFILE by $GPG_FPR; move it away and run again"
    fi
    if todo binding "$SIGFILE missing; run signs $PEMFILE with $GPG_FPR (YubiKey plugged in, PIN and touch)"; then
        require_tty
        gpg --armor --detach-sign --local-user "$GPG_FPR" --output "$sig" "$PEMFILE" || die 1 "gpg --detach-sign with $GPG_FPR failed"
        cp "$sig" "$SIGFILE"
        chmod 644 "$SIGFILE"
        binding_ok || die 1 "$SIGFILE does not verify over $PEMFILE by $GPG_FPR"
        info "binding signature written to $SIGFILE (Binding signature in $DOC)"
    fi
}

# ---------------------------------------------------------------------------------------------
# 10. row

stage_row() {
    local today row branch
    step "10. row"
    KEYID=$(pq_key_id "$PEMFILE") || die 1 "cannot compute the key id of $PEMFILE"
    today=$(date +%Y-%m-%d)
    # Holder, algorithm, key id, custody, added, status: the columns of the post-quantum table
    # in KEYS.md. The custody is the key version the signatures come from.
    row="| @$HANDLE | SLH-DSA-SHA2-128s | $KEYID | Cloud KMS $VERSION_RESOURCE | $today | active |"
    if grep -qF -- "$KEYID" "$KEYS_FILE"; then
        ok keys-row "$KEYS_FILE row carries $KEYID"
    elif [ "$MODE" = check ]; then
        report keys-row todo "$KEYS_FILE row for @$HANDLE with key id $KEYID"
    else
        printf 'Add this row to the post-quantum keys table in %s:\n%s\n' "$KEYS_FILE" "$row"
    fi
    [ "$MODE" = run ] || return 0
    branch=$(git rev-parse --abbrev-ref HEAD)
    if [ "$branch" = main ] || [ "$branch" = HEAD ]; then
        warn "you are on '$branch'; create a branch before committing (git switch -c add-$HANDLE-pq-key)"
    fi
    git add -- "$PEMFILE" "$SIGFILE"
    STAGED="$PEMFILE $SIGFILE"
    git diff --cached --stat
    printf 'Key id for the reviewer to confirm with you over a call: %s\n' "$KEYID"
    printf 'The script never commits or pushes. When ready, add the row to %s, then:\n' "$KEYS_FILE"
    printf '  git add %s\n' "$KEYS_FILE"
    printf '  git commit -m "chore(release): add @%s'"'"'s post-quantum signing key"\n' "$HANDLE"
    printf '  git push -u origin %s\n' "$branch"
    printf '  gh pr create --title "chore(release): add @%s'"'"'s post-quantum signing key"\n' "$HANDLE"
    printf 'Ask a maintainer other than you to review it (The pull request in %s).\n' "$DOC"
}

summary() {
    printf '\nCloud KMS post-quantum signing setup complete\n'
    printf '  key              %s (%s, protection level %s, never leaves Cloud KMS)\n' "$VERSION_RESOURCE" "$KMS_ALGORITHM" "$KMS_PROTECTION"
    printf '  signer           user:%s (%s)\n' "$ACCOUNT" "$KMS_ROLE"
    printf '  public key       %s (key id %s)\n' "$PEMFILE" "$KEYID"
    printf '  binding          %s by %s\n' "$SIGFILE" "$GPG_FPR"
    if [ -n "$STAGED" ]; then printf '  staged           %s\n' "$STAGED"; fi
    printf 'Reminders (sections of %s):\n' "$DOC"
    printf '  - turn on Data Access audit logs for Cloud KMS on %s if the audit step reported them missing (Audit logs)\n' "$KMS_PROJECT"
    printf '  - open one pull request with the two files and the row, reviewed by someone other than you (The pull request)\n'
    printf '  - to revoke the key: gcloud kms keys versions disable 1 --key %s --keyring %s --location %s --project %s, set the row to revoked and delete both files in one pull request (Rotation and revocation)\n' "$KMS_KEY" "$KMS_KEYRING" "$KMS_LOCATION" "$KMS_PROJECT"
}

# ---------------------------------------------------------------------------------------------
# Setup and dispatch

usage() {
    local text="usage: ./kms-setup.sh check | run | help, from a checkout of this repository

  check   report what is already set up, without changing anything
  run     set up the post-quantum release signing key in Cloud KMS, asking only for what is missing
  help    print this text

Inputs: HANDLE, GPG_FPR, KMS_PROJECT, KMS_LOCATION, KMS_KEYRING and KMS_KEY in the environment;
see the header of this file. Runbook: $DOC. See the header for the flow, the exit codes and
the security rules."
    if [ "${1:-2}" = 0 ]; then printf '%s\n' "$text"; else printf '%s\n' "$text" >&2; fi
    exit "${1:-2}"
}

cleanup() {
    # WORK holds the exported public key, its DER and the binding signature before they are
    # copied into the checkout; nothing secret.
    if [ -n "$WORK" ]; then rm -rf "$WORK"; fi
}

setup() {
    local top
    need git awk
    top=$(git rev-parse --show-toplevel 2>/dev/null) || die 2 "not inside a git checkout"
    cd "$top"
    WORK=$(mktemp -d "${TMPDIR:-/tmp}/tn-kms.XXXXXX") || die 2 "mktemp failed"
    trap cleanup EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
}

cmd_check() {
    stage_tools || return 0
    stage_auth || return 0
    stage_identity || return 0
    stage_keyring
    stage_key
    stage_iam
    stage_audit
    stage_export
    if [ -f "$PEMFILE" ] && pq_pem_check "$PEMFILE"; then
        stage_binding
        stage_row
    else
        report binding todo "after the public key is exported"
        report keys-row todo "after the public key is exported"
    fi
}

cmd_run() {
    stage_tools
    stage_auth
    stage_identity
    stage_keyring
    stage_key
    stage_iam
    stage_audit
    stage_export
    stage_binding
    stage_row
    summary
}

main() {
    [ $# -eq 1 ] || usage
    case "$1" in
        check | run) MODE=$1 ;;
        help | -h | --help) usage 0 ;;
        *) usage ;;
    esac
    setup
    preflight
    if [ "$MODE" = check ]; then cmd_check; else cmd_run; fi
}

# Sourcing the file (tests) defines the functions without running anything.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    main "$@"
fi
