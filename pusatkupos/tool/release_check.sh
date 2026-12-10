#!/usr/bin/env bash
# Pemeriksaan sebelum membuat build rilis Play Store.
# Pakai dari folder pusatkupos:  bash tool/release_check.sh [berkas-env]
# Keluar dengan kode 1 bila ada syarat rilis yang belum terpenuhi.
set -u
cd "$(dirname "$0")/.."

ENV_FILE="${1:-.env}"
fail=0
warn=0
ok()   { printf '  [OK]    %s\n' "$1"; }
bad()  { printf '  [GAGAL] %s\n' "$1"; fail=1; }
note() { printf '  [CEK]   %s\n' "$1"; warn=1; }

value() {
  # Nilai terakhir KEY=... dari berkas env, tanpa tanda kutip.
  grep -E "^$1=" "$ENV_FILE" 2>/dev/null | tail -n1 | cut -d= -f2- \
    | sed -e 's/^"//' -e 's/"$//' -e "s/^'//" -e "s/'$//"
}

echo "Konfigurasi build ($ENV_FILE)"
if [ ! -f "$ENV_FILE" ]; then
  bad "$ENV_FILE tidak ada. Salin .env.example lalu isi nilainya."
else
  key="$(value PUSATKU_LICENSE_PUBLIC_KEY)"
  if [ -z "$key" ] || [[ "$key" == ganti-* ]]; then
    bad "PUSATKU_LICENSE_PUBLIC_KEY masih kosong/contoh (premium tidak bisa diverifikasi)."
  else
    ok "Kunci publik lisensi terisi."
  fi
  url="$(value PUSATKU_SERVICE_URL)"
  if [ -z "$url" ]; then
    note "PUSATKU_SERVICE_URL kosong: login Google, sinkronisasi, arsip, dan akun karyawan nonaktif."
  elif [[ "$url" != https://* ]]; then
    bad "PUSATKU_SERVICE_URL harus https:// untuk rilis ($url)."
  else
    ok "Alamat relay memakai https."
  fi
  if [ -z "$(value PUSATKU_GOOGLE_CLIENT_ID)" ]; then
    note "PUSATKU_GOOGLE_CLIENT_ID kosong: tombol Masuk dengan Google tidak bisa dipakai."
  else
    ok "Google Client ID terisi."
  fi
  privacy="$(value PUSATKU_PRIVACY_URL)"
  if [[ "$privacy" != https://* ]]; then
    bad "PUSATKU_PRIVACY_URL wajib https:// (syarat Play Store)."
  else
    ok "Tautan kebijakan privasi terisi."
  fi
  if grep -qE '^PUSATKU_DUMMY_SEED=(1|true)' "$ENV_FILE"; then
    bad "PUSATKU_DUMMY_SEED aktif di $ENV_FILE. Hapus untuk rilis."
  fi
fi

echo "Penandatanganan Android"
if [ -f android/key.properties ]; then
  store="$(grep -E '^storeFile=' android/key.properties | cut -d= -f2-)"
  if [ -n "$store" ] && { [ -f "android/app/$store" ] || [ -f "$store" ]; }; then
    ok "key.properties dan keystore ditemukan."
  else
    bad "storeFile di android/key.properties tidak ditemukan ($store)."
  fi
else
  bad "android/key.properties belum ada (build rilis akan ditolak)."
fi

echo "Identitas aplikasi"
icon=android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png
template="${FLUTTER_ROOT:-$HOME/flutter}/packages/flutter_tools/templates/app/android.tmpl/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png"
if [ -f "$template" ] && cmp -s "$icon" "$template"; then
  bad "Ikon aplikasi masih ikon bawaan Flutter."
else
  ok "Ikon aplikasi sudah diganti."
fi
app_id="$(grep -E 'applicationId *=' android/app/build.gradle.kts | head -n1 | sed -E 's/.*"(.*)".*/\1/')"
note "applicationId = $app_id (tidak bisa diganti setelah unggahan pertama)."
version="$(grep -E '^version:' pubspec.yaml | awk '{print $2}')"
note "Versi pubspec = $version (naikkan angka setelah + untuk tiap unggahan)."

echo
if [ "$fail" -ne 0 ]; then
  echo "BELUM SIAP RILIS: perbaiki butir [GAGAL] di atas."
  exit 1
fi
if [ "$warn" -ne 0 ]; then
  echo "Siap dibuild. Tinjau butir [CEK] di atas."
else
  echo "Siap dibuild."
fi
