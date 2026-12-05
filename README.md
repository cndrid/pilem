# Pilem

Aplikasi desktop Windows untuk mencari, memutar, dan mengunduh film/serial —
klon GUI (clean-room) dari MovieBox-TUI. Flutter + Riverpod + Drift (SQLite
lokal) + media_kit (libmpv internal). Tanpa akun, tanpa cloud.

## Menjalankan

```powershell
flutter pub get
flutter run -d windows
```

## Kunci HMAC MovieBox

Provider MovieBox menandatangani tiap request (HMAC-MD5). Materi kunci
**TIDAK** ada di repo ini dan tidak boleh di-hardcode ke kode mana pun.

- Aplikasi membaca kunci dari variabel lingkungan runtime
  `MOVIEBOX_HMAC_KEY_HEX` (hex lowercase) — lihat
  `lib/services/real_catalog_service.dart`.
- Tanpa kunci itu, tanda tangan tetap terformat benar tapi server MovieBox
  hampir pasti menolak, dan aplikasi otomatis memakai 4KHDHub (failover).
- Di mesin build, simpan hex di file rahasia **di luar repo** dan ekspor
  sebagai env var saat `flutter run` / build. Untuk CI, pakai GitHub Secret
  dengan nama yang sama — jangan pernah commit file kunci.
- Enrichment TMDB bersifat opsional dan dilewati diam-diam tanpa kunci API.

## Status

M0: vertical slice cari → detail → putar internal → unduh satu file.
Lihat `../replica/PRD.md`, `../replica/architecture.md`, dan
`../replica/build-log.md`.
