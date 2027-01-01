#!/usr/bin/env bash
# Create the local code-signing certificate that build-app.sh falls back to, once per Mac.
# Its stable signature keeps privacy permissions across Myteam builds. It has no Team ID, so the
# login keychain still asks again after each build; build-app.sh prefers an Apple Development
# identity (Xcode → Settings → Accounts, any free Apple account) when this Mac has one.
set -euo pipefail
name="Myteam Local Signing"
keychain="$HOME/Library/Keychains/login.keychain-db"
if security find-certificate -c "$name" "$keychain" >/dev/null 2>&1; then
  echo "已有签名证书：$name"
  exit 0
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
chmod 700 "$work"
cat > "$work/cert.cnf" <<CONF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $name
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CONF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$work/cert.cnf" \
  -keyout "$work/key.pem" -out "$work/cert.pem" 2>/dev/null
pass=$(/usr/bin/openssl rand -hex 16)
/usr/bin/openssl pkcs12 -export -inkey "$work/key.pem" -in "$work/cert.pem" -name "$name" \
  -out "$work/id.p12" -passout "pass:$pass"
security import "$work/id.p12" -k "$keychain" -P "$pass" -T /usr/bin/codesign >/dev/null
echo "已创建签名证书：$name"
