#!/usr/bin/env bash
set -euo pipefail

NAME="${SESSIONPET_SIGN_IDENTITY:-SessionPet Self-Signed}"
DIR="$HOME/.config/sessionpet"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
KEY="$DIR/signing.key"
CRT="$DIR/signing.crt"
P12="$DIR/signing.p12"
PASS_FILE="$DIR/signing.p12.pass"

if security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1; then
    echo "이미 있음: 로그인 키체인에 \"$NAME\" 인증서가 있습니다. 건너뜁니다."
    exit 0
fi

mkdir -p "$DIR"
chmod 700 "$DIR"
umask 077

if [ ! -f "$PASS_FILE" ]; then
    openssl rand -base64 24 | tr -d '\n' > "$PASS_FILE"
fi
chmod 600 "$PASS_FILE"

CNF="$(mktemp -t sessionpet-sign-cnf)"
trap 'rm -f "$CNF"' EXIT
cat > "$CNF" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
CNF

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -sha256 \
    -keyout "$KEY" -out "$CRT" -config "$CNF"
chmod 600 "$KEY" "$CRT"

openssl pkcs12 -export -certpbe PBE-SHA1-3DES -keypbe PBE-SHA1-3DES -macalg sha1 -inkey "$KEY" -in "$CRT" -name "$NAME" \
    -out "$P12" -passout "file:$PASS_FILE"
chmod 600 "$P12"

security import "$P12" -k "$KEYCHAIN" -P "$(cat "$PASS_FILE")" -T /usr/bin/codesign
echo "만들었음: \"$NAME\" (유효 10년). 키와 p12는 $DIR 에 있습니다."
