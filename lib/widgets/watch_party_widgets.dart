/// Widget bersama Nonton Bareng: avatar peserta, panel chat geser,
/// tombol chat berlencana belum-dibaca, reaksi melayang, pemberitahuan
/// kecil, dan indikator sinkron. Dipakai lobby dan overlay pemutar.
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../design/pilem_theme.dart';
import '../services/watch_party.dart';

const List<Color> _avatarColors = [
  Color(0xFF19C57D),
  Color(0xFFF5C518),
  Color(0xFF38BDF8),
  Color(0xFFF472B6),
];

Color watchPartyAvatarColor(String seed) {
  var hash = 0;
  for (final unit in seed.codeUnits) {
    hash = (hash * 31 + unit) & 0x7fffffff;
  }
  return _avatarColors[hash % _avatarColors.length];
}

/// Avatar inisial peserta (tanpa foto, tanpa akun).
class WatchPartyAvatar extends StatelessWidget {
  const WatchPartyAvatar({
    super.key,
    required this.nickname,
    this.size = 38,
    this.buffering = false,
  });

  final String nickname;
  final double size;
  final bool buffering;

  @override
  Widget build(BuildContext context) {
    final initial = nickname.trim().isEmpty
        ? '?'
        : nickname.trim()[0].toUpperCase();
    final color = watchPartyAvatarColor(nickname);
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Container(
          width: size,
          height: size,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.22),
            shape: BoxShape.circle,
            border: Border.all(color: color),
          ),
          child: Text(
            initial,
            style: TextStyle(
              color: PilemColors.text,
              fontSize: size * 0.42,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        if (buffering)
          Positioned(
            right: -2,
            bottom: -2,
            child: Container(
              width: size * 0.34,
              height: size * 0.34,
              decoration: BoxDecoration(
                color: PilemColors.warning,
                shape: BoxShape.circle,
                border: Border.all(color: PilemColors.bg, width: 1.5),
              ),
              child: Icon(
                Icons.hourglass_top_rounded,
                size: size * 0.2,
                color: PilemColors.onAccent,
              ),
            ),
          ),
      ],
    );
  }
}

/// Baris peserta: avatar, nama, tanda Host, keadaan sinkron/buffering.
class WatchPartyParticipantTile extends StatelessWidget {
  const WatchPartyParticipantTile({
    super.key,
    required this.participant,
    this.isMe = false,
    this.statusLabel,
  });

  final WatchPartyParticipant participant;
  final bool isMe;
  final String? statusLabel;

  @override
  Widget build(BuildContext context) {
    final status =
        statusLabel ?? (participant.buffering ? 'Buffering…' : 'Sinkron');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          WatchPartyAvatar(
            nickname: participant.nickname,
            buffering: participant.buffering,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        isMe
                            ? '${participant.nickname} (kamu)'
                            : participant.nickname,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: PilemColors.text,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (participant.isHost) ...[
                      const SizedBox(width: 7),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: PilemColors.accent.withValues(
                            alpha: PilemColors.buttonBackgroundOpacity,
                          ),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: PilemColors.accent),
                        ),
                        child: const Text(
                          'Host',
                          style: TextStyle(
                            color: PilemColors.accent,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  status,
                  style: TextStyle(
                    color: participant.buffering
                        ? PilemColors.warning
                        : PilemColors.textMuted,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          Icon(
            participant.buffering
                ? Icons.sync_problem_rounded
                : Icons.check_circle_rounded,
            size: 17,
            color: participant.buffering
                ? PilemColors.warning
                : PilemColors.accent,
          ),
        ],
      ),
    );
  }
}

/// Tombol ikon chat dengan lencana jumlah pesan belum dibaca.
/// Lencana hilang saat panel dibuka (pengendali mengosongkan hitungan).
class WatchPartyChatButton extends StatelessWidget {
  const WatchPartyChatButton({
    super.key,
    required this.controller,
    required this.onTap,
    this.compact = false,
  });

  final WatchPartyController controller;
  final VoidCallback onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final unread = controller.unreadCount;
        return Tooltip(
          message: 'Chat ruangan',
          child: InkWell(
            key: const ValueKey('watch-party-chat-btn'),
            borderRadius: BorderRadius.circular(8),
            onTap: onTap,
            child: Container(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 9 : 12,
                vertical: 6,
              ),
              decoration: BoxDecoration(
                color: controller.chatPanelOpen
                    ? PilemColors.accent.withValues(
                        alpha: PilemColors.buttonBackgroundOpacity,
                      )
                    : const Color(0x33262C2E),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: controller.chatPanelOpen
                      ? PilemColors.accent
                      : PilemColors.border,
                ),
              ),
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.chat_bubble_outline_rounded,
                        size: 15,
                        color: PilemColors.accent,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        'Chat',
                        style: TextStyle(
                          color: PilemColors.text,
                          fontSize: compact ? 12 : 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  if (unread > 0)
                    Positioned(
                      key: const ValueKey('watch-party-unread-badge'),
                      right: -14,
                      top: -11,
                      child: Container(
                        constraints: const BoxConstraints(minWidth: 18),
                        height: 18,
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: PilemColors.danger,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: PilemColors.bg, width: 1.5),
                        ),
                        child: Text(
                          unread > 99 ? '99+' : '$unread',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10,
                            fontWeight: FontWeight.w900,
                            height: 1,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Panel chat ruangan (geser dari kanan di pemutar, lembar di lobby):
/// daftar peserta ringkas, gelembung pesan, reaksi emoji, kolom ketik.
class WatchPartyChatPanel extends StatefulWidget {
  const WatchPartyChatPanel({
    super.key,
    required this.controller,
    required this.onClose,
    this.showParticipants = true,
  });

  final WatchPartyController controller;
  final VoidCallback onClose;
  final bool showParticipants;

  @override
  State<WatchPartyChatPanel> createState() => _WatchPartyChatPanelState();
}

class _WatchPartyChatPanelState extends State<WatchPartyChatPanel> {
  final _inputController = TextEditingController();
  final _scrollController = ScrollController();
  int _lastMessageCount = 0;

  @override
  void initState() {
    super.initState();
    _lastMessageCount = widget.controller.messages.length;
    widget.controller.addListener(_onControllerChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _inputController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    final count = widget.controller.messages.length;
    if (count != _lastMessageCount) {
      _lastMessageCount = count;
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
    }
  }

  void _scrollToBottom() {
    if (!_scrollController.hasClients) return;
    _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
  }

  void _send() {
    final text = _inputController.text;
    if (text.trim().isEmpty) return;
    widget.controller.sendChat(text);
    _inputController.clear();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        return Container(
          key: const ValueKey('watch-party-chat-panel'),
          decoration: const BoxDecoration(
            color: Color(0xF2151D1F),
            border: Border(left: BorderSide(color: PilemColors.border)),
          ),
          child: SafeArea(
            left: false,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Chat Ruangan',
                              style: TextStyle(
                                color: PilemColors.text,
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              '${controller.participants.length} orang · '
                              'pesan tidak disimpan',
                              style: const TextStyle(
                                color: PilemColors.textMuted,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Tutup chat',
                        onPressed: widget.onClose,
                        icon: const Icon(
                          Icons.close_rounded,
                          color: PilemColors.text,
                        ),
                      ),
                    ],
                  ),
                ),
                if (widget.showParticipants &&
                    controller.participants.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Column(
                      children: [
                        for (final p in controller.participants)
                          WatchPartyParticipantTile(
                            participant: p,
                            isMe: p.id == controller.myId,
                          ),
                      ],
                    ),
                  ),
                  const Divider(color: PilemColors.border, height: 1),
                ],
                Expanded(
                  child: controller.messages.isEmpty
                      ? const Center(
                          child: Padding(
                            padding: EdgeInsets.all(20),
                            child: Text(
                              'Belum ada pesan. Sapa temanmu dulu yuk.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: PilemColors.textMuted,
                                fontSize: 13,
                              ),
                            ),
                          ),
                        )
                      : ListView.builder(
                          controller: _scrollController,
                          padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
                          itemCount: controller.messages.length,
                          itemBuilder: (context, index) {
                            final message = controller.messages[index];
                            return _ChatBubble(message: message);
                          },
                        ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
                  child: Row(
                    children: [
                      for (final emoji in watchPartyReactions)
                        Expanded(
                          child: InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: () => controller.sendReaction(emoji),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 6),
                              child: Text(
                                emoji,
                                textAlign: TextAlign.center,
                                style: const TextStyle(fontSize: 21),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    12,
                    0,
                    12,
                    12 + MediaQuery.viewInsetsOf(context).bottom,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          key: const ValueKey('watch-party-chat-input'),
                          controller: _inputController,
                          maxLength: 500,
                          textInputAction: TextInputAction.send,
                          onSubmitted: (_) => _send(),
                          style: const TextStyle(
                            color: PilemColors.text,
                            fontSize: 14,
                          ),
                          decoration: InputDecoration(
                            hintText: 'Tulis pesan…',
                            hintStyle: const TextStyle(
                              color: PilemColors.textMuted2,
                            ),
                            counterText: '',
                            filled: true,
                            fillColor: PilemColors.surface,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 11,
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(999),
                              borderSide: const BorderSide(
                                color: PilemColors.borderInput,
                              ),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(999),
                              borderSide: const BorderSide(
                                color: PilemColors.borderInput,
                              ),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(999),
                              borderSide: const BorderSide(
                                color: PilemColors.accent,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton(
                        tooltip: 'Kirim',
                        onPressed: _send,
                        style: IconButton.styleFrom(
                          backgroundColor: PilemColors.accent.withValues(
                            alpha: PilemColors.buttonBackgroundOpacity,
                          ),
                          side: const BorderSide(color: PilemColors.accent),
                        ),
                        icon: const Icon(
                          Icons.send_rounded,
                          color: PilemColors.accent,
                          size: 19,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _ChatBubble extends StatelessWidget {
  const _ChatBubble({required this.message});

  final WatchPartyChatMessage message;

  @override
  Widget build(BuildContext context) {
    final mine = message.mine;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: mine
            ? MainAxisAlignment.end
            : MainAxisAlignment.start,
        children: [
          if (!mine) ...[
            WatchPartyAvatar(nickname: message.nickname, size: 28),
            const SizedBox(width: 8),
          ],
          Flexible(
            child: Column(
              crossAxisAlignment: mine
                  ? CrossAxisAlignment.end
                  : CrossAxisAlignment.start,
              children: [
                Text(
                  mine ? 'Kamu' : message.nickname,
                  style: const TextStyle(
                    color: PilemColors.textMuted,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 3),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: mine
                        ? PilemColors.accent.withValues(alpha: 0.2)
                        : PilemColors.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: mine
                          ? PilemColors.accent.withValues(alpha: 0.55)
                          : PilemColors.border,
                    ),
                  ),
                  child: Text(
                    message.text,
                    style: const TextStyle(
                      color: PilemColors.text,
                      fontSize: 13.5,
                      height: 1.35,
                    ),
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

/// Reaksi emoji melayang naik dari bawah layar lalu hilang.
class WatchPartyReactionOverlay extends StatefulWidget {
  const WatchPartyReactionOverlay({super.key, required this.controller});

  final WatchPartyController controller;

  @override
  State<WatchPartyReactionOverlay> createState() =>
      _WatchPartyReactionOverlayState();
}

class _WatchPartyReactionOverlayState extends State<WatchPartyReactionOverlay> {
  final List<WatchPartyReaction> _floaters = [];
  String? _lastSeenId;

  @override
  void initState() {
    super.initState();
    _lastSeenId = widget.controller.lastReaction?.id;
    widget.controller.addListener(_onChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    final reaction = widget.controller.lastReaction;
    if (reaction == null || reaction.id == _lastSeenId) return;
    _lastSeenId = reaction.id;
    if (!mounted) return;
    setState(() => _floaters.add(reaction));
    Timer(const Duration(milliseconds: 2400), () {
      if (mounted) setState(() => _floaters.remove(reaction));
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_floaters.isEmpty) return const SizedBox.shrink();
    return IgnorePointer(
      child: Stack(
        children: [
          for (var i = 0; i < _floaters.length; i++)
            Positioned(
              right: 28.0 + (i % 3) * 44,
              bottom: 110,
              child: TweenAnimationBuilder<double>(
                key: ValueKey('reaction-${_floaters[i].id}'),
                tween: Tween(begin: 0, end: 1),
                duration: const Duration(milliseconds: 2200),
                curve: Curves.easeOut,
                builder: (context, t, child) => Transform.translate(
                  offset: Offset(0, -170 * t),
                  child: Opacity(
                    opacity: t < 0.75 ? 1 : 1 - (t - 0.75) / 0.25,
                    child: child,
                  ),
                ),
                child: Text(
                  _floaters[i].emoji,
                  style: const TextStyle(fontSize: 34),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Pemberitahuan kecil di atas tengah layar, hilang sendiri.
class WatchPartyNoticePill extends StatefulWidget {
  const WatchPartyNoticePill({super.key, required this.controller});

  final WatchPartyController controller;

  @override
  State<WatchPartyNoticePill> createState() => _WatchPartyNoticePillState();
}

class _WatchPartyNoticePillState extends State<WatchPartyNoticePill> {
  String? _visible;
  int _seenSeq = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _seenSeq = widget.controller.noticeSeq;
    widget.controller.addListener(_onChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onChanged);
    _timer?.cancel();
    super.dispose();
  }

  void _onChanged() {
    final controller = widget.controller;
    if (controller.noticeSeq == _seenSeq) return;
    _seenSeq = controller.noticeSeq;
    _timer?.cancel();
    if (!mounted) return;
    setState(() => _visible = controller.notice);
    _timer = Timer(const Duration(milliseconds: 3500), () {
      if (mounted) setState(() => _visible = null);
    });
  }

  @override
  Widget build(BuildContext context) {
    final text = _visible;
    if (text == null) return const SizedBox.shrink();
    return IgnorePointer(
      child: Container(
        key: const ValueKey('watch-party-notice'),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: PilemColors.accent.withValues(alpha: 0.6)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.groups_rounded,
              size: 15,
              color: PilemColors.accent,
            ),
            const SizedBox(width: 7),
            Flexible(
              child: Text(
                text,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: PilemColors.text,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Indikator sinkron ruangan, mis. `Sinkron · selisih 0,4 dtk`.
class WatchPartySyncChip extends StatelessWidget {
  const WatchPartySyncChip({
    super.key,
    required this.label,
    this.warning = false,
  });

  final String label;
  final bool warning;

  @override
  Widget build(BuildContext context) {
    final color = warning ? PilemColors.warning : PilemColors.accent;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.65)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            warning ? Icons.sync_problem_rounded : Icons.sync_rounded,
            size: 14,
            color: color,
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              color: PilemColors.text,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}
