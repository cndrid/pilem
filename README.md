<div align="center">

# Pilem

**Buka. Pilih. Nonton.**

Aplikasi film dan serial untuk Android dan Windows. Tanpa akun, tanpa iklan,
tanpa ribet memilih server — Pilem yang mencarikan sumber terbaiknya.

[![Flutter](https://img.shields.io/badge/Flutter-02569B?style=flat&logo=flutter&logoColor=white)](https://flutter.dev)
[![Dart](https://img.shields.io/badge/Dart-0175C2?style=flat&logo=dart&logoColor=white)](https://dart.dev)
[![License: MIT](https://img.shields.io/badge/License-MIT-19C57D.svg)](LICENSE)

</div>

## Tampilan

| Beranda | Cari | Perpustakaan | Detail |
| --- | --- | --- | --- |
| ![Beranda](docs/screenshots/beranda.jpg) | ![Cari](docs/screenshots/cari.jpg) | ![Perpustakaan](docs/screenshots/perpustakaan.jpg) | ![Detail](docs/screenshots/detail.jpg) |

## Fitur

- **Beranda editorial** — hero poster penuh yang bergeser otomatis, tab
  kategori, Lanjut Nonton dengan bilah kemajuan, dan baris judul bergeser
  menyamping.
- **Pencarian memaafkan** — ketik sebagian judul saja, Pilem yang mencarikan.
  Filter genre, tahun, dan negara.
- **Detail lengkap** — backdrop besar, chip kualitas dan genre, sinopsis,
  watchlist, unduh, bagikan, trailer, dan judul mirip.
- **Perpustakaan pribadi** — lanjut nonton, daftar tonton, unduhan, dan
  riwayat, semua tersimpan lokal di perangkat.
- **Pemutar layar penuh** — langsung landscape saat film diputar, dengan
  satu tombol pengaturan untuk kecepatan, kualitas, trek audio, dan subtitle
  (termasuk unduh subtitle dan atur tampilan subtitle), pilihan rasio aspek,
  kunci sentuhan, dan kapsul episode berikutnya yang muncul menjelang film
  selesai.
- **Sumber otomatis** — film Indonesia dan film barat diarahkan ke sumber
  yang tepat, dengan failover diam-diam bila satu sumber bermasalah. Pengguna
  tidak perlu tahu atau memilih server.
- **Subtitle otomatis** — subtitle dicocokkan ke judul yang sedang diputar,
  lengkap dengan pengaturan ukuran, warna, dan posisi teks.
- **Unduhan** — simpan film atau episode untuk ditonton offline.
- **Tanpa akun, tanpa cloud** — semua data tinggal di perangkatmu.

## Teknologi

- [Flutter](https://flutter.dev) + Dart, satu kode untuk Android dan Windows
- [Riverpod](https://riverpod.dev) untuk state management
- [Drift](https://drift.simonbinder.eu) (SQLite lokal) untuk perpustakaan,
  riwayat, dan unduhan
- [media_kit](https://github.com/media-kit/media-kit) (libmpv) sebagai
  pemutar internal
- Metadata diperkaya dari TMDB

## Menjalankan dari kode sumber

```bash
flutter pub get
flutter run            # Android
flutter run -d windows # Windows
```

Build rilis:

```bash
flutter build apk --release
flutter build windows --release
```

## Lisensi

[MIT](LICENSE) © 2026 Chandra Wirawan
