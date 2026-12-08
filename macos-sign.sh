#!/usr/bin/env bash
# Signs the macOS plugin with FrodeSolheim's Developer ID and notarizes it, as FS-UAE's macOS dist
# is (od-fs/build/dist/assemble.sh and macos/signing-keychain in FrodeSolheim/fs-uae). The signed
# FS-UAE app runs with the hardened runtime and library validation, so it loads only plugins signed
# with its own Team ID. A library cannot be stapled; Gatekeeper finds its notarization online.
#
# The same in fs-uae-plugin-qemu-uae, fs-uae-plugin-capsimg and fs-uae-plugin-floppybridge (and so
# are check.sh and package.sh).
set -euo pipefail

usage() {
    cat <<EOF
Usage: $0 PLUGIN

Signs PLUGIN in place and notarizes it.

Environment:
  MACOS_SIGNING               auto (the default): sign when the credentials below are there,
                              otherwise warn and leave the plugin unsigned. required: fail
                              without them. off: do nothing.
  MACOS_CERTIFICATE_P12       The Developer ID Application certificate with its private key, a
                              .p12 file in base64, put in a temporary keychain. Without it, the
                              identity is looked for in the user's keychains (on a Mac that has
                              it in the login keychain).
  MACOS_CERTIFICATE_PASSWORD  The .p12 file's password.
  NOTARYTOOL_APPLE_ID, NOTARYTOOL_PASSWORD, NOTARYTOOL_TEAM_ID
                              The notarytool credentials; NOTARYTOOL_TEAM_ID is also the
                              certificate's team.
  NOTARIZATION_LOG            Where the notary service's log goes. Default:
                              notarization-log.json in the current directory.

The secrets and the keychain's password are never printed.
EOF
}

die() {
    echo "error: $*" >&2
    exit 1
}

warn() {
    echo "warning: $*" >&2
    if [[ "${GITHUB_ACTIONS:-}" == "true" ]]; then
        echo "::warning::$*"
    fi
}

[[ $# -eq 1 && "$1" != -* ]] || { usage >&2; exit 2; }
plugin="$1"
[[ -f "${plugin}" ]] || die "no such file: ${plugin}"
[[ "$(uname -s)" == "Darwin" ]] || die "signing needs macOS"

mode="${MACOS_SIGNING:-auto}"
case "${mode}" in
    auto|required) ;;
    off)
        echo "Not signing ${plugin} (MACOS_SIGNING=off)"
        exit 0
        ;;
    *) die "MACOS_SIGNING must be auto, required or off, not ${mode}" ;;
esac

missing=""
for name in NOTARYTOOL_APPLE_ID NOTARYTOOL_PASSWORD NOTARYTOOL_TEAM_ID; do
    [[ -n "${!name:-}" ]] || missing+=" ${name}"
done
if [[ -n "${MACOS_CERTIFICATE_P12:-}" && -z "${MACOS_CERTIFICATE_PASSWORD:-}" ]]; then
    missing+=" MACOS_CERTIFICATE_PASSWORD"
fi
identity="Developer ID Application: Frode Solheim (${NOTARYTOOL_TEAM_ID:-})"
if [[ -z "${missing}" && -z "${MACOS_CERTIFICATE_P12:-}" ]] &&
   ! security find-identity -v -p codesigning | grep -qF "\"${identity}\""; then
    missing+=" MACOS_CERTIFICATE_P12 (or the identity \"${identity}\" in a keychain)"
fi
if [[ -n "${missing}" ]]; then
    [[ "${mode}" != "required" ]] ||
        die "cannot sign ${plugin} (MACOS_SIGNING=required); missing:${missing}"
    warn "The macOS plugin is not signed or notarized; missing:${missing}"
    exit 0
fi

keychain=""
work_dir="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/plugin-signing.XXXXXX")"
cleanup() {
    if [[ -n "${keychain}" ]]; then
        security delete-keychain "${keychain}" || true
    fi
    rm -rf "${work_dir}"
}
trap cleanup EXIT

# The certificate in a temporary keychain of its own, first in the search list (codesign finds the
# certificate chain there), with a random password.
if [[ -n "${MACOS_CERTIFICATE_P12:-}" ]]; then
    umask 077
    p12="${work_dir}/certificate.p12"
    if ! printf '%s' "${MACOS_CERTIFICATE_P12}" | tr -d ' \t\r\n' | base64 --decode > "${p12}" ||
       [[ ! -s "${p12}" ]]; then
        die "MACOS_CERTIFICATE_P12 is not a .p12 file in base64"
    fi
    keychain="${work_dir}/signing.keychain-db"
    password="$(od -An -N24 -tx1 /dev/urandom | tr -d ' \n')"
    security create-keychain -p "${password}" "${keychain}"
    security set-keychain-settings -lut 21600 "${keychain}"
    security unlock-keychain -p "${password}" "${keychain}"
    security import "${p12}" -k "${keychain}" -f pkcs12 -P "${MACOS_CERTIFICATE_PASSWORD}" \
        -T /usr/bin/codesign -T /usr/bin/security
    # Lets codesign use the private key without a prompt (which would wait forever in CI).
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "${password}" \
        "${keychain}" > /dev/null
    rm -f "${p12}"
    keychains=("${keychain}")
    while IFS= read -r line; do
        line="$(echo "${line}" | sed 's/^ *"//; s/" *$//')"
        [[ -z "${line}" ]] || keychains+=("${line}")
    done < <(security list-keychains -d user)
    security list-keychains -d user -s "${keychains[@]}"
    security find-identity -v -p codesigning "${keychain}" | grep -qF "\"${identity}\"" ||
        die "the certificate in MACOS_CERTIFICATE_P12 is not a valid \"${identity}\"" \
            "(NOTARYTOOL_TEAM_ID must be the certificate's team)"
fi

codesign --force --timestamp --sign "${identity}" ${keychain:+--keychain "${keychain}"} \
    "${plugin}"
codesign --verify --strict --verbose=2 "${plugin}"

# The notary service takes a zip file, a disk image or a package, not a bare library. Submit with
# JSON output, so that the log below is fetched for this submission. A rejected submission may make
# notarytool exit with an error, so carry on and fetch the log first.
zip="${work_dir}/$(basename "${plugin}").zip"
ditto -c -k --keepParent "${plugin}" "${zip}"
notary_json="$(xcrun notarytool submit --apple-id "${NOTARYTOOL_APPLE_ID}" \
    --password "${NOTARYTOOL_PASSWORD}" --team-id "${NOTARYTOOL_TEAM_ID}" \
    --wait --output-format json "${zip}")" || true
echo "${notary_json}"

# A field from the notarytool JSON output (the last line that is a JSON object).
notary_field() {
    printf '%s\n' "${notary_json}" | python3 -c '
import json, sys
for line in reversed(sys.stdin.read().splitlines()):
    try:
        data = json.loads(line)
    except ValueError:
        continue
    if isinstance(data, dict):
        print(data.get(sys.argv[1], ""))
        break
' "$1"
}

notary_id="$(notary_field id)"
notary_status="$(notary_field status)"
[[ -n "${notary_id}" ]] || die "notarization failed: no submission ID in the notarytool output"
echo "Notarization submission ${notary_id}: ${notary_status}"
log="${NOTARIZATION_LOG:-notarization-log.json}"
xcrun notarytool log "${notary_id}" --apple-id "${NOTARYTOOL_APPLE_ID}" \
    --password "${NOTARYTOOL_PASSWORD}" --team-id "${NOTARYTOOL_TEAM_ID}" "${log}" || true
[[ "${notary_status}" == "Accepted" ]] || die "notarization failed (${notary_status}), see ${log}"
echo "Signed and notarized ${plugin}"
