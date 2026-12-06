<div align="center">

# Pilem

**Tonton film dan serial favoritmu — gratis, tanpa akun, tanpa iklan.**

Aplikasi Android & Windows untuk mencari, menonton, dan mengunduh film/serial.
Pemutar internal, data tersimpan lokal di perangkatmu, tanpa server perantara.

[![GitHub release](https://img.shields.io/github/v/release/cndrid/pilem)](https://github.com/cndrid/pilem/releases)
[![GitHub stars](https://img.shields.io/github/stars/cndrid/pilem)](https://github.com/cndrid/pilem/stargazers)
[![Platform](https://img.shields.io/badge/platform-Android%20%7C%20Windows-blue)](#unduh)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

[**Unduh versi terbaru**](https://github.com/cndrid/pilem/releases) · [Fitur](#fitur-utama) · [Tampilan](#tampilan) · [Build dari source](#build-dari-source) · [Lisensi](#lisensi)

</div>

---

## Tentang Pilem

Pilem adalah aplikasi untuk menonton film dan serial yang dibangun dengan Flutter, satu basis kode untuk Android dan Windows. Cari judul favoritmu, tonton langsung dengan pemutar internal, atau unduh untuk ditonton nanti — semua tanpa akun dan tanpa cloud, data kamu hanya tersimpan di perangkatmu sendiri.

Aplikasi ini adalah klon GUI (*clean-room*) dari [MovieBox-TUI](https://github.com/mesamirh/MovieBox-TUI): antarmuka dan alurnya ditulis ulang dari nol untuk layar sentuh dan desktop, dengan penyedia katalog MovieBox dan 4KHDHub.

## Tampilan

| Beranda | Sedang Tren |
| :---: | :---: |
| ![Beranda Pilem](docs/screenshots/beranda.jpg) | ![Sedang Tren Pilem](docs/screenshots/jelajahi.jpg) |

## Fitur utama

- **Cari film & serial** — cari judul, jelajahi yang sedang tren, dan saring berdasarkan rating.
- **Pemutar internal** — video diputar langsung di dalam aplikasi (media_kit / libmpv), tanpa aplikasi eksternal.
- **Unduh untuk ditonton offline** — simpan satu film atau satu episode ke perangkat dan tonton tanpa koneksi internet.
- **Lanjutkan menonton** — posisi tonton tersimpan, jadi kamu bisa lanjut tepat dari tempat terakhir berhenti.
- **Favorit & daftar tontonan** — simpan judul yang mau ditonton nanti.
- **Dua penyedia katalog** — MovieBox dan 4KHDHub dengan failover otomatis: kalau satu penyedia bermasalah, aplikasi otomatis memakai yang lain.
- **Tanpa akun, tanpa cloud** — favorit, riwayat, dan unduhan hanya tersimpan lokal di perangkatmu (SQLite).
- **Gratis, tanpa iklan** — semua fitur terbuka untuk semua orang.

## Unduh

Unduhan untuk Android dan Windows diarahkan lewat halaman rilis resmi:

**[github.com/cndrid/pilem/releases](https://github.com/cndrid/pilem/releases)**

1. Buka halaman rilis di atas.
2. Pilih rilis terbaru.
3. Unduh file sesuai perangkat kamu:
   - **Windows** — unduh `pilem-windows.zip`, ekstrak, lalu jalankan `pilem.exe` di dalam foldernya.
   - **Android** — unduh `pilem-android.apk` lalu pasang seperti aplikasi biasa; izinkan pemasangan dari sumber tidak dikenal bila diminta oleh sistem.

## Teknologi

| Bagian | Teknologi |
| :--- | :--- |
| Aplikasi | Flutter (Dart), satu basis kode untuk Android & Windows |
| State management | Riverpod |
| Pemutar video | media_kit (libmpv internal) |
| Data lokal | Drift (SQLite) — favorit, riwayat, posisi lanjut nonton, unduhan |
| Jaringan | dio |
| Katalog | MovieBox + 4KHDHub (failover otomatis); TMDB opsional untuk info tambahan |

## Build dari source

Butuh [Flutter SDK](https://docs.flutter.dev/get-started/install) versi stabil terbaru.

```bash
git clone https://github.com/cndrid/pilem.git
cd pilem
flutter pub get
flutter run -d windows
```

Membangun rilis (butuh kunci HMAC MovieBox — lihat bagian bawah):

```bash
# Windows
flutter build windows --release --dart-define=MOVIEBOX_HMAC_KEY_HEX=<hex>

# Android (APK)
flutter build apk --release --dart-define=MOVIEBOX_HMAC_KEY_HEX=<hex>
```

## Kunci HMAC MovieBox

Penyedia MovieBox menandatangani tiap request (HMAC-MD5). Materi kunci **TIDAK** ada di repo ini dan tidak boleh di-hardcode ke kode mana pun.

- Aplikasi membaca kunci dari variabel lingkungan runtime `MOVIEBOX_HMAC_KEY_HEX` (hex lowercase) — lihat `lib/services/real_catalog_service.dart`.
- Tanpa kunci itu, tanda tangan tetap terformat benar tapi server MovieBox hampir pasti menolak, dan aplikasi otomatis memakai 4KHDHub (failover).
- Di mesin build, simpan hex di file rahasia **di luar repo** dan ekspor sebagai env var saat `flutter run` / build. Untuk CI, pakai GitHub Secret dengan nama yang sama — jangan pernah commit file kunci.

## Segera hadir

- **Live TV** — tonton channel dari playlist M3U kamu sendiri.
- **Unduhan DASH** — unduhan video dengan kualitas adaptif.
- **Subtitle ikut terunduh** — subtitle tersimpan bersama video yang diunduh.

## Dukung proyek ini

Kalau Pilem bermanfaat buat kamu, cara paling gampang mendukungnya:

- Beri **bintang (star)** di repo ini supaya makin banyak yang menemukannya.
- Bagikan ke teman yang butuh aplikasi nonton gratis tanpa iklan.
- Laporkan bug atau usulkan fitur lewat [Issues](https://github.com/cndrid/pilem/issues).

## Lisensi

Pilem dirilis di bawah [Lisensi MIT](LICENSE).

Kamu bebas menggunakan, menyalin, mengubah, menggabungkan, menerbitkan, mendistribusikan, mensublisensikan, dan/atau menjual salinan perangkat lunak ini, selama pemberitahuan hak cipta dan izin ini disertakan di semua salinan atau bagian penting dari perangkat lunak ini. Perangkat lunak ini disediakan "sebagaimana adanya", tanpa jaminan apa pun. Teks lengkap lisensinya ada di file [LICENSE](LICENSE).

Copyright (c) 2026 Chandra Wirawan (cndr.id)

---

<div align="center">

**Pilem** — by cndr.id

*Tonton film dan serial favoritmu, kapan saja, di mana saja.*

</div>
