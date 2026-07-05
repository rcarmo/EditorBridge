#!/usr/bin/env bash
set -euo pipefail

IDENTITY_NAME="${1:-EditorBridge Local Code Signing}"
KEYCHAIN="${KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"
WORKDIR="$(mktemp -d)"
P12_PASSWORD="editorbridge-local"

cleanup() {
  rm -rf "$WORKDIR"
}
trap cleanup EXIT

if security find-certificate -c "$IDENTITY_NAME" "$KEYCHAIN" >/dev/null 2>&1; then
  echo "$IDENTITY_NAME"
  exit 0
fi

cat > "$WORKDIR/openssl.cnf" <<EOF
[ req ]
default_bits = 2048
prompt = no
default_md = sha256
distinguished_name = dn
x509_extensions = codesign_ext

[ dn ]
CN = $IDENTITY_NAME
O = EditorBridge Local Development

[ codesign_ext ]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF

openssl req \
  -new \
  -newkey rsa:2048 \
  -nodes \
  -keyout "$WORKDIR/identity.key" \
  -x509 \
  -days 3650 \
  -out "$WORKDIR/identity.crt" \
  -config "$WORKDIR/openssl.cnf"

openssl pkcs12 \
  -export \
  -legacy \
  -inkey "$WORKDIR/identity.key" \
  -in "$WORKDIR/identity.crt" \
  -out "$WORKDIR/identity.p12" \
  -name "$IDENTITY_NAME" \
  -passout "pass:$P12_PASSWORD"

security import "$WORKDIR/identity.p12" \
  -k "$KEYCHAIN" \
  -P "$P12_PASSWORD" \
  -T /usr/bin/codesign

echo "$IDENTITY_NAME"
