#!/usr/bin/env bash
set -euo pipefail

CERT_NAME="${1:-UMic Dev}"

if security find-identity -v -p codesigning 2>/dev/null | grep -q "\"${CERT_NAME}\""; then
  echo "✅ Code-signing certificate '${CERT_NAME}' already exists in your keychain."
  security find-identity -v -p codesigning | grep "\"${CERT_NAME}\""
  exit 0
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

cat > "${TMP_DIR}/cert.cfg" <<EOF
[ req ]
default_bits       = 2048
distinguished_name = req_dn
x509_extensions    = codesign_ext
prompt             = no

[ req_dn ]
CN = ${CERT_NAME}

[ codesign_ext ]
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
basicConstraints = critical, CA:false
subjectKeyIdentifier = hash
EOF

echo "🔐 Generating local self-signed code-signing certificate '${CERT_NAME}'..."
openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout "${TMP_DIR}/key.pem" \
  -out "${TMP_DIR}/cert.pem" \
  -days 3650 \
  -config "${TMP_DIR}/cert.cfg" >/dev/null 2>&1

openssl pkcs12 -export \
  -out "${TMP_DIR}/cert.p12" \
  -inkey "${TMP_DIR}/key.pem" \
  -in "${TMP_DIR}/cert.pem" \
  -passout pass:umic-local-dev \
  -legacy >/dev/null 2>&1 || \
openssl pkcs12 -export \
  -out "${TMP_DIR}/cert.p12" \
  -inkey "${TMP_DIR}/key.pem" \
  -in "${TMP_DIR}/cert.pem" \
  -passout pass:umic-local-dev >/dev/null 2>&1

LOGIN_KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"

echo "📥 Importing '${CERT_NAME}' into login keychain..."
security import "${TMP_DIR}/cert.p12" \
  -k "${LOGIN_KEYCHAIN}" \
  -P "umic-local-dev" \
  -T /usr/bin/codesign \
  -T /usr/bin/security

echo "🛡️  Marking '${CERT_NAME}' as trusted for Code Signing (macOS may prompt for your login password)..."
if security add-trusted-cert -r trustRoot -p codeSign -k "${LOGIN_KEYCHAIN}" "${TMP_DIR}/cert.pem" 2>/dev/null; then
  echo "✅ Certificate '${CERT_NAME}' created and trusted!"
else
  echo "⚠️  Certificate imported, but trust requires interactive approval:"
  echo "   1. Open 'Keychain Access' → 'login' → Certificates → double-click '${CERT_NAME}'"
  echo "   2. Expand 'Trust' → set 'Code Signing' to 'Always Trust'"
fi

echo ""
echo "Current code-signing identities:"
security find-identity -v -p codesigning
