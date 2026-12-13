import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../design/pilem_theme.dart';

/// Satu aksi di palet perintah (komponen 14: CommandPalette).
class PaletteAction {
  const PaletteAction({
    required this.id,
    required this.title,
    required this.description,
    required this.icon,
    this.shortcut,
    this.isCommand = false,
  });

  /// Id aksi yang diteruskan ke `onSelect` — integrasi memetakannya ke
  /// navigasi (`PilemScreen`) atau perintah (`/clear`).
  ///
  /// Id navigasi: 'home', 'browse', 'history', 'favorites', 'downloads',
  /// 'settings', 'help'. Id perintah: '/browse', '/history',
  /// '/favorites', '/settings', '/help', '/clear'.
  final String id;

  /// Nama tampil aksi.
  final String title;

  /// Penjelasan singkat aksi.
  final String description;

  /// Ikon Lucide/Material (tanpa emoji sebagai ikon UI).
  final IconData icon;

  /// Pintasan keyboard, bila ada (ditampilkan di ujung baris).
  final String? shortcut;

  /// true bila aksi ini adalah perintah `/` (bukan navigasi layar).
  final bool isCommand;
}

/// Semua aksi palet perintah (navigasi + perintah `/`).
///
/// Urutan: navigasi dulu, lalu perintah. Perintah TV/addon (M1) sengaja
/// tidak didaftarkan di M0.
const List<PaletteAction> commandPaletteActions = [
  PaletteAction(
    id: 'home',
    title: 'Buka Beranda',
    description: 'Kembali ke Beranda',
    icon: Icons.home_outlined,
  ),
  PaletteAction(
    id: 'browse',
    title: 'Buka Jelajah',
    description: 'Katalog kurasi: Sedang Tren, Rating Tertinggi, Terbaru',
    icon: Icons.explore_outlined,
  ),
  PaletteAction(
    id: 'history',
    title: 'Buka Riwayat',
    description: 'Lanjutkan tontonan dari posisi terakhir',
    icon: Icons.history_outlined,
  ),
  PaletteAction(
    id: 'favorites',
    title: 'Buka Favorit',
    description: 'Daftar judul favorit',
    icon: Icons.favorite_outline,
  ),
  PaletteAction(
    id: 'downloads',
    title: 'Buka Unduhan',
    description: 'Manajer unduhan',
    icon: Icons.download_outlined,
  ),
  PaletteAction(
    id: 'settings',
    title: 'Buka Pengaturan',
    description: 'Folder unduhan, sumber konten, tema, perawatan',
    icon: Icons.settings_outlined,
  ),
  PaletteAction(
    id: 'help',
    title: 'Buka Bantuan',
    description: 'Pintasan keyboard dan perintah',
    icon: Icons.help_outline,
    shortcut: '?',
  ),
  PaletteAction(
    id: '/browse',
    title: '/browse',
    description: 'Buka Jelajah',
    icon: Icons.explore_outlined,
    isCommand: true,
  ),
  PaletteAction(
    id: '/history',
    title: '/history',
    description: 'Buka Riwayat',
    icon: Icons.history_outlined,
    isCommand: true,
  ),
  PaletteAction(
    id: '/favorites',
    title: '/favorites',
    description: 'Buka Favorit',
    icon: Icons.favorite_outline,
    isCommand: true,
  ),
  PaletteAction(
    id: '/settings',
    title: '/settings',
    description: 'Buka Pengaturan',
    icon: Icons.settings_outlined,
    isCommand: true,
  ),
  PaletteAction(
    id: '/help',
    title: '/help',
    description: 'Buka Bantuan',
    icon: Icons.help_outline,
    isCommand: true,
  ),
  PaletteAction(
    id: '/clear',
    title: '/clear',
    description: 'Bersihkan pencarian dan kembali ke Beranda',
    icon: Icons.clear_outlined,
    isCommand: true,
  ),
];

/// Saring [commandPaletteActions] mengikuti ketikan (cocok di judul,
/// deskripsi, atau id — termasuk bentuk `/`).
List<PaletteAction> filterPaletteActions(String query) {
  final needle = query.trim().toLowerCase();
  if (needle.isEmpty) return commandPaletteActions;
  return commandPaletteActions.where((action) {
    return action.title.toLowerCase().contains(needle) ||
        action.description.toLowerCase().contains(needle) ||
        action.id.toLowerCase().contains(needle);
  }).toList();
}

/// Palet perintah (Ctrl+K, komponen 14).
///
/// Isi dialog: kolom input + daftar aksi yang terfilter mengikuti ketikan.
/// Pilih aksi (klik / panah + Enter) → [onSelect] dipanggil dengan id aksi
/// (bila dibuka lewat [CommandPalette.show], dialog ditutup dengan id itu
/// sebagai hasil). Esc menutup tanpa memilih.
///
/// Wiring integrasi (app_shell): ganti dialog stub `_openCommandPalette`
/// dengan `CommandPalette.show(context)`, lalu petakan id hasil ke
/// `navigationProvider.goTo(...)` (id navigasi) atau jalankan perintah
/// (id `/clear` → bersihkan `searchQueryProvider` + ke Beranda).
class CommandPalette extends StatefulWidget {
  const CommandPalette({super.key, required this.onSelect, this.actions});

  /// Dipanggil dengan id aksi terpilih (lihat [PaletteAction.id]).
  final ValueChanged<String> onSelect;

  /// Daftar aksi (default: [commandPaletteActions]).
  final List<PaletteAction>? actions;

  /// Tampilkan palet sebagai dialog modal. Mengembalikan id aksi terpilih,
  /// atau null bila ditutup tanpa memilih (Esc / klik di luar).
  static Future<String?> show(BuildContext context) {
    return showDialog<String>(
      context: context,
      builder: (dialogContext) {
        return Dialog(
          backgroundColor: PilemColors.surfaceRaised,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(PilemColors.radiusLg),
            side: const BorderSide(color: PilemColors.border),
          ),
          child: SizedBox(
            width: 560,
            height: 400,
            child: CommandPalette(
              onSelect: (actionId) =>
                  Navigator.of(dialogContext).pop(actionId),
            ),
          ),
        );
      },
    );
  }

  @override
  State<CommandPalette> createState() => _CommandPaletteState();
}

class _CommandPaletteState extends State<CommandPalette> {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  int _selectedIndex = 0;

  @override
  void initState() {
    super.initState();
    _focusNode.requestFocus();
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  List<PaletteAction> get _filtered =>
      filterPaletteActions(_controller.text);

  void _select(PaletteAction action) {
    // Jangan pop di sini: bila palet dibuka lewat CommandPalette.show(),
    // onSelect-lah yang menutup dialog dengan id aksi sebagai hasil.
    // Bila palet dipasang di dialog sendiri, penutup dialog adalah tugas
    // onSelect pemanggil.
    widget.onSelect(action.id);
  }

  void _moveSelection(int delta) {
    final actions = _filtered;
    if (actions.isEmpty) return;
    setState(() {
      _selectedIndex = (_selectedIndex + delta) % actions.length;
      if (_selectedIndex < 0) _selectedIndex += actions.length;
    });
  }

  void _selectCurrent() {
    final actions = _filtered;
    if (actions.isEmpty || _selectedIndex >= actions.length) return;
    _select(actions[_selectedIndex]);
  }

  void _close() {
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final actions = _filtered;
    if (_selectedIndex >= actions.length) {
      _selectedIndex = 0;
    }
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
            _moveSelection(1),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
            _moveSelection(-1),
        const SingleActivator(LogicalKeyboardKey.enter): _selectCurrent,
        const SingleActivator(LogicalKeyboardKey.escape): _close,
      },
      child: Focus(
        autofocus: true,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: TextField(
                controller: _controller,
                focusNode: _focusNode,
                autofocus: true,
                onChanged: (_) => setState(() => _selectedIndex = 0),
                style: const TextStyle(color: PilemColors.text),
                decoration: const InputDecoration(
                  hintText: 'Ketik perintah atau cari…',
                  prefixIcon: Icon(Icons.search, color: PilemColors.textMuted),
                ),
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: actions.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'Tidak ada perintah yang cocok dengan '
                            '"${_controller.text}".',
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 14,
                              color: PilemColors.text,
                            ),
                          ),
                          const SizedBox(height: 8),
                          const Text(
                            'Tekan Esc untuk menutup.',
                            style: TextStyle(
                              fontSize: 13,
                              color: PilemColors.textMuted,
                            ),
                          ),
                        ],
                      ),
                    )
                  : ListView.builder(
                      shrinkWrap: true,
                      itemCount: actions.length,
                      itemBuilder: (context, index) {
                        final action = actions[index];
                        final selected = index == _selectedIndex;
                        return Material(
                          color: selected
                              ? PilemColors.accent
                              : Colors.transparent,
                          child: InkWell(
                            onTap: () => _select(action),
                            onHover: (_) =>
                                setState(() => _selectedIndex = index),
                            child: Container(
                              height: 40,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    action.icon,
                                    size: 20,
                                    color: selected
                                        ? PilemColors.onAccent
                                        : PilemColors.text,
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          action.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w600,
                                            color: selected
                                                ? PilemColors.onAccent
                                                : PilemColors.text,
                                          ),
                                        ),
                                        Text(
                                          action.description,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: selected
                                                ? PilemColors.onAccent
                                                : PilemColors.textMuted,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (action.shortcut != null)
                                    Text(
                                      action.shortcut!,
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: selected
                                            ? PilemColors.onAccent
                                            : PilemColors.textMuted,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Satu saran di dropdown pencarian (komponen 3: SearchInput).
///
/// [value] adalah nilai yang diteruskan ke `onSelect` saat saran dipilih:
/// query judul untuk saran judul, atau perintah (`/browse`, …) untuk
/// saran perintah.
class SearchSuggestion {
  const SearchSuggestion({
    required this.label,
    required this.value,
    this.subtitle,
    this.isCommand = false,
  });

  /// Teks tampil saran.
  final String label;

  /// Nilai yang dipilih (query atau perintah).
  final String value;

  /// Sub-teks tampil (mis. tahun judul, atau deskripsi perintah).
  final String? subtitle;

  /// true bila saran ini adalah perintah `/`.
  final bool isCommand;
}

/// Dropdown saran pencarian (maks. 6: gabungan saran judul + perintah `/`).
///
/// Dipakai layar pencarian (S02) di bawah kolom cari. Terima [suggestions]
/// + [onSelect] lewat constructor; bila ada lebih dari 6 saran, hanya 6
/// pertama yang tampil. Panah atas/bawah memilih, Enter menjalankan,
/// Esc memanggil [onDismiss].
class SearchSuggestions extends StatefulWidget {
  const SearchSuggestions({
    super.key,
    required this.suggestions,
    required this.onSelect,
    this.onDismiss,
  });

  /// Daftar saran (maks. 6 pertama yang dipakai).
  final List<SearchSuggestion> suggestions;

  /// Dipanggil dengan saran terpilih.
  final ValueChanged<SearchSuggestion> onSelect;

  /// Dipanggil saat Esc ditekan.
  final VoidCallback? onDismiss;

  @override
  State<SearchSuggestions> createState() => _SearchSuggestionsState();
}

class _SearchSuggestionsState extends State<SearchSuggestions> {
  int _selectedIndex = 0;

  List<SearchSuggestion> get _visible => widget.suggestions.take(6).toList();

  void _selectCurrent() {
    final visible = _visible;
    if (visible.isEmpty || _selectedIndex >= visible.length) return;
    widget.onSelect(visible[_selectedIndex]);
  }

  void _moveSelection(int delta) {
    final visible = _visible;
    if (visible.isEmpty) return;
    setState(() {
      _selectedIndex = (_selectedIndex + delta) % visible.length;
      if (_selectedIndex < 0) _selectedIndex += visible.length;
    });
  }

  @override
  Widget build(BuildContext context) {
    final visible = _visible;
    if (_selectedIndex >= visible.length) {
      _selectedIndex = 0;
    }
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
            _moveSelection(1),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
            _moveSelection(-1),
        const SingleActivator(LogicalKeyboardKey.enter): _selectCurrent,
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            widget.onDismiss?.call(),
      },
      child: Focus(
        autofocus: true,
        child: Material(
          color: PilemColors.surfaceRaised,
          elevation: 8,
          borderRadius: BorderRadius.circular(PilemColors.radiusMd),
          child: Container(
            decoration: BoxDecoration(
              border: Border.all(color: PilemColors.border),
              borderRadius: BorderRadius.circular(PilemColors.radiusMd),
            ),
            child: visible.isEmpty
                ? const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text(
                      'Tidak ada saran.',
                      style: TextStyle(
                        fontSize: 14,
                        color: PilemColors.textMuted,
                      ),
                    ),
                  )
                : ListView.builder(
                    shrinkWrap: true,
                    itemCount: visible.length,
                    itemBuilder: (context, index) {
                      final suggestion = visible[index];
                      final selected = index == _selectedIndex;
                      return Material(
                        color: selected
                            ? PilemColors.accent
                            : Colors.transparent,
                        child: InkWell(
                          onTap: () => widget.onSelect(suggestion),
                          onHover: (_) =>
                              setState(() => _selectedIndex = index),
                          child: Container(
                            height: 40,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  suggestion.isCommand
                                      ? Icons.terminal_outlined
                                      : Icons.search,
                                  size: 18,
                                  color: selected
                                      ? PilemColors.onAccent
                                      : PilemColors.textMuted,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Text(
                                    suggestion.label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 14,
                                      color: selected
                                          ? PilemColors.onAccent
                                          : PilemColors.text,
                                    ),
                                  ),
                                ),
                                if (suggestion.subtitle != null)
                                  Text(
                                    suggestion.subtitle!,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: selected
                                          ? PilemColors.onAccent
                                          : PilemColors.textMuted,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ),
      ),
    );
  }
}
