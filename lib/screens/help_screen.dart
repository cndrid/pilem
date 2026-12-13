import 'package:material_ui/material_ui.dart';

import '../design/pilem_theme.dart';

/// Layar Bantuan (S12, alur F09).
///
/// Konten statis, selalu terisi: daftar pintasan keyboard, daftar
/// perintah `/`, dan penjelasan alur singkat (cari → detail →
/// putar/unduh). Tidak ada state kosong/error dan tidak butuh callback
/// apa pun dari integrasi.
class HelpScreen extends StatelessWidget {
  const HelpScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: PilemColors.bg,
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: pilemMaxContentWidth),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: const [
                Text(
                  'Bantuan',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    color: PilemColors.text,
                  ),
                ),
                SizedBox(height: 4),
                Text(
                  'Pintasan keyboard, perintah, dan cara memakai Pilem.',
                  style: TextStyle(fontSize: 14, color: PilemColors.textMuted),
                ),
                SizedBox(height: 24),
          _HelpSection(
            title: 'Cara memakai Pilem',
            children: [
              _HelpStep(
                number: '1',
                title: 'Cari judul',
                body:
                    'Ketik judul film, serial, atau anime di kolom pencarian '
                    'di atas, lalu tekan Enter. Hasil diambil dari provider '
                    'yang aktif (MovieBox, cadangan 4KHDHub dan IDLIX).',
              ),
              _HelpStep(
                number: '2',
                title: 'Buka detail',
                body:
                    'Klik kartu hasil untuk melihat sinopsis, rating, genre, '
                    'dan daftar stream. Untuk serial, pilih bahasa, season, '
                    'lalu episode.',
              ),
              _HelpStep(
                number: '3',
                title: 'Putar atau unduh',
                body:
                    'Tekan Putar untuk menonton di dalam aplikasi, atau '
                    'Unduh untuk menyimpan satu film/episode ke folder '
                    'unduhan dan menontonnya offline.',
              ),
            ],
          ),
          SizedBox(height: 24),
          _HelpSection(
            title: 'Pintasan keyboard',
            children: [
              _ShortcutRow(keys: 'Ctrl + F', action: 'Fokus ke kolom pencarian'),
              _ShortcutRow(keys: 'Ctrl + K', action: 'Buka palet perintah'),
              _ShortcutRow(keys: 'Esc', action: 'Kembali / menutup dialog, palet, atau saran'),
              _ShortcutRow(keys: 'Enter', action: 'Buka judul yang dipilih'),
              _ShortcutRow(keys: 'Panah atas / bawah', action: 'Pindah antar kartu, baris, atau saran'),
              _ShortcutRow(keys: 'Panah kiri / kanan', action: 'Pindah antar tab'),
              _ShortcutRow(keys: 'Tab', action: 'Pindah ke elemen berikutnya'),
              _ShortcutRow(keys: 'Spasi', action: 'Putar / jeda video'),
              _ShortcutRow(keys: 'J / L', action: 'Mundur / maju 10 detik saat memutar'),
              _ShortcutRow(keys: 'F', action: 'Layar penuh saat memutar'),
              _ShortcutRow(keys: 'M', action: 'Bisukan suara saat memutar'),
              _ShortcutRow(keys: '?', action: 'Buka layar Bantuan ini'),
            ],
          ),
          SizedBox(height: 24),
          _HelpSection(
            title: 'Perintah /',
            children: [
              _CommandRow(
                command: '/browse',
                description: 'Buka Jelajah — katalog kurasi (Sedang Tren, Rating Tertinggi, Terbaru).',
              ),
              _CommandRow(
                command: '/history',
                description: 'Buka Riwayat — lanjutkan tontonan dari posisi terakhir.',
              ),
              _CommandRow(
                command: '/favorites',
                description: 'Buka Favorit — daftar judul yang ditandai hati.',
              ),
              _CommandRow(
                command: '/settings',
                description: 'Buka Pengaturan — folder unduhan, sumber konten, tema, perawatan.',
              ),
              _CommandRow(
                command: '/help',
                description: 'Buka Bantuan — layar ini.',
              ),
              _CommandRow(
                command: '/clear',
                description: 'Bersihkan kolom pencarian dan kembali ke Beranda.',
              ),
            ],
          ),
          SizedBox(height: 24),
          _HelpSection(
            title: 'Catatan',
            children: [
              _HelpNote(
                text:
                    'Perintah diketik di kolom pencarian diawali garis miring '
                    '(/). Perintah yang tidak dikenal dianggap kata kunci '
                    'pencarian biasa.',
              ),
              _HelpNote(
                text:
                    'Riwayat menyimpan maks. 100 item. Item yang sudah selesai '
                    '(progres 90% atau lebih) tetap ada di Riwayat, tapi tidak '
                    'muncul di Lanjutkan Menonton.',
              ),
                _HelpNote(
                  text:
                      'Favorit yang sumbernya sudah tidak ada di provider tetap '
                      'tampil, tapi tidak bisa dibuka lagi.',
                ),
              ],
            ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Satu seksi bantuan (judul + isi).
class _HelpSection extends StatelessWidget {
  const _HelpSection({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: PilemColors.text,
          ),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: PilemColors.surface,
            border: Border.all(color: PilemColors.border),
            borderRadius: BorderRadius.circular(PilemColors.radiusMd),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ],
    );
  }
}

/// Satu langkah alur (nomor + judul + penjelasan).
class _HelpStep extends StatelessWidget {
  const _HelpStep({
    required this.number,
    required this.title,
    required this.body,
  });

  final String number;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 28,
            height: 28,
            alignment: Alignment.center,
            decoration: const BoxDecoration(
              color: PilemColors.accent,
              shape: BoxShape.circle,
            ),
            child: Text(
              number,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: PilemColors.onAccent,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: PilemColors.text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  body,
                  style: const TextStyle(
                    fontSize: 14,
                    color: PilemColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Satu baris pintasan keyboard (tombol + aksi).
class _ShortcutRow extends StatelessWidget {
  const _ShortcutRow({required this.keys, required this.action});

  final String keys;
  final String action;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: PilemColors.surfaceRaised,
              border: Border.all(color: PilemColors.border),
              borderRadius: BorderRadius.circular(PilemColors.radiusSm),
            ),
            child: Text(
              keys,
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: PilemColors.text,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              action,
              style: const TextStyle(fontSize: 14, color: PilemColors.text),
            ),
          ),
        ],
      ),
    );
  }
}

/// Satu baris perintah `/` (perintah + penjelasan).
class _CommandRow extends StatelessWidget {
  const _CommandRow({required this.command, required this.description});

  final String command;
  final String description;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 96,
            child: Text(
              command,
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: PilemColors.accent,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              description,
              style: const TextStyle(fontSize: 14, color: PilemColors.text),
            ),
          ),
        ],
      ),
    );
  }
}

/// Satu catatan kaki bantuan.
class _HelpNote extends StatelessWidget {
  const _HelpNote({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.info_outline,
            size: 18,
            color: PilemColors.accent,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(fontSize: 14, color: PilemColors.text),
            ),
          ),
        ],
      ),
    );
  }
}
