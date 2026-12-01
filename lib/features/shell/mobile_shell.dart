// Struttura da telefono (DESIGN.md §7 "Telefono"): barra in basso con
// etichette, barra in alto con titolo e avatar dell'account, foglio
// dell'account e tastiera. Le sezioni sono le stesse del desktop.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/l10n.dart';
import '../../app/phone_controller.dart';
import '../../app/theme.dart';
import '../../core/sip/sip_engine.dart';
import 'widgets.dart';

/// Voce della barra in basso.
class MobileTab {
  const MobileTab({
    required this.icon,
    required this.selectedIcon,
    required this.label,
    this.badge = 0,
  });
  final IconData icon;
  final IconData selectedIcon;
  final String label;

  /// Non letti (Recenti, Segreteria): pillola `busy`.
  final int badge;
}

/// Pagina da telefono: [body] fra la barra in alto e quella in basso;
/// [overlays] (chiamata, riepilogo) sopra tutto, barre comprese.
class MobileScaffold extends StatelessWidget {
  const MobileScaffold({
    super.key,
    required this.phone,
    required this.title,
    required this.body,
    required this.tabs,
    required this.selected,
    required this.onTab,
    required this.onAccount,
    this.onBack,
    this.banners = const [],
    this.overlays = const [],
  });

  final PhoneController phone;
  final String title;
  final Widget body;
  final List<MobileTab> tabs;

  /// Voce scelta; -1 nelle pagine secondarie (niente barra in basso).
  final int selected;
  final ValueChanged<int> onTab;
  final VoidCallback onAccount;

  /// Pagina secondaria: freccia indietro e tasto Indietro di sistema.
  final VoidCallback? onBack;
  final List<Widget> banners;
  final List<Widget> overlays;

  @override
  Widget build(BuildContext context) {
    final c = context.drin;
    final sub = onBack != null;
    final scaffold = Scaffold(
      backgroundColor: c.surface,
      bottomNavigationBar: sub ? null : _bottomBar(context, c),
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _topBar(context, c),
            AnimatedSize(
              duration: DrinMotion.of(context, DrinMotion.base),
              curve: DrinMotion.curve,
              alignment: Alignment.topCenter,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: banners,
              ),
            ),
            Expanded(child: body),
          ],
        ),
      ),
    );
    return PopScope(
      canPop: !sub,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) onBack?.call();
      },
      child: Stack(children: [scaffold, ...overlays]),
    );
  }

  Widget _topBar(BuildContext context, DrinColors c) {
    final reg = phone.registration.status;
    final blf = switch (reg) {
      RegistrationStatus.ok => BlfStatus.idle,
      RegistrationStatus.failed => BlfStatus.busy,
      RegistrationStatus.progress => BlfStatus.ringing,
      _ => null,
    };
    final account = phone.settings.account;
    final name =
        phone.primaryConnection?.directory
            .where((e) => e.number == account?.username)
            .firstOrNull
            ?.name ??
        account?.displayName ??
        phone.settings.profileName;
    return SizedBox(
      height: 56,
      child: Row(
        children: [
          if (onBack != null)
            IconButton(
              tooltip: tr('Indietro'),
              onPressed: onBack,
              icon: Icon(Icons.arrow_back_rounded, color: c.ink),
            )
          else
            const SizedBox(width: DrinSpace.s4),
          Expanded(
            child: Text(
              title,
              overflow: TextOverflow.ellipsis,
              style: DrinText.title.copyWith(color: c.ink),
            ),
          ),
          if (phone.autoDndActive)
            Padding(
              padding: const EdgeInsets.only(right: DrinSpace.s2),
              child: Tooltip(
                message: phone.autoDndAlertMessage.isNotEmpty
                    ? phone.autoDndAlertMessage
                    : tr('Non disturbare automatico attivo'),
                child: Icon(
                  Icons.do_not_disturb_on_rounded,
                  size: 20,
                  color: c.busy,
                ),
              ),
            ),
          if (phone.desktopPeerOnline)
            Padding(
              padding: const EdgeInsets.only(right: DrinSpace.s2),
              child: Tooltip(
                message: phone.desktopPeerStatusText,
                child: Icon(
                  Icons.computer_rounded,
                  size: 20,
                  color: c.primary,
                ),
              ),
            ),
          Semantics(
            button: true,
            label: tr('Account'),
            child: InkWell(
              key: const ValueKey('account_avatar'),
              customBorder: const CircleBorder(),
              onTap: onAccount,
              child: Padding(
                padding: const EdgeInsets.all(DrinSpace.s2),
                // Senza nome StatusAvatar mostrerebbe il tastierino: qui
                // sembrerebbe un pulsante della tastiera.
                child: name.trim().isEmpty
                    ? CircleAvatar(
                        radius: 18,
                        backgroundColor: c.panel,
                        child: Icon(
                          Icons.person_rounded,
                          size: 20,
                          color: c.muted,
                        ),
                      )
                    : StatusAvatar(
                        name: name,
                        blf: blf,
                        presence: phone.ownPresence,
                        size: 36,
                        badgeBg: c.surface,
                      ),
              ),
            ),
          ),
          const SizedBox(width: DrinSpace.s2),
        ],
      ),
    );
  }

  Widget _bottomBar(BuildContext context, DrinColors c) {
    Widget icon(MobileTab t, bool on) {
      final i = Icon(
        on ? t.selectedIcon : t.icon,
        color: on ? c.primary : c.muted,
      );
      return t.badge > 0
          ? Badge.count(
              count: t.badge,
              backgroundColor: c.busy,
              textColor: c.onBusy,
              child: i,
            )
          : i;
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: c.line)),
      ),
      child: NavigationBarTheme(
        data: NavigationBarThemeData(
          labelTextStyle: WidgetStateProperty.resolveWith(
            (s) => DrinText.label.copyWith(
              color: s.contains(WidgetState.selected) ? c.primary : c.muted,
            ),
          ),
        ),
        child: NavigationBar(
          height: 68,
          backgroundColor: c.surface,
          surfaceTintColor: Colors.transparent,
          indicatorColor: c.primary.withValues(alpha: 0.14),
          selectedIndex: selected < 0 ? 0 : selected,
          labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
          animationDuration: DrinMotion.of(context, DrinMotion.base),
          onDestinationSelected: onTab,
          destinations: [
            for (final t in tabs)
              NavigationDestination(
                icon: icon(t, false),
                selectedIcon: icon(t, true),
                label: t.label,
              ),
          ],
        ),
      ),
    );
  }
}

// ------------------------------------------------------------- foglio account

/// Foglio dell'account (DESIGN.md §7): stato, presenza, pagine secondarie,
/// tema, lingua, uscita. Le azioni chiudono il foglio prima di agire.
Future<void> showMobileAccountSheet(
  BuildContext context, {
  required PhoneController phone,
  required ValueChanged<String> onSetPresence,
  required VoidCallback onFunctionKeys,
  required VoidCallback onPreferences,
  required VoidCallback onRename,
  required VoidCallback onLogout,
  VoidCallback? onLive,
  VoidCallback? onPbxEvents,
}) {
  final c = context.drin;
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    backgroundColor: c.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(DrinRadius.sheet),
      ),
    ),
    builder: (ctx) => ListenableBuilder(
      listenable: Listenable.merge([phone, appThemeMode, appLang]),
      builder: (ctx, _) => _AccountSheet(
        phone: phone,
        onSetPresence: onSetPresence,
        run: (action) {
          Navigator.pop(ctx);
          action();
        },
        onFunctionKeys: onFunctionKeys,
        onPreferences: onPreferences,
        onRename: onRename,
        onLogout: onLogout,
        onLive: onLive,
        onPbxEvents: onPbxEvents,
      ),
    ),
  );
}

class _AccountSheet extends StatelessWidget {
  const _AccountSheet({
    required this.phone,
    required this.onSetPresence,
    required this.run,
    required this.onFunctionKeys,
    required this.onPreferences,
    required this.onRename,
    required this.onLogout,
    this.onLive,
    this.onPbxEvents,
  });
  final PhoneController phone;
  final ValueChanged<String> onSetPresence;
  final void Function(VoidCallback) run;
  final VoidCallback onFunctionKeys, onPreferences, onRename, onLogout;
  final VoidCallback? onLive, onPbxEvents;

  @override
  Widget build(BuildContext context) {
    final c = context.drin;
    final p = phone;
    final account = p.settings.account;
    final reg = p.registration;
    final (dot, regLabel) = switch (reg.status) {
      RegistrationStatus.ok => (c.free, tr('Registrato')),
      RegistrationStatus.progress => (c.away, tr('Registrazione…')),
      RegistrationStatus.failed => (c.busy, tr('Errore registrazione')),
      _ => (c.muted, tr('Non registrato')),
    };
    final name = account == null
        ? tr('Nessun account')
        : (account.displayName.isNotEmpty
              ? account.displayName
              : account.username);
    Widget row(
      IconData icon,
      String label,
      VoidCallback onTap, {
      Widget? trailing,
      Color? color,
    }) => InkWell(
      onTap: () => run(onTap),
      child: SizedBox(
        height: 52,
        child: Row(
          children: [
            const SizedBox(width: DrinSpace.s5),
            Icon(icon, size: 22, color: color ?? c.muted),
            const SizedBox(width: DrinSpace.s4),
            Expanded(
              child: Text(
                label,
                style: DrinText.body.copyWith(color: color ?? c.ink),
              ),
            ),
            ?trailing,
            const SizedBox(width: DrinSpace.s5),
          ],
        ),
      ),
    );
    final liveCount = [for (final x in p.connections) ...x.visibleCalls].length;
    return SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: DrinSpace.s4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              DrinSpace.s5,
              0,
              DrinSpace.s5,
              DrinSpace.s4,
            ),
            child: Row(
              children: [
                StatusAvatar(
                  name: name,
                  blf: reg.status == RegistrationStatus.ok
                      ? BlfStatus.idle
                      : null,
                  presence: p.ownPresence,
                  size: 48,
                  badgeBg: c.surface,
                ),
                const SizedBox(width: DrinSpace.s4),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        overflow: TextOverflow.ellipsis,
                        style: DrinText.heading.copyWith(color: c.ink),
                      ),
                      if (account != null)
                        Text(
                          '${account.username} · ${account.domain}',
                          overflow: TextOverflow.ellipsis,
                          style: DrinText.number.copyWith(color: c.muted),
                        ),
                      const SizedBox(height: DrinSpace.s1),
                      Row(
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: dot,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: DrinSpace.s2),
                          Flexible(
                            child: Text(
                              [
                                regLabel,
                                if (reg.message.isNotEmpty) reg.message,
                              ].join(' · '),
                              overflow: TextOverflow.ellipsis,
                              style: DrinText.detail.copyWith(color: c.muted),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (p.ownDetail != null) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(
                DrinSpace.s5,
                0,
                DrinSpace.s5,
                DrinSpace.s2,
              ),
              child: Text(
                tr('Stato di presenza'),
                style: DrinText.label.copyWith(color: c.muted),
              ),
            ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: DrinSpace.s5),
              child: Row(
                children: [
                  for (final st in presenceStatuses)
                    if (presenceOf(c, st) case final pr?)
                      Padding(
                        padding: const EdgeInsets.only(right: DrinSpace.s2),
                        child: _PresencePill(
                          icon: pr.$1,
                          color: pr.$2,
                          label: pr.$3,
                          selected: st == p.ownPresence,
                          onTap: () => onSetPresence(st),
                        ),
                      ),
                ],
              ),
            ),
            const SizedBox(height: DrinSpace.s3),
          ],
          if (p.autoDndActive && p.autoDndAlertMessage.isNotEmpty)
            _Note(
              icon: Icons.do_not_disturb_on_rounded,
              color: c.busyText,
              text: p.autoDndAlertMessage,
            ),
          if (p.desktopPeerOnline)
            _Note(
              icon: Icons.computer_rounded,
              color: c.primary,
              text: p.desktopPeerStatusText,
            ),
          Divider(height: 1, color: c.line),
          const SizedBox(height: DrinSpace.s1),
          row(Icons.apps_rounded, tr('Tasti funzione / BLF'), onFunctionKeys),
          if (onLive != null)
            row(
              Icons.graphic_eq_rounded,
              tr('Chiamate in corso'),
              onLive!,
              trailing: CountBadge(liveCount),
            ),
          if (onPbxEvents != null)
            row(Icons.bolt_rounded, tr('Eventi PBX'), onPbxEvents!),
          row(Icons.tune_rounded, tr('Preferenze'), onPreferences),
          row(Icons.edit_outlined, tr('Rinomina account…'), onRename),
          const SizedBox(height: DrinSpace.s2),
          Divider(height: 1, color: c.line),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              DrinSpace.s5,
              DrinSpace.s4,
              DrinSpace.s5,
              0,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(tr('Tema'), style: DrinText.label.copyWith(color: c.muted)),
                const SizedBox(height: DrinSpace.s2),
                SegmentedButton<ThemeMode>(
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(
                      value: ThemeMode.system,
                      icon: const Icon(Icons.brightness_auto_rounded),
                      label: Text(tr('Sistema')),
                    ),
                    ButtonSegment(
                      value: ThemeMode.light,
                      icon: const Icon(Icons.light_mode_rounded),
                      label: Text(tr('Chiaro')),
                    ),
                    ButtonSegment(
                      value: ThemeMode.dark,
                      icon: const Icon(Icons.dark_mode_rounded),
                      label: Text(tr('Scuro')),
                    ),
                  ],
                  selected: {appThemeMode.value},
                  onSelectionChanged: (s) => p.setThemeMode(s.first),
                ),
                const SizedBox(height: DrinSpace.s4),
                Text(
                  tr('Lingua'),
                  style: DrinText.label.copyWith(color: c.muted),
                ),
                const SizedBox(height: DrinSpace.s2),
                SegmentedButton<AppLang>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: AppLang.it, label: Text('Italiano')),
                    ButtonSegment(value: AppLang.en, label: Text('English')),
                  ],
                  selected: {appLang.value},
                  onSelectionChanged: (s) => p.setLanguage(s.first),
                ),
              ],
            ),
          ),
          const SizedBox(height: DrinSpace.s3),
          row(
            Icons.logout_rounded,
            tr('Esci (logout)'),
            p.calls.isEmpty ? onLogout : () {},
            color: p.calls.isEmpty ? c.busyText : c.muted,
          ),
        ],
      ),
    );
  }
}

class _PresencePill extends StatelessWidget {
  const _PresencePill({
    required this.icon,
    required this.color,
    required this.label,
    required this.selected,
    required this.onTap,
  });
  final IconData icon;
  final Color color;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.drin;
    return Material(
      color: selected ? color.withValues(alpha: 0.14) : c.raised,
      shape: StadiumBorder(side: BorderSide(color: selected ? color : c.line)),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: DrinSpace.s3),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18, color: color),
              const SizedBox(width: DrinSpace.s2),
              Text(label, style: DrinText.label.copyWith(color: c.ink)),
            ],
          ),
        ),
      ),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note({required this.icon, required this.color, required this.text});
  final IconData icon;
  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) {
    final c = context.drin;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        DrinSpace.s5,
        0,
        DrinSpace.s5,
        DrinSpace.s3,
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: DrinSpace.s3),
          Expanded(
            child: Text(text, style: DrinText.detail.copyWith(color: c.ink)),
          ),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------------ tastiera

/// Cifre e lettere della tastiera, nell'ordine dei tasti.
const dialKeys = [
  ('1', ''),
  ('2', 'ABC'),
  ('3', 'DEF'),
  ('4', 'GHI'),
  ('5', 'JKL'),
  ('6', 'MNO'),
  ('7', 'PQRS'),
  ('8', 'TUV'),
  ('9', 'WXYZ'),
  ('*', ''),
  ('0', '+'),
  ('#', ''),
];

/// Tastiera del telefono (DESIGN.md §7): numero, suggerimenti, tasti, Chiama.
class MobileDialer extends StatefulWidget {
  const MobileDialer({super.key, required this.phone, required this.onCall});
  final PhoneController phone;
  final ValueChanged<String> onCall;

  @override
  State<MobileDialer> createState() => _MobileDialerState();
}

class _MobileDialerState extends State<MobileDialer> {
  String _number = '';

  PhoneController get p => widget.phone;

  void _type(String d) {
    HapticFeedback.selectionClick();
    setState(() => _number += d);
  }

  void _backspace() {
    if (_number.isEmpty) return;
    setState(() => _number = _number.substring(0, _number.length - 1));
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final digits = (data?.text ?? '').replaceAll(RegExp(r'[^0-9*#+]'), '');
    if (digits.isNotEmpty && mounted) setState(() => _number = digits);
  }

  /// Ultimo numero composto da qui (registro locale).
  String? get _lastDialed => p.history
      .where((r) => r.direction == CallDirection.outgoing && r.number.isNotEmpty)
      .firstOrNull
      ?.number;

  void _call([String? number]) {
    final n = number ?? _number;
    if (n.isEmpty) {
      final last = _lastDialed;
      if (last != null) setState(() => _number = last);
      return;
    }
    widget.onCall(n);
    setState(() => _number = '');
  }

  @override
  Widget build(BuildContext context) {
    final c = context.drin;
    final hits = _number.isEmpty
        ? const <SearchHit>[]
        : p.search(_number, limit: 3);
    return LayoutBuilder(
      builder: (context, box) {
        // Tasti da 72, più piccoli solo se lo schermo è basso.
        final key = ((box.maxHeight - 200) / 5.2).clamp(52.0, 72.0);
        final gap = key * 0.22;
        return Column(
          children: [
            Expanded(
              child: ListView(
                reverse: true,
                padding: const EdgeInsets.symmetric(horizontal: DrinSpace.s2),
                children: [
                  for (final h in hits.reversed) _hit(c, h),
                ],
              ),
            ),
            GestureDetector(
              onLongPress: _paste,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: DrinSpace.s5,
                  vertical: DrinSpace.s3,
                ),
                child: SizedBox(
                  height: 40,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      _number.isEmpty ? ' ' : _number,
                      key: const ValueKey('dialer_number'),
                      style: DrinText.numberDisplay.copyWith(color: c.ink),
                    ),
                  ),
                ),
              ),
            ),
            for (var r = 0; r < 4; r++)
              Padding(
                padding: EdgeInsets.only(bottom: gap * 0.6),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (var k = 0; k < 3; k++) ...[
                      if (k > 0) SizedBox(width: gap * 1.6),
                      DialKey(
                        digit: dialKeys[r * 3 + k].$1,
                        letters: dialKeys[r * 3 + k].$2,
                        size: key,
                        onTap: () => _type(dialKeys[r * 3 + k].$1),
                        onLongPress: dialKeys[r * 3 + k].$1 == '0'
                            ? () => _type('+')
                            : null,
                      ),
                    ],
                  ],
                ),
              ),
            Padding(
              padding: EdgeInsets.only(
                top: gap * 0.4,
                bottom: DrinSpace.s4,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  SizedBox(width: key + gap * 1.6),
                  Semantics(
                    button: true,
                    label: tr('Chiama'),
                    child: Material(
                      color: p.canDial ? c.free : c.panel,
                      shape: const CircleBorder(),
                      child: InkWell(
                        key: const ValueKey('dialer_call'),
                        customBorder: const CircleBorder(),
                        onTap: p.canDial ? _call : null,
                        child: SizedBox(
                          width: 64,
                          height: 64,
                          child: Icon(
                            Icons.call_rounded,
                            size: 28,
                            color: p.canDial ? c.onFree : c.muted,
                          ),
                        ),
                      ),
                    ),
                  ),
                  SizedBox(width: gap * 1.6),
                  SizedBox(
                    width: key,
                    height: key,
                    child: AnimatedOpacity(
                      opacity: _number.isEmpty ? 0 : 1,
                      duration: DrinMotion.of(context, DrinMotion.fast),
                      child: GestureDetector(
                        onLongPress: () => setState(() => _number = ''),
                        child: IconButton(
                          tooltip: tr('Cancella'),
                          onPressed: _number.isEmpty ? null : _backspace,
                          icon: Icon(
                            Icons.backspace_outlined,
                            color: c.muted,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _hit(DrinColors c, SearchHit h) {
    final e = h.extension;
    return InkWell(
      borderRadius: BorderRadius.circular(DrinRadius.row),
      onTap: p.canDial
          ? () {
              if (e != null) {
                if (!p.isCallable(e)) return;
                p.dial(h.number, via: e);
                setState(() => _number = '');
              } else {
                _call(h.number);
              }
            }
          : null,
      child: SizedBox(
        height: 52,
        child: Row(
          children: [
            const SizedBox(width: DrinSpace.s3),
            StatusAvatar(
              name: h.name.isNotEmpty ? h.name : h.number,
              blf: e == null ? null : p.blfOf(e),
              presence: e == null ? '' : p.presenceOf(e),
              size: 36,
              badgeBg: c.surface,
            ),
            const SizedBox(width: DrinSpace.s3),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    h.name.isNotEmpty ? h.name : h.number,
                    overflow: TextOverflow.ellipsis,
                    style: DrinText.heading.copyWith(color: c.ink),
                  ),
                  if (h.name.isNotEmpty)
                    Text(
                      [
                        h.number,
                        if (h.label.isNotEmpty) h.label,
                      ].join(' · '),
                      overflow: TextOverflow.ellipsis,
                      style: DrinText.number.copyWith(color: c.muted),
                    ),
                ],
              ),
            ),
            Icon(Icons.call_rounded, size: 20, color: c.freeText),
            const SizedBox(width: DrinSpace.s4),
          ],
        ),
      ),
    );
  }
}

/// Tasto rotondo della tastiera del telefono (DESIGN.md §7).
class DialKey extends StatelessWidget {
  const DialKey({
    super.key,
    required this.digit,
    required this.letters,
    required this.size,
    required this.onTap,
    this.onLongPress,
  });
  final String digit;
  final String letters;
  final double size;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final c = context.drin;
    return Semantics(
      button: true,
      label: digit,
      excludeSemantics: true,
      child: Pressable(
        child: Material(
          color: c.raised,
          shape: CircleBorder(side: BorderSide(color: c.line)),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            onLongPress: onLongPress,
            child: SizedBox(
              width: size,
              height: size,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    digit,
                    style: DrinText.numberDisplay.copyWith(
                      color: c.ink,
                      fontSize: size * 0.4,
                      height: 1.1,
                    ),
                  ),
                  if (letters.isNotEmpty)
                    Text(
                      letters,
                      style: DrinText.label.copyWith(
                        color: c.muted,
                        height: 1,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
