#!/bin/bash
# Makes a self-signed code-signing certificate, "Trouve Local Signing", in your login
# keychain, for build.sh. Run it once. It's for this Mac only: it isn't trusted by other Macs
# and isn't used for notarization. To remove it: Keychain Access ▸ login ▸ My Certificates.
set -euo pipefail
NAME="Trouve Local Signing"

if security find-identity -p codesigning 2>/dev/null | grep -qF "\"$NAME\""; then
    echo "\"$NAME\" is already in your keychain."
    exit 0
fi

if security find-identity -p codesigning 2>/dev/null | grep -qF '"Trouver Local Signing"'; then
    echo "\"Trouver Local Signing\" (from the app's old name) is in your keychain: build.sh uses it."
    exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cat > "$WORK/cert.cnf" <<CNF
[ req ]
distinguished_name = dn
x509_extensions = ext
prompt = no
[ dn ]
CN = $NAME
[ ext ]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$WORK/cert.cnf" \
    -keyout "$WORK/key.pem" -out "$WORK/cert.pem" 2>/dev/null
PASS="$(openssl rand -hex 16)"
# -legacy: the key format macOS's keychain can read (OpenSSL 3); LibreSSL doesn't know it.
openssl pkcs12 -export -legacy -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "$NAME" \
    -out "$WORK/cert.p12" -passout "pass:$PASS" 2>/dev/null \
  || openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "$NAME" \
    -out "$WORK/cert.p12" -passout "pass:$PASS"
# -T: codesign may use the key without asking each time.
security import "$WORK/cert.p12" -k "$HOME/Library/Keychains/login.keychain-db" \
    -P "$PASS" -T /usr/bin/codesign
echo "Made \"$NAME\". build.sh signs with it from now on."
