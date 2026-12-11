#!/usr/bin/env bash
set -euo pipefail

REPO="${1:-tohbobo51/APK-WARUNGFT}"
KEY_ALIAS="chat-warungft-release"
KEYSTORE_DIR="${HOME}/.android"
KEYSTORE_PATH="${KEYSTORE_DIR}/chat-warungft-release.jks"
CREDENTIALS_PATH="${KEYSTORE_PATH}.credentials"

command -v keytool >/dev/null || { echo "Java keytool tidak ditemukan. Pasang JDK terlebih dahulu." >&2; exit 1; }
command -v openssl >/dev/null || { echo "openssl tidak ditemukan." >&2; exit 1; }
command -v gh >/dev/null || { echo "GitHub CLI (gh) tidak ditemukan." >&2; exit 1; }
gh auth status >/dev/null 2>&1 || { echo "Login GitHub CLI terlebih dahulu: gh auth login" >&2; exit 1; }

mkdir -p "$KEYSTORE_DIR"
chmod 700 "$KEYSTORE_DIR"
if [[ -e "$KEYSTORE_PATH" ]]; then
  if [[ ! -f "$CREDENTIALS_PATH" ]]; then
    echo "Keystore ada tetapi file password lokalnya tidak ditemukan: $CREDENTIALS_PATH" >&2
    echo "Tidak membuat key baru agar key rilis yang lama tidak tertimpa. Pulihkan key/password yang benar terlebih dahulu." >&2
    exit 1
  fi
  # File ini dibuat oleh skrip sendiri dan hanya bisa dibaca oleh pemilik (mode 600).
  source "$CREDENTIALS_PATH"
else
  STORE_PASSWORD="$(openssl rand -hex 32)"
  KEY_PASSWORD="$STORE_PASSWORD"
  umask 077
  printf 'STORE_PASSWORD=%q\nKEY_PASSWORD=%q\nKEY_ALIAS=%q\n' "$STORE_PASSWORD" "$KEY_PASSWORD" "$KEY_ALIAS" > "$CREDENTIALS_PATH"
  chmod 600 "$CREDENTIALS_PATH"
  keytool -genkeypair -v \
    -keystore "$KEYSTORE_PATH" \
    -storetype JKS \
    -storepass "$STORE_PASSWORD" \
    -keypass "$KEY_PASSWORD" \
    -alias "$KEY_ALIAS" \
    -keyalg RSA -keysize 3072 -validity 10000 \
    -dname "CN=Chat WarungFT, OU=Android, O=WarungFT, L=Jakarta, ST=DKI Jakarta, C=ID" \
    -noprompt >/dev/null 2>&1
  chmod 600 "$KEYSTORE_PATH"
fi

set -o pipefail
base64 "$KEYSTORE_PATH" | tr -d '\n' | gh secret set ANDROID_KEYSTORE_BASE64 --repo "$REPO"
printf '%s' "$STORE_PASSWORD" | gh secret set ANDROID_KEYSTORE_PASSWORD --repo "$REPO"
printf '%s' "$KEY_ALIAS" | gh secret set ANDROID_KEY_ALIAS --repo "$REPO"
printf '%s' "$KEY_PASSWORD" | gh secret set ANDROID_KEY_PASSWORD --repo "$REPO"

unset STORE_PASSWORD KEY_PASSWORD
if gh workflow run android-apk.yml --repo "$REPO"; then
  echo "Signing secrets tersimpan dan workflow build Chat WarungFT sudah dijalankan."
else
  echo "Signing secrets tersimpan. Jalankan workflow Build APK (Android) secara manual dari tab Actions." >&2
fi
echo "Cadangkan kedua file privat ini di tempat aman: $KEYSTORE_PATH dan $CREDENTIALS_PATH"
echo "Jangan commit/kirim keduanya. Kehilangan key berarti build berikutnya tidak dapat memperbarui instalasi."
echo "Jika APK lama ditandatangani key runner sementara, APK lama perlu di-uninstall sekali; setelahnya update dapat langsung dipasang."
