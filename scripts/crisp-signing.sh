#!/bin/bash
# Crisp's own code-signing identity, "Crisp Code Signing": a self-signed certificate and its key in the login
# keychain, made on this Mac (the welcome's Set Up step, or Advanced Settings > App Signing). A Crisp signed with it
# keeps the same designated requirement (its identifier and this certificate) from one build to the next, so macOS
# keeps its Accessibility permission, which the brightness keys need; an ad-hoc signature is new with every build,
# and macOS forgets the permission. No personal details in it, no Apple account. Adapted from NX Library's
# nx-signing.sh. Shipped in Crisp.app/Contents/Resources; release.sh and dev.sh sign with it when it is there.
#
#   crisp-signing.sh status [keychain]              its SHA-1 (exit 1 when there is none)
#   crisp-signing.sh setup [keychain [password]]    makes it (once; exit 0 when it is there already). With the
#                                                   keychain's password (a test keychain) codesign may use the key
#                                                   at once; without, macOS asks once, at the first signing
#   crisp-signing.sh sign <Crisp.app> [keychain]    signs crispctl, then the app, keeping the app's entitlements
#   crisp-signing.sh remove [keychain]              deletes it (and its key)
#
# Key material never leaves the private temporary folder setup makes, deleted at once.
set -euo pipefail
NAME="Crisp Code Signing"
cmd=${1:-}; shift || true

sign_id() {   # from every code-signing identity: a self-signed certificate is not "valid" for that, and needn't be
  security find-identity -p codesigning ${1:+"$1"} 2> /dev/null | awk -v n="\"$NAME\"" 'index($0, n) { print $2; exit }'
}

case "$cmd" in
status)
  i=$(sign_id "${1:-}"); [ -n "$i" ] || exit 1; echo "$i" ;;
setup)
  kc=${1:-$(security login-keychain | sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//')}
  if [ -n "$(sign_id "$kc")" ]; then echo "already set up"; exit 0; fi
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/crispsign.XXXXXX"); chmod 700 "$tmp"
  trap 'rm -rf "$tmp"' EXIT
  cat > "$tmp/req.cnf" << EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF
  ( umask 077
    /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 3650 -config "$tmp/req.cnf" \
      -keyout "$tmp/key.pem" -out "$tmp/cert.pem" > /dev/null 2>&1
    pw=$(/usr/bin/openssl rand -hex 24)   # (the bundle's password, only for the import a moment later)
    /usr/bin/openssl pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" -name "$NAME" \
      -passout "pass:$pw" -out "$tmp/id.p12" > /dev/null 2>&1
    rm -f "$tmp/key.pem"
    security import "$tmp/id.p12" -k "$kc" -f pkcs12 -P "$pw" -T /usr/bin/codesign > /dev/null )
  if [ -n "${2:-}" ]; then security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$2" "$kc" > /dev/null 2>&1; fi
  i=$(sign_id "$kc"); [ -n "$i" ] || { echo "the identity was not made" >&2; exit 1; }
  echo "set up: $i" ;;
sign)
  app=${1:?usage: crisp-signing.sh sign <Crisp.app> [keychain]}; kc=${2:-}
  [ -x "$app/Contents/MacOS/Crisp" ] || { echo "not Crisp.app: $app" >&2; exit 1; }
  i=$(sign_id "$kc"); [ -n "$i" ] || { echo "no $NAME identity: set it up first" >&2; exit 1; }
  kcargs=(); [ -n "$kc" ] && kcargs=(--keychain "$kc")
  xattr -cr "$app"
  # crispctl on its own first, then the app WITHOUT --deep, so the app's entitlements stay off the nested tool.
  if [ -f "$app/Contents/MacOS/crispctl" ]; then
    /usr/bin/codesign --force --sign "$i" ${kcargs[@]+"${kcargs[@]}"} "$app/Contents/MacOS/crispctl"
  fi
  /usr/bin/codesign --force --sign "$i" ${kcargs[@]+"${kcargs[@]}"} --preserve-metadata=entitlements "$app"
  /usr/bin/codesign --verify --strict "$app"
  echo "signed: $app" ;;
remove)
  kc=${1:-}
  n=0; while i=$(sign_id "$kc") && [ -n "$i" ] && [ $n -lt 5 ]; do security delete-identity -Z "$i" ${kc:+"$kc"} > /dev/null; n=$((n + 1)); done
  [ -z "$(sign_id "$kc")" ] && echo "removed" ;;
*) sed -n '9,13p' "$0" >&2; exit 2 ;;
esac
