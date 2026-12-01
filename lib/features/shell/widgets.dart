// Componenti condivisi: avatar con stato linea + presenza, paginatore, badge.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/l10n.dart';
import '../../app/theme.dart';
import '../../core/pbx/pbx_connection.dart' show ExtensionLive, LiveState;
import '../../core/platform/audio_player.dart';
import '../../core/sip/sip_engine.dart';

/// Iniziali delle parole che cominciano con una lettera ('' per "305", "*2").
String initialsOf(String name) => name
    .split(RegExp(r'\s+'))
    .where(
      (w) => w.isNotEmpty && RegExp(r'\p{L}', unicode: true).hasMatch(w[0]),
    )
    .map((w) => w[0])
    .take(2)
    .join()
    .toUpperCase();

/// Il nome non dice niente di più del numero ("208", "211 211"): si mostra
/// solo il numero, senza doppioni.
bool nameIsNumber(String name, String number) {
  final words = name.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
  return words.isEmpty || words.every((w) => w == number);
}

/// Iniziali, oppure un'icona se il nome è solo un numero o un codice.
Widget initialsOrIcon(
  String name, {
  required TextStyle style,
  IconData icon = Icons.dialpad_rounded,
}) {
  final i = initialsOf(name);
  return i.isEmpty
      ? Icon(icon, size: (style.fontSize ?? 14) * 1.15, color: style.color)
      : Text(i, style: style);
}

/// Stato linea (BLF) a parole, per tooltip e lettori di schermo.
String blfLabel(BlfStatus? s) => switch (s) {
  BlfStatus.idle => tr('Libero'),
  BlfStatus.busy => tr('Occupato'),
  BlfStatus.ringing => tr('Squilla'),
  BlfStatus.offline => tr('Non registrato'),
  _ => tr('Stato sconosciuto'),
};

/// Stati di presenza Yeastar, nell'ordine dei menu.
const presenceStatuses = [
  'available',
  'away',
  'business_trip',
  'do_not_disturb',
  'lunch',
  'off_work',
];

/// Presenza Yeastar: (icona, colore, etichetta); null se assente.
(IconData, Color, String)? presenceOf(DrinColors c, String presence) =>
    switch (presence) {
      'available' => (Icons.check_circle_rounded, c.ok, tr('Disponibile')),
      'away' => (Icons.schedule_rounded, c.presenceAway, tr('Assente')),
      'business_trip' => (Icons.flight_rounded, c.accent, tr('In trasferta')),
      'do_not_disturb' => (
        Icons.do_not_disturb_on_rounded,
        c.busy,
        tr('Non disturbare'),
      ),
      'lunch' => (Icons.restaurant_rounded, c.presenceLunch, tr('Pausa pranzo')),
      'off_work' => (
        Icons.bedtime_rounded,
        c.presenceOffWork,
        tr('Fuori ufficio'),
      ),
      _ => null,
    };

/// Struttura da telefono (DESIGN.md §7): sotto i 600 px logici.
bool isPhoneLayout(BuildContext context) => MediaQuery.sizeOf(context).width < 600;

/// Riquadro di una sezione: pannello bordato su desktop e tablet; sul
/// telefono la sezione occupa la pagina (il titolo sta nella barra in alto).
class SectionFrame extends StatelessWidget {
  const SectionFrame({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = context.drin;
    if (isPhoneLayout(context)) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(
          DrinSpace.s4,
          DrinSpace.s2,
          DrinSpace.s4,
          0,
        ),
        child: child,
      );
    }
    return Container(
      margin: const EdgeInsets.all(DrinSpace.s4),
      padding: const EdgeInsets.all(DrinSpace.s4),
      decoration: BoxDecoration(
        color: c.surface,
        border: Border.all(color: c.line),
        borderRadius: BorderRadius.circular(DrinRadius.panel),
      ),
      child: child,
    );
  }
}

/// Avatar con anello = stato linea e simbolo in basso a destra = presenza.
class StatusAvatar extends StatelessWidget {
  const StatusAvatar({
    super.key,
    required this.name,
    this.blf,
    this.presence = '',
    this.size = 40,
    this.stale = false,
    this.badgeBg,
    this.details = const [],
  });
  final String name;
  final BlfStatus? blf;

  /// Righe in più nella scheda che compare al passaggio (email, cellulare):
  /// con queste il tooltip diventa una piccola scheda con nome e stato.
  final List<(IconData, String)> details;

  /// Ultimo stato noto, non ancora confermato dal PBX: anello attenuato.
  final bool stale;
  final String presence;
  final double size;

  /// Colore di stacco attorno al bollino di presenza (es. `c.card` su tessera).
  final Color? badgeBg;

  @override
  Widget build(BuildContext context) {
    final c = context.drin;
    final ring = switch (blf) {
      BlfStatus.idle => c.ok,
      BlfStatus.busy => c.busy,
      BlfStatus.ringing => c.ringing,
      _ => null,
    }?.withValues(alpha: stale ? 0.35 : 1);
    final offline = blf == BlfStatus.offline;
    final p = presenceOf(c, presence);
    final label = [
      blfLabel(blf),
      if (stale) tr('da confermare'),
      if (p != null) p.$3,
    ].join(' · ');
    final ink = DrinText.detail.copyWith(color: c.ink);
    return Tooltip(
      message: details.isEmpty ? label : null,
      richMessage: details.isEmpty
          ? null
          : TextSpan(
              style: ink,
              children: [
                TextSpan(
                  text: name,
                  style: DrinText.heading.copyWith(color: c.ink),
                ),
                if (label.isNotEmpty) TextSpan(text: '\n$label'),
                for (final (icon, text) in details) ...[
                  const TextSpan(text: '\n'),
                  WidgetSpan(
                    alignment: PlaceholderAlignment.middle,
                    child: Padding(
                      padding: const EdgeInsets.only(right: DrinSpace.s1),
                      child: Icon(icon, size: 14, color: c.muted),
                    ),
                  ),
                  TextSpan(text: text),
                ],
              ],
            ),
      child: Semantics(
        label: label,
        child: SizedBox(
          width: size + 6,
          height: size + 6,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              AnimatedContainer(
                duration: DrinMotion.of(context, DrinMotion.base),
                curve: DrinMotion.curve,
                width: size + 6,
                height: size + 6,
                padding: const EdgeInsets.all(2),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: ring ?? (offline ? c.line : Colors.transparent),
                    width: 2,
                  ),
                  boxShadow: blf == BlfStatus.ringing && ring != null
                      ? [
                          BoxShadow(
                            color: ring.withValues(alpha: 0.35),
                            blurRadius: 8,
                          ),
                        ]
                      : null,
                ),
                child: AnimatedOpacity(
                  duration: DrinMotion.of(context, DrinMotion.base),
                  opacity: offline ? 0.45 : 1,
                  child: CircleAvatar(
                    backgroundColor: c.avatar,
                    child: initialsOrIcon(
                      name,
                      style: TextStyle(
                        fontSize: size * 0.32,
                        fontWeight: FontWeight.w600,
                        color: c.ink,
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                right: -1,
                bottom: -1,
                child: AnimatedSwitcher(
                  duration: DrinMotion.of(context, DrinMotion.fast),
                  transitionBuilder: (child, anim) =>
                      ScaleTransition(scale: anim, child: child),
                  child: p == null
                      ? const SizedBox.shrink()
                      : Container(
                          key: ValueKey(presence),
                          decoration: BoxDecoration(
                            color: badgeBg ?? c.surface,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: badgeBg ?? c.surface,
                              width: 1.5,
                            ),
                          ),
                          child: Icon(
                            p.$1,
                            size: (size * 0.36).clamp(11.0, 16.0),
                            color: p.$2,
                          ),
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Transizione morbida (dissolvenza + leggero scorrimento) al cambio di sezione o scheda.
class AnimatedSectionSwitch extends StatelessWidget {
  const AnimatedSectionSwitch({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: DrinMotion.of(context, DrinMotion.base),
      switchInCurve: DrinMotion.curve,
      switchOutCurve: Curves.easeInCubic,
      layoutBuilder: (currentChild, previousChildren) => Stack(
        alignment: Alignment.topLeft,
        fit: StackFit.passthrough,
        children: [...previousChildren, ?currentChild],
      ),
      transitionBuilder: (child, anim) => FadeTransition(
        opacity: anim,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0, 0.018),
            end: Offset.zero,
          ).animate(anim),
          child: child,
        ),
      ),
      child: child,
    );
  }
}

/// Animazione d'ingresso per menu a tendina, popup di ricerca e tastierino.
class AnimatedPopup extends StatelessWidget {
  const AnimatedPopup({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: DrinMotion.of(context, DrinMotion.fast),
      curve: DrinMotion.curve,
      builder: (_, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, (1 - t) * -8),
          child: Transform.scale(
            scale: 0.96 + 0.04 * t,
            alignment: Alignment.topCenter,
            child: child,
          ),
        ),
      ),
      child: child,
    );
  }
}

/// Pulsante tondo di chiamata (solo simbolo, testo nel tooltip).
class CallIconButton extends StatelessWidget {
  const CallIconButton({
    super.key,
    required this.onPressed,
    this.tooltip,
    this.icon = Icons.call_rounded,
    this.backgroundColor,
    this.foregroundColor,
    this.size = DrinButtonSize.md,
    this.shrinkWrap = false,
  });
  final VoidCallback? onPressed;
  final String? tooltip;

  /// `Icons.videocam_rounded` per la videochiamata.
  final IconData icon;
  final Color? backgroundColor;
  final Color? foregroundColor;

  /// Taglia adattiva da token (`sm` 32 px nelle righe dense, `md` 36 px standard).
  final DrinButtonSize size;
  final bool shrinkWrap;

  @override
  Widget build(BuildContext context) {
    final c = context.drin;
    final bg = backgroundColor ?? c.panel;
    final fg = foregroundColor ?? c.primary;
    return Pressable(
      enabled: onPressed != null,
      child: IconButton.filledTonal(
        tooltip: tooltip ?? tr('Chiama'),
        style: DrinButtons.iconStyle(
          context,
          size: size,
          backgroundColor: bg,
          foregroundColor: fg,
          disabledBackgroundColor: bg.withValues(alpha: 0.4),
          shrinkWrap: shrinkWrap,
        ),
        onPressed: onPressed,
        icon: Icon(icon, size: DrinButtons.iconOf(size)),
      ),
    );
  }
}

/// Pressione "a molla" (DESIGN §5): il figlio si stringe a 0,94 mentre il
/// puntatore è giù e torna in `fast`; niente con "riduci movimento".
class Pressable extends StatefulWidget {
  const Pressable({super.key, required this.child, this.enabled = true});
  final Widget child;
  final bool enabled;

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _down = false;

  void _set(bool v) {
    if (widget.enabled && _down != v) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (_) => _set(true),
    onPointerUp: (_) => _set(false),
    onPointerCancel: (_) => _set(false),
    child: AnimatedScale(
      scale: _down ? 0.94 : 1,
      duration: DrinMotion.of(context, DrinMotion.fast),
      curve: Curves.easeOutBack,
      child: widget.child,
    ),
  );
}

/// Badge numerico per la barra laterale.
class CountBadge extends StatelessWidget {
  const CountBadge(this.count, {super.key, this.alert = false});
  final int count;
  final bool alert;

  @override
  Widget build(BuildContext context) {
    final c = context.drin;
    // Il numero che cambia entra con una piccola scala (DrinMotion.base).
    return AnimatedSwitcher(
      duration: DrinMotion.of(context, DrinMotion.base),
      switchInCurve: DrinMotion.curve,
      transitionBuilder: (child, anim) => FadeTransition(
        opacity: anim,
        child: ScaleTransition(
          scale: Tween(begin: 0.7, end: 1.0).animate(anim),
          child: child,
        ),
      ),
      child: count <= 0
          ? const SizedBox.shrink(key: ValueKey(0))
          : Container(
              key: ValueKey(count),
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
              decoration: BoxDecoration(
                color: alert ? c.busy : c.keyBtn,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                '$count',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: alert ? c.onBusy : c.text,
                ),
              ),
            ),
    );
  }
}

/// Elenco lungo diviso in pagine: restituisce la fetta e disegna il pager.
class Pager extends StatelessWidget {
  const Pager({
    super.key,
    required this.total,
    required this.page,
    required this.pageSize,
    required this.onPage,
  });
  final int total;
  final int page;
  final int pageSize;
  final ValueChanged<int> onPage;

  int get pages => total == 0 ? 1 : (total + pageSize - 1) ~/ pageSize;

  static List<T> slice<T>(List<T> list, int page, int pageSize) {
    final start = page * pageSize;
    if (start >= list.length) return const [];
    return list.sublist(start, (start + pageSize).clamp(0, list.length));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.drin;
    if (pages <= 1) return const SizedBox.shrink();
    // Al più 7 numeri: prima, ultima e vicine a quella corrente.
    final shown = <int>{
      0,
      pages - 1,
      for (var i = page - 2; i <= page + 2; i++)
        if (i >= 0 && i < pages) i,
    }.toList()..sort();
    final from = page * pageSize + 1;
    final to = ((page + 1) * pageSize).clamp(0, total);
    Widget num(int i) {
      final on = i == page;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: Material(
          color: on ? c.keyBtn : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => onPage(i),
            child: Container(
              constraints: const BoxConstraints(minWidth: 34, minHeight: 32),
              alignment: Alignment.center,
              child: Text(
                '${i + 1}',
                style: TextStyle(
                  color: on ? c.accent : c.text,
                  fontWeight: on ? FontWeight.w700 : FontWeight.w400,
                ),
              ),
            ),
          ),
        ),
      );
    }

    final items = <Widget>[];
    for (var k = 0; k < shown.length; k++) {
      if (k > 0 && shown[k] - shown[k - 1] > 1) {
        items.add(Text('…', style: TextStyle(color: c.muted)));
      }
      items.add(num(shown[k]));
    }
    return Row(
      children: [
        Text(
          tr('{a}–{b} di {n}', {'a': from, 'b': to, 'n': total}),
          style: TextStyle(fontSize: 12, color: c.muted),
        ),
        const Spacer(),
        IconButton(
          tooltip: tr('Pagina precedente'),
          onPressed: page > 0 ? () => onPage(page - 1) : null,
          icon: const Icon(Icons.chevron_left_rounded),
        ),
        ...items,
        IconButton(
          tooltip: tr('Pagina successiva'),
          onPressed: page < pages - 1 ? () => onPage(page + 1) : null,
          icon: const Icon(Icons.chevron_right_rounded),
        ),
      ],
    );
  }
}

/// Voce di un menu contestuale: icona, testo, azione (null = disattivata).
typedef MenuAction = (IconData, String, VoidCallback?);

/// Menu del tasto destro nel punto [at]: stesse righe del menu account
/// (icona `muted` a sinistra, testo `body`).
Future<void> showActionsMenu(
  BuildContext context,
  Offset at,
  List<MenuAction?> actions,
) {
  final c = context.drin;
  return showMenu<void>(
    context: context,
    constraints: const BoxConstraints(minWidth: 192, maxWidth: 340),
    position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
    items: [
      for (final a in actions)
        if (a == null)
          const PopupMenuDivider()
        else
          PopupMenuItem<void>(
            height: 40,
            enabled: a.$3 != null,
            onTap: a.$3,
            child: Row(
              children: [
                Icon(a.$1, size: 18, color: c.muted),
                const SizedBox(width: DrinSpace.s3),
                Flexible(child: Text(a.$2, overflow: TextOverflow.ellipsis)),
              ],
            ),
          ),
    ],
  );
}

/// Copia [text] negli appunti e lo dice con un avviso breve.
void copyWithToast(BuildContext context, String text) {
  Clipboard.setData(ClipboardData(text: text));
  ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(tr('Copiato: {t}', {'t': text})),
        duration: const Duration(seconds: 2),
      ),
    );
}

/// Azione "Copia numero" pronta per [showActionsMenu].
MenuAction copyAction(BuildContext context, String number) => (
  Icons.content_copy_rounded,
  tr('Copia numero'),
  number.isEmpty ? null : () => copyWithToast(context, number),
);

/// Legenda dei simboli: anello dell'avatar = stato della linea, simbolo in
/// basso a destra = presenza Yeastar.
Future<void> showStatusLegend(BuildContext context) => showDialog<void>(
  context: context,
  builder: (ctx) {
    final c = ctx.drin;
    Widget row(Widget symbol, String label) => Padding(
      padding: const EdgeInsets.symmetric(vertical: DrinSpace.s1),
      child: Row(
        children: [
          SizedBox(width: 28, child: Center(child: symbol)),
          const SizedBox(width: DrinSpace.s3),
          Text(label, style: DrinText.body.copyWith(color: c.ink)),
        ],
      ),
    );
    Widget ring(Color? color) => Container(
      width: 18,
      height: 18,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: color ?? c.line, width: 2),
      ),
    );
    Widget head(String t) => Padding(
      padding: const EdgeInsets.only(top: DrinSpace.s3, bottom: DrinSpace.s1),
      child: Text(t, style: DrinText.label.copyWith(color: c.muted)),
    );
    return AlertDialog(
      title: Text(tr('Legenda degli stati')),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            head(tr('Anello: stato della linea')),
            row(ring(c.ok), tr('Libero')),
            row(ring(c.busy), tr('Occupato')),
            row(ring(c.ringing), tr('Squilla')),
            row(ring(null), tr('Non registrato')),
            head(tr('Simbolo: presenza')),
            for (final st in presenceStatuses)
              if (presenceOf(c, st) case final p?)
                row(Icon(p.$1, size: 18, color: p.$2), p.$3),
          ],
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(ctx),
          child: Text(tr('Chiudi')),
        ),
      ],
    );
  },
);

/// Conferma prima di un'azione che non si annulla: pulsante in `busy`.
Future<bool> confirmDanger(
  BuildContext context, {
  required String title,
  required String body,
  required String action,
}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) {
      final c = ctx.drin;
      return AlertDialog(
        icon: Icon(Icons.warning_amber_rounded, color: c.busy),
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Annulla')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: c.busy,
              foregroundColor: c.onBusy,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(action),
          ),
        ],
      );
    },
  );
  return ok ?? false;
}

/// Comparsa (DESIGN §5): dissolvenza + 4 px dal basso in `base`, una volta
/// sola quando l'elemento nasce (es. una chiamata nuova in una lista).
class FadeIn extends StatelessWidget {
  const FadeIn({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: 1),
    duration: DrinMotion.of(context, DrinMotion.base),
    curve: DrinMotion.curve,
    builder: (_, t, child) => Opacity(
      opacity: t,
      child: Transform.translate(offset: Offset(0, 4 * (1 - t)), child: child),
    ),
    child: child,
  );
}

/// Segnaposto di caricamento: righe `panel` ferme (niente luccichio in loop,
/// DESIGN §5) al posto dello spinner, così la tabella non "salta".
class SkeletonRows extends StatelessWidget {
  const SkeletonRows({super.key, this.rows = 8});
  final int rows;

  @override
  Widget build(BuildContext context) {
    final c = context.drin;
    Widget bar(double w) => Container(
      width: w,
      height: 12,
      decoration: BoxDecoration(
        color: c.panel,
        borderRadius: BorderRadius.circular(DrinRadius.pill),
      ),
    );
    return Column(
      children: [
        for (var i = 0; i < rows; i++)
          Container(
            height: 52,
            padding: const EdgeInsets.symmetric(horizontal: DrinSpace.s3),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: c.line)),
            ),
            child: Row(
              children: [
                bar(72),
                const SizedBox(width: DrinSpace.s6),
                bar(i.isEven ? 180 : 140),
                const Spacer(),
                bar(64),
                const SizedBox(width: DrinSpace.s5),
                bar(40),
              ],
            ),
          ),
      ],
    );
  }
}

/// Simbolo, colore e parola di uno stato di chiamata dal vivo.
(IconData, Color, String) liveLook(DrinColors c, LiveState s) => switch (s) {
  LiveState.talking => (Icons.call_rounded, c.busy, tr('In conversazione')),
  LiveState.hold => (Icons.pause_rounded, c.away, tr('In attesa')),
  LiveState.ringing => (
    Icons.ring_volume_rounded,
    c.squilloLine,
    tr('Squilla'),
  ),
  LiveState.calling => (
    Icons.call_made_rounded,
    c.primary,
    tr('Sta chiamando'),
  ),
};

/// Segnalino "sta parlando con…" (eventi 30011): pillola col colore dello
/// stato, nome dell'altro capo e durata che scorre; [dense] = solo simbolo e
/// durata (liste strette).
class LiveChip extends StatefulWidget {
  const LiveChip(
    this.live, {
    super.key,
    this.otherName = '',
    this.dense = false,
  });
  final ExtensionLive live;
  final String otherName;
  final bool dense;

  @override
  State<LiveChip> createState() => _LiveChipState();
}

class _LiveChipState extends State<LiveChip> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  static String _two(int n) => n.toString().padLeft(2, '0');

  @override
  Widget build(BuildContext context) {
    final c = context.drin;
    final l = widget.live;
    final (icon, color, word) = liveLook(c, l.state);
    final d = DateTime.now().difference(l.since);
    final time = d.inHours > 0
        ? '${d.inHours}:${_two(d.inMinutes % 60)}:${_two(d.inSeconds % 60)}'
        : '${_two(d.inMinutes)}:${_two(d.inSeconds % 60)}';
    final who = widget.otherName.isNotEmpty
        ? (l.other.isNotEmpty && widget.otherName != l.other
              ? '${widget.otherName} (${l.other})'
              : widget.otherName)
        : l.other;
    return Tooltip(
      message: who.isEmpty ? '$word · $time' : '$word · $who · $time',
      child: Container(
        height: 22,
        padding: const EdgeInsets.symmetric(horizontal: DrinSpace.s2),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.14),
          border: Border.all(color: color.withValues(alpha: 0.5)),
          borderRadius: BorderRadius.circular(DrinRadius.pill),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Icon(icon, size: 12, color: color),
            if (!widget.dense && who.isNotEmpty) ...[
              const SizedBox(width: DrinSpace.s1),
              Flexible(
                child: Text(
                  who,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  strutStyle: const StrutStyle(
                    fontSize: 12,
                    height: 1.15,
                    forceStrutHeight: true,
                  ),
                  style: DrinText.label.copyWith(color: c.ink, height: 1.15),
                ),
              ),
            ],
            const SizedBox(width: DrinSpace.s1),
            Text(
              time,
              strutStyle: const StrutStyle(
                fontSize: 11,
                height: 1.15,
                forceStrutHeight: true,
              ),
              style: DrinText.number.copyWith(
                fontSize: 11,
                color: c.ink,
                height: 1.15,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Segnalino del menu "Chiamate in corso": spia con alone e numero delle
/// conversazioni contemporanee sul PBX (`busy`); se ci sono solo squilli,
/// il numero degli squilli in `squilloLine`. Niente se il sistema è quieto.
class LiveBadge extends StatelessWidget {
  const LiveBadge({super.key, required this.talking, required this.ringing});
  final int talking;
  final int ringing;

  @override
  Widget build(BuildContext context) {
    final c = context.drin;
    final n = talking > 0 ? talking : ringing;
    final color = talking > 0 ? c.busy : c.squilloLine;
    final tip = [
      if (talking > 0)
        talking == 1
            ? tr('1 conversazione in corso')
            : tr('{n} conversazioni in corso', {'n': talking}),
      if (ringing > 0)
        ringing == 1
            ? tr('1 chiamata squilla')
            : tr('{n} chiamate squillano', {'n': ringing}),
    ].join(' · ');
    return AnimatedSwitcher(
      duration: DrinMotion.of(context, DrinMotion.base),
      transitionBuilder: (child, anim) => FadeTransition(
        opacity: anim,
        child: ScaleTransition(
          scale: Tween(begin: 0.7, end: 1.0).animate(anim),
          child: child,
        ),
      ),
      child: n == 0
          ? const SizedBox.shrink(key: ValueKey('quiet'))
          : Tooltip(
              key: ValueKey((n, talking > 0)),
              message: tip,
              child: Container(
                padding: const EdgeInsets.fromLTRB(6, 1, 8, 1),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.14),
                  border: Border.all(color: color.withValues(alpha: 0.6)),
                  borderRadius: BorderRadius.circular(DrinRadius.pill),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Spia "dal vivo" con alone (DESIGN §4), ferma.
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: color,
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: color.withValues(alpha: 0.6),
                            blurRadius: 6,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      '$n',
                      style: DrinText.label.copyWith(
                        color: c.ink,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    if (talking > 0 && ringing > 0) ...[
                      const SizedBox(width: 4),
                      Icon(
                        Icons.ring_volume_rounded,
                        size: 11,
                        color: c.squilloLine,
                      ),
                    ],
                  ],
                ),
              ),
            ),
    );
  }
}

/// Barra compatta di riproduzione + scaricamento per messaggi vocali e
/// registrazioni di chiamata (condivide un solo [InAppAudioPlayer]).
class InlineAudioPlayerBar extends StatefulWidget {
  const InlineAudioPlayerBar({
    super.key,
    required this.player,
    required this.trackKey,
    required this.resolveFile,
    this.fallbackDurationSec = 0,
    this.onDownload,
    this.compact = false,
  });

  final InAppAudioPlayer player;
  final String trackKey;
  final Future<File> Function() resolveFile;
  final int fallbackDurationSec;
  final Future<void> Function()? onDownload;
  final bool compact;

  @override
  State<InlineAudioPlayerBar> createState() => _InlineAudioPlayerBarState();
}

class _InlineAudioPlayerBarState extends State<InlineAudioPlayerBar> {
  bool _downloading = false;

  static String _mmss(int ms) {
    final s = (ms < 0 ? 0 : ms) ~/ 1000;
    final m = s ~/ 60;
    final rem = s % 60;
    return '${m.toString().padLeft(2, '0')}:${rem.toString().padLeft(2, '0')}';
  }

  Future<void> _download() async {
    final fn = widget.onDownload;
    if (fn == null || _downloading) return;
    setState(() => _downloading = true);
    try {
      await fn();
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.drin;
    return ListenableBuilder(
      listenable: widget.player,
      builder: (_, _) {
        final active = widget.player.isActive(widget.trackKey);
        final loading = active && widget.player.isLoading;
        final playing = active && widget.player.isPlaying;
        final totalMs = active && widget.player.durationMs > 0
            ? widget.player.durationMs
            : widget.fallbackDurationSec * 1000;
        final posMs = active
            ? widget.player.positionMs.clamp(0, totalMs > 0 ? totalMs : 0)
            : 0;

        Widget buildPlayBtn() => IconButton(
          tooltip: playing ? tr('Pausa') : tr('Ascolta'),
          onPressed: loading
              ? null
              : () => widget.player.togglePlay(
                  widget.trackKey,
                  widget.resolveFile,
                ),
          style: DrinButtons.iconStyle(
            context,
            size: DrinButtonSize.sm,
            backgroundColor: c.primary.withValues(alpha: 0.14),
            foregroundColor: c.primary,
            shrinkWrap: true,
          ),
          icon: loading
              ? SizedBox(
                  width: 15,
                  height: 15,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: c.primary,
                  ),
                )
              : Icon(
                  playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  size: DrinButtons.iconOf(DrinButtonSize.sm) + 2,
                ),
        );

        Widget buildSlider(double trackPad) => SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 3,
            padding: EdgeInsets.symmetric(horizontal: trackPad),
            thumbShape: RoundSliderThumbShape(
              enabledThumbRadius: widget.compact ? 5 : 6,
            ),
            overlayShape: RoundSliderOverlayShape(
              overlayRadius: widget.compact ? 10 : 12,
            ),
          ),
          child: Slider(
            value: totalMs > 0 ? posMs.toDouble() : 0,
            max: totalMs > 0 ? totalMs.toDouble() : 1,
            onChanged: totalMs > 0
                ? (v) => widget.player.seek(v.round())
                : null,
          ),
        );

        final timeText = Text(
          '${_mmss(posMs)}${totalMs > 0 ? ' / ${_mmss(totalMs)}' : ''}',
          style: DrinText.number.copyWith(fontSize: 12, color: c.muted),
        );

        final stopBtn = IconButton(
          tooltip: tr('Ferma'),
          onPressed: widget.player.stop,
          icon: Icon(
            Icons.stop_rounded,
            size: DrinButtons.iconOf(DrinButtonSize.sm),
            color: c.muted,
          ),
          style: DrinButtons.iconStyle(
            context,
            size: DrinButtonSize.sm,
            shrinkWrap: true,
          ),
        );

        final dlBtn = widget.onDownload == null
            ? null
            : IconButton(
                tooltip: tr('Scarica audio'),
                onPressed: _downloading ? null : _download,
                style: DrinButtons.iconStyle(
                  context,
                  size: DrinButtonSize.sm,
                  shrinkWrap: true,
                ),
                icon: _downloading
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(
                        Icons.download_rounded,
                        size: DrinButtons.iconOf(DrinButtonSize.sm),
                        color: c.muted,
                      ),
              );

        if (widget.compact) {
          return Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              buildPlayBtn(),
              if (active && !loading) ...[
                const SizedBox(width: DrinSpace.s2),
                SizedBox(width: 96, child: buildSlider(4)),
                timeText,
                stopBtn,
              ],
              if (dlBtn != null) ...[
                const SizedBox(width: DrinSpace.s1),
                dlBtn,
              ],
            ],
          );
        }

        return LayoutBuilder(
          builder: (_, box) {
            final narrow = box.maxWidth.isFinite && box.maxWidth < 340;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    buildPlayBtn(),
                    if (active && !loading) ...[
                      const SizedBox(width: DrinSpace.s2),
                      Expanded(child: buildSlider(narrow ? 6 : 12)),
                      if (!narrow) ...[
                        const SizedBox(width: DrinSpace.s2),
                        timeText,
                      ],
                      stopBtn,
                    ],
                    if (dlBtn != null) ...[
                      const SizedBox(width: DrinSpace.s1),
                      dlBtn,
                    ],
                  ],
                ),
                if (active && !loading && narrow)
                  Padding(
                    padding: const EdgeInsets.only(left: 42),
                    child: timeText,
                  ),
              ],
            );
          },
        );
      },
    );
  }
}
