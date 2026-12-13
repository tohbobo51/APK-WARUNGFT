import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';

import 'chat_time.dart';

const chatGold = Color(0xFFD9A441);
const chatBlueTick = Color(0xFF34B7F1);

/// Delivery state shown next to the clock face on own messages.
enum TickState { pending, sent, delivered, read }

/// Normalized view model shared by direct chats and group rooms.
class MessageMeta {
  MessageMeta({
    required this.id,
    required this.own,
    required this.createdAt,
    this.senderId,
    this.senderName,
    this.body = '',
    this.attachmentLocalPath,
    this.attachmentPath,
    this.attachmentName,
    this.attachmentMime = '',
    this.attachmentSize,
    this.edited = false,
    this.deleted = false,
    this.forwarded = false,
    this.starred = false,
    this.pinned = false,
    this.replyTo,
    this.replyQuoteSender,
    this.replyQuoteExcerpt,
    this.reactions = const {},
    this.myReactions = const {},
    this.tick = TickState.sent,
    this.bot = false,
    this.pending = false,
  });

  final String id;
  final bool own;
  final String createdAt;
  final String? senderId;
  final String? senderName;
  final String body;
  final String? attachmentLocalPath;
  final String? attachmentPath;
  final String? attachmentName;
  final String attachmentMime;
  final int? attachmentSize;
  final bool edited;
  final bool deleted;
  final bool forwarded;
  final bool starred;
  final bool pinned;
  final String? replyTo;
  final String? replyQuoteSender;
  final String? replyQuoteExcerpt;
  final Map<String, int> reactions;
  final Set<String> myReactions;
  final TickState tick;
  final bool bot;
  final bool pending;

  bool get hasImage => attachmentMime.startsWith('image/');
  bool get hasAudio => attachmentMime.startsWith('audio/');
  bool get hasAttachment => attachmentPath != null || attachmentLocalPath != null;
  String get preview {
    if (deleted) return 'Pesan ini dihapus';
    if (body.isNotEmpty) return body;
    if (hasAudio) return 'Pesan suara';
    if (hasImage) return 'Foto';
    if (hasAttachment) return attachmentName ?? 'Lampiran';
    return '';
  }
}

class ChatTicks extends StatelessWidget {
  const ChatTicks(this.state, {super.key, this.size = 15});
  final TickState state;
  final double size;

  @override
  Widget build(BuildContext context) {
    switch (state) {
      case TickState.pending:
        return Icon(Icons.schedule, size: size, color: Colors.white.withValues(alpha: .65));
      case TickState.sent:
        return Icon(Icons.check, size: size, color: Colors.white.withValues(alpha: .7));
      case TickState.delivered:
        return Icon(Icons.done_all, size: size, color: Colors.white.withValues(alpha: .7));
      case TickState.read:
        return Icon(Icons.done_all, size: size, color: chatBlueTick);
    }
  }
}

class TicksPill extends StatelessWidget {
  const TicksPill({required this.meta, super.key});
  final MessageMeta meta;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fg = meta.own
        ? (dark ? Colors.white : Colors.black87)
        : (dark ? Colors.white70 : Colors.black54);
    switch (meta.tick) {
      case TickState.pending:
        return Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.schedule, size: 14, color: fg.withValues(alpha: .6)),
        ]);
      case TickState.sent:
        return Icon(Icons.check, size: 15, color: fg.withValues(alpha: .65));
      case TickState.delivered:
        return Icon(Icons.done_all, size: 15, color: fg.withValues(alpha: .65));
      case TickState.read:
        return const Icon(Icons.done_all, size: 15, color: chatBlueTick);
    }
  }
}

class DateChip extends StatelessWidget {
  const DateChip(this.timestamp, {super.key});
  final dynamic timestamp;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Center(
          child: Container(
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(12),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
            child: Text(ChatTime.dayLabel(timestamp), style: Theme.of(context).textTheme.labelSmall),
          ),
        ),
      );
}

/// Small floating chips that summarize reactions on a bubble corner.
class ReactionChips extends StatelessWidget {
  const ReactionChips({required this.meta, required this.onToggle, super.key});
  final MessageMeta meta;
  final ValueChanged<String> onToggle;

  @override
  Widget build(BuildContext context) {
    final entries = meta.reactions.entries.where((e) => e.value > 0).toList();
    if (entries.isEmpty) return const SizedBox.shrink();
    return Wrap(
      spacing: 4,
      children: entries.map((entry) {
        final mine = meta.myReactions.contains('${meta.id}|${entry.key}');
        return GestureDetector(
          onTap: () => onToggle(entry.key),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(
              color: mine ? chatGold.withValues(alpha: .45) : Theme.of(context).colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: .4)),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text(entry.key, style: const TextStyle(fontSize: 12)),
              const SizedBox(width: 3),
              Text('${entry.value}', style: Theme.of(context).textTheme.labelSmall),
            ]),
          ),
        );
      }).toList(),
    );
  }
}

/// One WhatsApp-style message bubble. All behavior is injected.
class ChatBubble extends StatelessWidget {
  const ChatBubble({
    required this.meta,
    required this.selected,
    required this.selecting,
    required this.highlighted,
    required this.showSenderName,
    required this.onTap,
    required this.onLongPress,
    required this.onReactionToggle,
    this.onReply,
    this.onImageTap,
    this.onAttachmentTap,
    this.onQuoteTap,
    this.voiceController,
    this.voiceUrlResolver,
    this.imageResolver,
    super.key,
  });

  final MessageMeta meta;
  final bool selected;
  final bool selecting;
  final bool highlighted;
  final bool showSenderName;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final ValueChanged<String> onReactionToggle;
  final VoidCallback? onReply;
  final VoidCallback? onImageTap;
  final VoidCallback? onAttachmentTap;
  final VoidCallback? onQuoteTap;
  final VoicePlayerController? voiceController;
  final Future<String> Function(String messageId)? voiceUrlResolver;
  final Future<String> Function(String messageId, String? path)? imageResolver;

  Widget _timeRow(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fg = meta.own
        ? (dark ? Colors.white.withValues(alpha: .8) : Colors.black54)
        : (dark ? Colors.white.withValues(alpha: .65) : Colors.black54);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      if (meta.pinned) Icon(Icons.push_pin, size: 12, color: fg.withValues(alpha: .8)),
      if (meta.pinned) const SizedBox(width: 2),
      if (meta.starred) Icon(Icons.star, size: 13, color: fg),
      if (meta.starred) const SizedBox(width: 2),
      if (meta.edited) Text('Diedit ', style: TextStyle(fontSize: 11, color: fg)),
      Text(ChatTime.clock(meta.createdAt), style: TextStyle(fontSize: 11, color: fg)),
      if (meta.own) ...[
        const SizedBox(width: 3),
        TicksPill(meta: meta),
      ],
    ]);
  }

  Widget _quoteBlock(BuildContext context) {
    return GestureDetector(
      onTap: onQuoteTap,
      child: Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: .6),
          borderRadius: BorderRadius.circular(7),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(
            meta.replyQuoteSender ?? 'Pesan asli',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: chatGold.darkenFor(context)),
          ),
          Text(
            meta.replyQuoteExcerpt ?? 'Pesan yang dikutip',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: Theme.of(context).textTheme.bodySmall?.color),
          ),
        ]),
      ),
    );
  }

  Widget _fileRow(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return GestureDetector(
      onTap: onAttachmentTap,
      child: Container(
        margin: const EdgeInsets.only(bottom: 4),
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: (dark ? Colors.white : Colors.black).withValues(alpha: .06),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.insert_drive_file_outlined, size: 26, color: chatGold),
          const SizedBox(width: 8),
          Flexible(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                meta.attachmentName ?? 'Lampiran',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              if (meta.attachmentSize != null)
                Text('${(meta.attachmentSize! / 1024).toStringAsFixed(0)} KB',
                    style: Theme.of(context).textTheme.labelSmall),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _imageStack(BuildContext context, Widget image) {
    return GestureDetector(
      onTap: onImageTap,
      child: Stack(children: [
        ClipRRect(borderRadius: BorderRadius.circular(8), child: SizedBox(width: 230, height: 180, child: image)),
        Positioned(
          right: 6,
          bottom: 4,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(9)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text(ChatTime.clock(meta.createdAt), style: const TextStyle(fontSize: 11, color: Colors.white)),
              if (meta.own) ...[
                const SizedBox(width: 3),
                ChatTicks(meta.tick, size: 13),
              ],
            ]),
          ),
        ),
      ]),
    );
  }

  Widget _imageBlock(BuildContext context) {
    final local = meta.attachmentLocalPath;
    if (local != null && File(local).existsSync()) {
      return _imageStack(
        context,
        Image.file(File(local), fit: BoxFit.cover, width: 230, height: 180,
            errorBuilder: (_, __, ___) => const Icon(Icons.broken_image_outlined, size: 42)),
      );
    }
    final resolver = imageResolver;
    if (resolver != null) {
      return _imageStack(
        context,
        FutureBuilder<String>(
          future: resolver(meta.id, meta.attachmentPath),
          builder: (context, snapshot) => snapshot.hasData
              ? CachedNetworkImage(
                  imageUrl: snapshot.data!,
                  width: 230,
                  height: 180,
                  fit: BoxFit.cover,
                  placeholder: (_, __) => const SizedBox(width: 230, height: 180, child: Center(child: CircularProgressIndicator())),
                  errorWidget: (_, __, ___) => const SizedBox(width: 230, height: 180, child: Icon(Icons.broken_image_outlined, size: 42)),
                )
              : const SizedBox(width: 230, height: 180, child: Center(child: CircularProgressIndicator())),
        ),
      );
    }
    return const SizedBox(width: 230, height: 180, child: Icon(Icons.broken_image_outlined, size: 42));
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final bubbleColor = meta.own
        ? chatGold.withValues(alpha: dark ? .16 : .32)
        : Theme.of(context).colorScheme.surfaceContainerHighest;
    final radius = BorderRadius.only(
      topLeft: const Radius.circular(16),
      topRight: const Radius.circular(16),
      bottomLeft: Radius.circular(meta.own ? 16 : 4),
      bottomRight: Radius.circular(meta.own ? 4 : 16),
    );

    final bubble = Container(
      constraints: const BoxConstraints(maxWidth: 320),
      margin: const EdgeInsets.symmetric(vertical: 3, horizontal: 8),
      padding: const EdgeInsets.fromLTRB(10, 7, 10, 7),
      decoration: BoxDecoration(
        color: bubbleColor,
        borderRadius: radius,
        border: highlighted
            ? Border.all(color: chatGold, width: 2)
            : selected
                ? Border.all(color: chatGold.withValues(alpha: .9), width: 1.5)
                : null,
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        if (selecting)
          Align(
            alignment: Alignment.centerRight,
            child: Icon(selected ? Icons.check_circle : Icons.circle_outlined, size: 19, color: chatGold),
          ),
        if (meta.forwarded)
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.shortcut, size: 13, color: chatGold.darkenFor(context)),
              const SizedBox(width: 3),
              Text('Diteruskan', style: TextStyle(fontSize: 11, fontStyle: FontStyle.italic, color: chatGold.darkenFor(context))),
            ]),
          ),
        if (showSenderName && !meta.own)
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Text(
              meta.bot ? 'Bot WarungFT' : (meta.senderName ?? 'Anggota'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontWeight: FontWeight.w700, color: chatGold.darkenFor(context)),
            ),
          ),
        if (meta.replyTo != null) _quoteBlock(context),
        if (meta.deleted)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.block, size: 14, color: Theme.of(context).hintColor),
              const SizedBox(width: 5),
              Text('Pesan ini dihapus', style: TextStyle(fontStyle: FontStyle.italic, color: Theme.of(context).hintColor)),
            ]),
          )
        else ...[
          if (meta.hasAttachment && meta.hasImage) _imageBlock(context),
          if (meta.hasAttachment && !meta.hasImage && meta.hasAudio)
            VoiceBubble(
              meta: meta,
              controller: voiceController,
              resolve: voiceUrlResolver,
            ),
          if (meta.hasAttachment && !meta.hasImage && !meta.hasAudio) _fileRow(context),
          if (meta.body.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                meta.body,
                style: TextStyle(color: dark ? Colors.white : Colors.black87, fontSize: 15, height: 1.35),
              ),
            ),
          if (!meta.hasAttachment || !meta.hasImage)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [_timeRow(context)]),
            ),
        ],
      ]),
    );

    final chips = ReactionChips(meta: meta, onToggle: onReactionToggle);
    final stack = Stack(clipBehavior: Clip.none, children: [
      Positioned(
        bottom: -9,
        right: 16,
        child: Material(color: Colors.transparent, child: chips),
      ),
      bubble,
    ]);
    // Reserve room below the bubble when reaction chips exist.
    final content = meta.reactions.entries.any((e) => e.value > 0)
        ? Padding(padding: const EdgeInsets.only(bottom: 10), child: stack)
        : stack;

    final gesture = GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      behavior: HitTestBehavior.opaque,
      child: content,
    );

    if (onReply == null || selecting || meta.deleted) {
      return Align(alignment: meta.own ? Alignment.centerRight : Alignment.centerLeft, child: gesture);
    }

    return Align(
      alignment: meta.own ? Alignment.centerRight : Alignment.centerLeft,
      child: Dismissible(
        key: ValueKey('swipe-${meta.id}'),
        direction: DismissDirection.startToEnd,
        background: Container(
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.symmetric(horizontal: 18),
          decoration: BoxDecoration(
            color: chatGold.withValues(alpha: .25),
            borderRadius: BorderRadius.circular(14),
          ),
          child: const Icon(Icons.reply, color: chatGold),
        ),
        confirmDismiss: (_) async {
          HapticFeedback.lightImpact();
          onReply?.call();
          return false;
        },
        child: gesture,
      ),
    );
  }
}

/// Fullscreen photo viewer with pinch zoom.
class ImageViewerPage extends StatefulWidget {
  const ImageViewerPage({required this.resolve, required this.title, super.key});
  final Future<String> Function() resolve;
  final String title;

  @override
  State<ImageViewerPage> createState() => _ImageViewerPageState();
}

class _ImageViewerPageState extends State<ImageViewerPage> {
  late Future<String> _future;

  @override
  void initState() {
    super.initState();
    _future = widget.resolve();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(backgroundColor: Colors.black, foregroundColor: Colors.white, title: Text(widget.title)),
        body: Center(
          child: FutureBuilder<String>(
            future: _future,
            builder: (context, snapshot) => snapshot.hasData
                ? InteractiveViewer(
                    minScale: 0.5,
                    maxScale: 6,
                    child: Image.file(File(snapshot.data!), fit: BoxFit.contain,
                        errorBuilder: (_, __, ___) => const Icon(Icons.broken_image, size: 64, color: Colors.white54)),
                  )
                : const CircularProgressIndicator(),
          ),
        ),
      );
}

/// Central controller so only one voice bubble plays at a time.
class VoicePlayerController {
  final Map<String, AudioPlayer> _players = {};
  final Set<String> _loaded = {};
  String? _activeId;
  AudioPlayer? _activePlayer;
  final ValueNotifier<int> version = ValueNotifier<int>(0);

  bool isPlaying(String id) => _activeId == id && (_activePlayer?.playing ?? false);
  AudioPlayer? get activePlayer => _activePlayer;

  Future<void> toggle(String id, Future<String> Function() resolve) async {
    if (_activeId == id && _activePlayer != null) {
      if (_activePlayer!.playing) {
        await _activePlayer!.pause();
      } else {
        _activePlayer!.play();
      }
      version.value++;
      return;
    }
    try {
      await _activePlayer?.pause();
      await _activePlayer?.seek(Duration.zero);
    } catch (_) {}
    _activeId = id;
    _activePlayer = _players[id];
    version.value++;
    final player = _players.putIfAbsent(id, () => AudioPlayer());
    if (!_loaded.contains(id)) {
      final source = await resolve();
      await player.setUrl(source);
      _loaded.add(id);
    }
    player.play();
    version.value++;
  }

  void refresh() => version.value++;

  void dispose() {
    for (final player in _players.values) {
      player.dispose();
    }
    _players.clear();
    _loaded.clear();
    _activePlayer = null;
    _activeId = null;
  }
}

/// Playable voice bubble: play/pause button, live progress, and duration.
class VoiceBubble extends StatefulWidget {
  const VoiceBubble({required this.meta, required this.controller, required this.resolve, super.key});
  final MessageMeta meta;
  final VoicePlayerController? controller;
  final Future<String> Function(String messageId)? resolve;

  @override
  State<VoiceBubble> createState() => _VoiceBubbleState();
}

class _VoiceBubbleState extends State<VoiceBubble> {
  String? _error;

  Future<String> _resolve() async {
    final controller = widget.controller;
    final resolver = widget.resolve;
    final local = widget.meta.attachmentLocalPath;
    if (local != null && File(local).existsSync()) return File(local).uri.toString();
    if (controller == null || resolver == null) {
      throw Exception('Sumber audio tidak tersedia');
    }
    return resolver(widget.meta.id);
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    if (controller == null || _error != null) {
      return Row(mainAxisSize: MainAxisSize.min, children: [
        const Icon(Icons.mic_none, size: 26, color: chatGold),
        const SizedBox(width: 6),
        Text(_error ?? 'Pesan suara', style: Theme.of(context).textTheme.labelMedium),
      ]);
    }
    return ValueListenableBuilder<int>(
      valueListenable: controller.version,
      builder: (context, _, __) {
        final playing = controller.isPlaying(widget.meta.id);
        final player = playing ? controller.activePlayer : null;
        return SizedBox(
          width: 220,
          child: Row(children: [
            GestureDetector(
              onTap: () async {
                try {
                  await controller.toggle(widget.meta.id, _resolve);
                } catch (_) {
                  setState(() => _error = 'Audio tidak dapat diputar');
                }
              },
              child: Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(color: chatGold.withValues(alpha: .4), shape: BoxShape.circle),
                child: Icon(playing ? Icons.pause : Icons.play_arrow, color: chatGold.darkenFor(context)),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (player != null)
                  StreamBuilder<Duration>(
                    stream: player.positionStream,
                    builder: (context, snap) => LinearProgressIndicator(
                      value: player.duration == null || player.duration!.inMilliseconds == 0
                          ? 0
                          : (snap.data?.inMilliseconds ?? 0) / player.duration!.inMilliseconds,
                      minHeight: 3,
                      borderRadius: BorderRadius.circular(3),
                      color: chatGold,
                      backgroundColor: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: .4),
                    ),
                  )
                else
                  LinearProgressIndicator(
                    value: 0,
                    minHeight: 3,
                    color: chatGold,
                    backgroundColor: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: .4),
                  ),
                const SizedBox(height: 3),
                if (player != null)
                  StreamBuilder<Duration>(
                    stream: player.positionStream,
                    builder: (context, snap) => Text(
                      _label(snap.data ?? Duration.zero, player.duration),
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                  )
                else
                  const Text('Pesan suara', style: TextStyle(fontSize: 11)),
              ]),
            ),
          ]),
        );
      },
    );
  }

  String _label(Duration position, Duration? total) {
    String two(int v) => v.toString().padLeft(2, '0');
    final remaining = (total ?? position) - position;
    final m = remaining.inMinutes;
    final s = remaining.inSeconds % 60;
    return '${two(m)}:${two(s)}';
  }
}

enum MessageSheetAction { reply, forward, star, copy, info, edit, pin, delete }

class MessageSheetResult {
  const MessageSheetResult({this.emoji, this.action});
  final String? emoji;
  final MessageSheetAction? action;
}

const kReactionEmojis = ['👍', '❤️', '😂', '😮', '😢', '🙏'];

/// WhatsApp-style long-press sheet: emoji row on top, actions below.
Future<MessageSheetResult?> showMessageActionsSheet(
  BuildContext context, {
  required bool own,
  required bool hasText,
  required bool canPin,
  required bool canEdit,
}) {
  return showModalBottomSheet<MessageSheetResult>(
    context: context,
    showDragHandle: true,
    builder: (sheetContext) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
          child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
            for (final emoji in kReactionEmojis)
              GestureDetector(
                onTap: () => Navigator.pop(sheetContext, MessageSheetResult(emoji: emoji)),
                child: Padding(padding: const EdgeInsets.all(6), child: Text(emoji, style: const TextStyle(fontSize: 26))),
              ),
          ]),
        ),
        ListTile(
          leading: const Icon(Icons.reply),
          title: const Text('Balas'),
          onTap: () => Navigator.pop(sheetContext, const MessageSheetResult(action: MessageSheetAction.reply)),
        ),
        ListTile(
          leading: const Icon(Icons.shortcut),
          title: const Text('Teruskan'),
          onTap: () => Navigator.pop(sheetContext, const MessageSheetResult(action: MessageSheetAction.forward)),
        ),
        ListTile(
          leading: const Icon(Icons.star_border),
          title: const Text('Bintangi'),
          onTap: () => Navigator.pop(sheetContext, const MessageSheetResult(action: MessageSheetAction.star)),
        ),
        if (hasText)
          ListTile(
            leading: const Icon(Icons.copy),
            title: const Text('Salin'),
            onTap: () => Navigator.pop(sheetContext, const MessageSheetResult(action: MessageSheetAction.copy)),
          ),
        if (canPin)
          ListTile(
            leading: const Icon(Icons.push_pin_outlined),
            title: const Text('Sematkan'),
            onTap: () => Navigator.pop(sheetContext, const MessageSheetResult(action: MessageSheetAction.pin)),
          ),
        if (own && canEdit)
          ListTile(
            leading: const Icon(Icons.edit_outlined),
            title: const Text('Edit'),
            onTap: () => Navigator.pop(sheetContext, const MessageSheetResult(action: MessageSheetAction.edit)),
          ),
        if (own)
          ListTile(
            leading: const Icon(Icons.info_outline),
            title: const Text('Info pesan'),
            onTap: () => Navigator.pop(sheetContext, const MessageSheetResult(action: MessageSheetAction.info)),
          ),
        ListTile(
          leading: const Icon(Icons.delete_outline),
          title: const Text('Hapus'),
          onTap: () => Navigator.pop(sheetContext, const MessageSheetResult(action: MessageSheetAction.delete)),
        ),
      ]),
    ),
  );
}

/// Bottom sheet offering the two deletion scopes.
Future<String?> showDeleteOptionsSheet(BuildContext context, {required bool allowForEveryone}) {
  return showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (sheetContext) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(
          leading: const Icon(Icons.delete_outline),
          title: const Text('Hapus untuk saya'),
          subtitle: const Text('Pesan hanya dihapus di perangkat ini'),
          onTap: () => Navigator.pop(sheetContext, 'me'),
        ),
        if (allowForEveryone)
          ListTile(
            leading: const Icon(Icons.delete_forever),
            title: const Text('Hapus untuk semua'),
            subtitle: const Text('Pesan dihapus untuk semua anggota chat'),
            onTap: () => Navigator.pop(sheetContext, 'everyone'),
          ),
      ]),
    ),
  );
}

/// Overlay shown while the microphone is held.
class RecordingOverlay extends StatelessWidget {
  const RecordingOverlay({required this.seconds, required this.cancelled, required this.onCancel, super.key});
  final int seconds;
  final bool cancelled;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    String two(int v) => v.toString().padLeft(2, '0');
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Row(children: [
        Icon(cancelled ? Icons.delete : Icons.keyboard_voice, color: cancelled ? Colors.red : chatGold),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            cancelled ? 'Lepaskan untuk membatalkan' : 'Merekam pesan suara… ${two(seconds ~/ 60)}:${two(seconds % 60)}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: cancelled ? Colors.red : null),
          ),
        ),
        TextButton(onPressed: onCancel, child: const Text('Batal')),
      ]),
    );
  }
}

/// Pill-shaped composer with attachment, camera, text field, mic, and send.
class ChatInputBar extends StatefulWidget {
  const ChatInputBar({
    required this.controller,
    required this.onSend,
    required this.onPickAttachment,
    required this.onTakePhoto,
    required this.enabled,
    this.hintText = 'Tulis pesan',
    this.sending = false,
    this.onMicStart,
    this.onMicMove,
    this.onMicEnd,
    super.key,
  });

  final TextEditingController controller;
  final VoidCallback onSend;
  final VoidCallback onPickAttachment;
  final VoidCallback onTakePhoto;
  final bool enabled;
  final String hintText;
  final bool sending;
  final VoidCallback? onMicStart;
  final ValueChanged<double>? onMicMove;
  final void Function(bool cancelled)? onMicEnd;

  @override
  State<ChatInputBar> createState() => _ChatInputBarState();
}

class _ChatInputBarState extends State<ChatInputBar> {
  Offset? _longPressStart;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onTextChanged);
  }

  @override
  void didUpdateWidget(covariant ChatInputBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onTextChanged);
      widget.controller.addListener(_onTextChanged);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onTextChanged);
    super.dispose();
  }

  void _onTextChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final empty = widget.controller.text.trim().isEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
      child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Expanded(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(26),
            ),
            child: Row(mainAxisSize: MainAxisSize.max, crossAxisAlignment: CrossAxisAlignment.end, children: [
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: widget.enabled ? widget.onPickAttachment : null,
                icon: const Icon(Icons.attach_file),
                tooltip: 'Lampirkan',
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: widget.enabled ? widget.onTakePhoto : null,
                icon: const Icon(Icons.camera_alt_outlined),
                tooltip: 'Kamera',
              ),
              Expanded(
                child: TextField(
                  controller: widget.controller,
                  enabled: widget.enabled,
                  minLines: 1,
                  maxLines: 5,
                  maxLength: 10000,
                  textInputAction: TextInputAction.newline,
                  decoration: InputDecoration(
                    hintText: widget.hintText,
                    counterText: '',
                    border: InputBorder.none,
                    contentPadding: const EdgeInsets.symmetric(vertical: 13),
                  ),
                ),
              ),
              if (!(empty && widget.onMicStart != null))
                IconButton(
                  visualDensity: VisualDensity.compact,
                  onPressed: widget.sending ? null : widget.onSend,
                  icon: widget.sending
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : Icon(Icons.send, color: chatGold.darkenFor(context)),
                  tooltip: 'Kirim',
                ),
              if (empty && widget.onMicStart != null && widget.enabled)
                GestureDetector(
                  onLongPressStart: (details) {
                    _longPressStart = details.globalPosition;
                    widget.onMicStart?.call();
                  },
                  onLongPressMoveUpdate: (details) {
                    if (_longPressStart != null) {
                      widget.onMicMove?.call(details.globalPosition.dx - _longPressStart!.dx);
                    }
                  },
                  onLongPressEnd: (details) {
                    final dx = _longPressStart == null ? 0 : details.globalPosition.dx - _longPressStart!.dx;
                    widget.onMicEnd?.call(dx < -90);
                    _longPressStart = null;
                  },
                  child: const Padding(
                    padding: EdgeInsets.all(9),
                    child: Icon(Icons.keyboard_voice),
                  ),
                ),
            ]),
          ),
        ),
      ]),
    );
  }
}

extension ChatGoldColor on Color {
  /// Gold is light; on bright surfaces use a darker tone for text/icons.
  Color darkenFor(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark ? chatGold : const Color(0xFF9C6F1C);
}

/// Subtitle shown under a chat title: typing first, then presence.
class ChatSubtitle extends StatelessWidget {
  const ChatSubtitle({required this.typing, this.online, this.fallback, this.groupSubtitle, super.key});
  final bool typing;
  final bool? online;
  final String? fallback;
  final String? groupSubtitle;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.labelSmall;
    if (typing) {
      return Text('sedang mengetik…', maxLines: 1, overflow: TextOverflow.ellipsis, style: style?.copyWith(color: chatGold, fontStyle: FontStyle.italic));
    }
    if (online == true) return Text('Online', maxLines: 1, overflow: TextOverflow.ellipsis, style: style?.copyWith(color: chatGold));
    return Text(groupSubtitle ?? fallback ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, style: style);
  }
}

/// Copies text and confirms with a snackbar.
void copyText(BuildContext context, String text) {
  Clipboard.setData(ClipboardData(text: text));
  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Disalin ke papan klip'), duration: Duration(seconds: 1)));
}
