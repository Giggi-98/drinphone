import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/brand.dart';
import '../../app/l10n.dart';
import '../../app/phone_controller.dart';
import '../../app/theme.dart';
import '../../core/pbx/yeastar_api.dart' show YeastarApiException;
import '../../core/pbx/pbx_connection.dart'
    show ExtensionLive, LiveCall, LiveState;
import '../../core/recall_reminders.dart';
import '../../core/platform/call_links.dart';
import '../../core/platform/global_hotkeys.dart';
import '../../core/platform/window_attention.dart';
import '../../core/security/settings_store.dart';
import '../../core/sip/sip_engine.dart';
import '../call/call_window.dart';
import '../contacts/contacts_view.dart';
import '../history/history_view.dart';
import '../live/live_calls_view.dart';
import '../live/pbx_events_view.dart';
import '../preferences/preferences_view.dart';
import '../setup/account_picker.dart';
import '../setup/setup_wizard.dart';
import '../voicemail/voicemail_view.dart';
import '../update/release_notes_dialog.dart';
import '../update/update_panel.dart';
import 'desktop_shell.dart';
import 'function_keys_panel.dart';
import 'mobile_shell.dart';
import 'search_box.dart';
import 'shortcuts.dart';
import 'widgets.dart';

/// Struttura a pannelli (proposta D): barra sezioni, ricerca con popup e
/// tastierino, contenuto della sezione. Gruppi: assenti di default (DECISIONS).
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.phone});
  final PhoneController phone;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

enum _Section {
  extensions,
  // Solo telefono: la tastiera è una sezione (sul desktop è nella ricerca).
  keypad,
  live,
  pbxEvents,
  contacts,
  history,
  voicemail,
  preferences,
}

class _HomeScreenState extends State<HomeScreen> {
  _Section _section = _Section.extensions;

  /// Scheda iniziale delle Preferenze (5 = Integrazione PBX).
  int _prefsTab = 0;
  late final AppLifecycleListener _lifecycle;
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final _searchFocus = FocusNode();
  bool _miniHud = false;
  final _hudDial = TextEditingController();

  void _setMiniHud(bool on) {
    WindowAttention.instance.setMiniHud(on);
    setState(() => _miniHud = on);
  }

  /// Interno da evidenziare entrando in Chiamate in corso (clic sul segnalino).
  String? _liveFocus;

  PhoneController get p => widget.phone;

  /// Sezioni nell'ordine del menu (Ctrl+1…6).
  List<_Section> get _menu => [
    _Section.extensions,
    if (p.hasLiveCalls) _Section.live,
    _Section.contacts,
    _Section.history,
    _Section.voicemail,
    if (p.hasLiveCalls) _Section.pbxEvents,
  ];

  _Section get _effectiveSection =>
      (_section == _Section.live || _section == _Section.pbxEvents) &&
          !p.hasLiveCalls
      ? _Section.extensions
      : _section;

  void _go(_Section s) {
    // Dal menu o da tastiera: nessuna chiamata da evidenziare.
    if (s != _Section.live) _liveFocus = null;
    setState(() => _section = s);
    _markSeen();
  }

  /// Scorciatoie globali (vedi shortcuts.dart): con Ctrl, attive con la
  /// finestra a fuoco anche dentro un campo di testo.
  bool _onKey(KeyEvent e) {
    if (e is! KeyDownEvent) return false;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.f1) {
      if (ModalRoute.of(context)?.isCurrent ?? true) showShortcuts(context);
      return true;
    }
    if (!ctrlOnly || !p.loggedIn) return false;
    final incoming = p.calls.values
        .where((c) => c.phase == CallPhase.incoming)
        .firstOrNull;
    final label = k.keyLabel.toLowerCase();
    if (label == 'k' || label == 'f' || label == 'l') {
      _searchFocus.requestFocus();
    } else if (label == ',') {
      _openPreferences();
    } else if (k == LogicalKeyboardKey.enter ||
        k == LogicalKeyboardKey.numpadEnter) {
      if (incoming == null) return false;
      p.answer(incoming.id);
    } else if (label == 'e') {
      if (incoming != null) {
        p.hangup(incoming.id);
      } else if (p.call != null) {
        p.hangup();
      } else {
        return false;
      }
    } else if (label == 'm') {
      if (p.call == null) return false;
      p.toggleMute();
    } else if (label == 'h') {
      if (p.call == null) return false;
      p.toggleHold();
    } else if (digitOf(k) case final n?) {
      // Ctrl+0 è lo zoom: qui solo 1…9.
      if (n > _menu.length) return false;
      _go(_menu[n - 1]);
    } else {
      return false;
    }
    return true;
  }

  @override
  void initState() {
    super.initState();
    p.addListener(_onPhone);
    p.updater?.addListener(_onUpdater);
    // Finestre video permanenti, appena esiste la finestra dell'app; poi le
    // novità della versione, una volta sola dopo l'aggiornamento.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      p.attachVideoSurfaces();
      _showNewNotes();
      _onCallLink();
    });
    pendingCallLink.addListener(_onCallLink);
    GlobalHotkeys.instance.listen(
      (action) => unawaited(
        GlobalHotkeys.handleAction(
          action,
          p,
          onShowWindow: WindowAttention.instance.show,
        ),
      ),
    );
    HardwareKeyboard.instance.addHandler(_onKey);
    _lifecycle = AppLifecycleListener(
      // Rientro nella finestra: riallinea PBX e controlla eventuali release.
      onResume: () {
        p.resync(force: false);
        p.updater?.checkIfStale();
      },
      // Chiudendo la finestra: revoca token API, un-REGISTER, flush del log.
      onExitRequested: () async {
        // Chiudendo la finestra l'app resta nella barra di sistema (se
        // scelto); "Esci" dalla barra termina davvero.
        final shell = DesktopShell.instance;
        if (shell != null && !shell.quitting && p.settings.closeToTray) {
          WindowAttention.instance.hide();
          return AppExitResponse.cancel;
        }
        await p.shutdown();
        await shell?.dispose();
        return AppExitResponse.exit;
      },
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    HardwareKeyboard.instance.removeHandler(_onKey);
    _searchFocus.dispose();
    _hudDial.dispose();
    if (_miniHud) WindowAttention.instance.setMiniHud(false);
    GlobalHotkeys.instance.unlisten();
    pendingCallLink.removeListener(_onCallLink);
    p.removeListener(_onPhone);
    p.updater?.removeListener(_onUpdater);
    super.dispose();
  }

  Widget _miniHudView(DrinColors c) => _MiniHudView(
    phone: p,
    dialCtl: _hudDial,
    onExpand: () => _setMiniHud(false),
    onCall: _call,
    onSetPresence: _setPresence,
    onOpenPresencePrefs: () {
      _setMiniHud(false);
      _openPreferences(1);
    },
  );

  Future<void> _showNewNotes() async {
    final u = p.updater;
    final notes = await u?.unseenNotes();
    if (u == null || notes == null || !mounted) return;
    // Segnate prima: chiudendo l'app col popup aperto non si ripresenta.
    await u.markNotesSeen();
    if (mounted) await showReleaseNotes(context, notes);
  }

  bool _linkDialog = false;

  /// Link tel:/sip: da browser o Outlook: si chiama solo dopo conferma (una
  /// pagina web può aprire un link verso qualunque numero).
  Future<void> _onCallLink() async {
    if (_linkDialog || pendingCallLink.value == null || !mounted) return;
    _linkDialog = true;
    final number = await showDialog<String>(
      context: context,
      builder: (ctx) => const _CallLinkDialog(),
    );
    pendingCallLink.value = null;
    _linkDialog = false;
    if (number != null && number.isNotEmpty) _call(number);
  }

  /// Entrando (o restando) in Registro chiamate / Casella vocale il badge si spegne.
  void _markSeen() {
    if (_section == _Section.history) p.markHistorySeen();
    if (_section == _Section.voicemail) p.markVoicemailSeen();
  }

  int _lastAutoDndAlertId = 0;

  void _maybeShowAutoDndPopup() {
    if (!mounted ||
        !p.autoDndActive ||
        p.autoDndAlertId == _lastAutoDndAlertId ||
        p.autoDndAlertMessage.isEmpty) {
      return;
    }
    _lastAutoDndAlertId = p.autoDndAlertId;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 8),
          content: Row(
            children: [
              const Icon(Icons.do_not_disturb_on_rounded, size: 18),
              const SizedBox(width: 10),
              Expanded(child: Text(p.autoDndAlertMessage)),
            ],
          ),
          action: SnackBarAction(
            label: tr('OK'),
            onPressed: messenger.hideCurrentSnackBar,
          ),
        ),
      );
  }

  void _onPhone() {
    _markSeen();
    final n = p.notice;
    if (n != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(n)));
      p.clearNotice();
    }
    _maybeShowAutoDndPopup();
    setState(() {});
  }

  String? _announcedUpdate;

  /// Voce "Aggiorna a …" nella barra laterale + avviso immediato alla prima rilevazione.
  void _onUpdater() {
    final v = p.updater?.available?.version;
    if (v != null && v != _announcedUpdate && mounted) {
      _announcedUpdate = v;
      final u = p.updater!;
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 8),
            content: Text(
              tr('Disponibile DrinPhone {v}', {'v': v}),
            ),
            action: SnackBarAction(
              label: tr('Aggiorna'),
              onPressed: () => showUpdateDialog(context, p, u),
            ),
          ),
        );
    }
    setState(() {});
  }

  void _call(String number) => p.dial(number);

  /// Cambio presenza dal menu dell'header: solo lo stato del proprio interno.
  Future<void> _setPresence(String status) async {
    final d = p.ownDetail;
    if (d == null || status == p.ownPresence) return;
    try {
      await p.updateOwnExtension(d.withPresence(status));
    } catch (e) {
      if (!mounted) return;
      // Messaggio del PBX (operazione e codice), mai URL o token.
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            e is YeastarApiException ? '$e' : tr('Salvataggio non riuscito'),
          ),
        ),
      );
    }
  }

  void _openPreferences([int tab = 0]) => setState(() {
    _prefsTab = tab;
    _section = _Section.preferences;
  });

  Future<void> _toggleFunctionKeys() async {
    if (isPhoneLayout(context)) {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: context.drin.surface,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(DrinRadius.sheet),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        builder: (ctx) => FractionallySizedBox(
          heightFactor: 0.85,
          child: ListenableBuilder(
            listenable: p,
            builder: (_, _) => FunctionKeysPanel(
              phone: p,
              isDialog: true,
              onClose: () => Navigator.pop(ctx),
            ),
          ),
        ),
      );
      return;
    }
    final narrow = MediaQuery.sizeOf(context).width < 940;
    if (!narrow) {
      await p.setViewFlag('fnKeys.open', !p.viewFlag('fnKeys.open'));
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          width: 420,
          height: 540,
          child: ListenableBuilder(
            listenable: p,
            builder: (_, _) => FunctionKeysPanel(
              phone: p,
              isDialog: true,
              onClose: () => Navigator.pop(ctx),
            ),
          ),
        ),
      ),
    );
  }

  /// Primo avvio rimandato con "Configura più tardi" (fino al riavvio).
  bool _setupLater = false;

  Future<void> _logout() async {
    if (!await confirmDanger(
      context,
      title: tr('Uscire dall’account?'),
      body: tr(
        'L’interno si scollega dal PBX: le chiamate non arrivano più qui '
        'finché non rientri.',
      ),
      action: tr('Esci (logout)'),
    )) {
      return;
    }
    if (!mounted) return;
    if (!await p.logout() && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(tr('Non durante una chiamata'))));
      return;
    }
    setState(() => _section = _Section.extensions);
  }

  Future<void> _renameProfile() async {
    final ctl = TextEditingController(text: p.settings.profileName);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Rinomina account')),
        content: TextField(controller: ctl, autofocus: true),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('Annulla')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctl.text),
            child: Text(tr('Salva')),
          ),
        ],
      ),
    );
    ctl.dispose();
    if (name != null) await p.renameProfile(name);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.drin;
    if (p.needsSetup && !_setupLater && p.engineError == null) {
      return SetupWizard(
        phone: p,
        firstRun: true,
        onDone: () => setState(() => _setupLater = true),
      );
    }
    if (!p.loggedIn) return AccountPicker(phone: p);
    if (_miniHud) return _miniHudView(c);
    final phoneLayout = isPhoneLayout(context);
    final banners = [
      if (p.engineError != null)
        _banner(c, tr('Motore SIP non avviato: {e}', {'e': p.engineError!})),
      if (p.engineError == null && p.settings.account == null)
        _banner(
          c,
          tr('Nessun account SIP configurato.'),
          action: (tr('Configura'), _openPreferences),
        ),
      for (final rem in p.dueReminders) _reminderBanner(c, p, rem),
      for (final w in p.readyBusyCallbacks) _busyCallbackBanner(c, p, w),
    ];
    if (phoneLayout) return _phoneShell(c, banners);
    final liveCalls = [for (final x in p.connections) ...x.visibleCalls];
    final pbxAlerts = p.connections.fold(0, (s, x) => s + x.liveAlertCount);
    final mainBody = Stack(
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _topBar(c, phoneLayout: phoneLayout),
            AnimatedSize(
              duration: DrinMotion.of(context, DrinMotion.base),
              curve: DrinMotion.curve,
              alignment: Alignment.topCenter,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: banners,
              ),
            ),
            Expanded(
              // Live Calls sparisce senza eventi o nei profili SIP generici.
              child: LayoutBuilder(
                builder: (_, box) {
                  final docked =
                      p.viewFlag('fnKeys.open') && box.maxWidth >= 720;
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: AnimatedSectionSwitch(child: _sectionView()),
                      ),
                      if (docked)
                        FunctionKeysPanel(
                          phone: p,
                          onClose: () => p.setViewFlag('fnKeys.open', false),
                        ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
        // Finestra di chiamata: in arrivo, in conversazione, ridotta.
        CallWindow(phone: p),
        if (p.call == null && p.lastEndedWrapUp != null)
          Positioned(
            left: phoneLayout ? DrinSpace.s3 : null,
            right: phoneLayout ? DrinSpace.s3 : DrinSpace.s4,
            bottom: phoneLayout ? DrinSpace.s3 : DrinSpace.s4,
            child: _WrapUpCard(phone: p),
          ),
      ],
    );

    return Scaffold(
      key: _scaffoldKey,
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Sidebar(
            section: _effectiveSection,
            missed: p.missedUnseen,
            voicemailNew: p.voicemailUnseen,
            pbxAlerts: pbxAlerts,
            showLive: p.hasLiveCalls,
            // Conversazioni e squilli in corso su tutti i PBX collegati.
            live: liveCalls,
            update: p.updater?.available?.version,
            onUpdate: () => showUpdateDialog(context, p, p.updater!),
            menu: _menu,
            onSection: _go,
          ),
          Expanded(child: mainBody),
        ],
      ),
    );
  }

  Widget _sectionView() => switch (_effectiveSection) {
    _Section.extensions => _ExtensionsView(
      key: const ValueKey('sec_ext'),
      phone: p,
      onCall: _call,
      onShowLive: p.hasLiveCalls
          ? (ext) {
              _liveFocus = ext;
              _go(_Section.live);
            }
          : null,
    ),
    _Section.keypad => MobileDialer(
      key: const ValueKey('sec_keypad'),
      phone: p,
      onCall: _call,
    ),
    _Section.contacts => ContactsView(
      key: const ValueKey('sec_contacts'),
      phone: p,
      onCall: _call,
    ),
    _Section.history => HistoryView(
      key: const ValueKey('sec_history'),
      phone: p,
      onCall: _call,
    ),
    _Section.voicemail => VoicemailView(
      key: const ValueKey('sec_vm'),
      phone: p,
      onCall: _call,
    ),
    _Section.live => LiveCallsView(
      key: const ValueKey('sec_live'),
      phone: p,
      focus: _liveFocus,
      onOpenPreferences: () => _openPreferences(5),
    ),
    _Section.pbxEvents => PbxEventsView(
      key: const ValueKey('sec_pbx_events'),
      phone: p,
      onOpenPreferences: () => _openPreferences(5),
      onSelectExtension: (ext) {
        _liveFocus = ext;
        _go(_Section.live);
      },
    ),
    _Section.preferences => PreferencesView(
      key: ValueKey(('sec_prefs', _prefsTab)),
      phone: p,
      initialTab: _prefsTab,
    ),
  };

  /// Sezioni della barra in basso del telefono (DESIGN.md §7).
  static const _phoneTabs = [
    _Section.extensions,
    _Section.history,
    _Section.keypad,
    _Section.contacts,
    _Section.voicemail,
  ];

  /// Ultima sezione della barra: dove tornano le pagine secondarie.
  _Section _phoneTab = _Section.extensions;

  /// Telefono: barra in basso con etichette, pagine secondarie con la
  /// freccia indietro, chiamata sopra a tutto (DESIGN.md §7 "Telefono").
  Widget _phoneShell(DrinColors c, List<Widget> banners) {
    final section = _effectiveSection;
    final tabIndex = _phoneTabs.indexOf(section);
    if (tabIndex >= 0) _phoneTab = section;
    final title = switch (section) {
      _Section.extensions => tr('Interni'),
      _Section.keypad => tr('Tastiera'),
      _Section.history => tr('Recenti'),
      _Section.contacts => tr('Rubrica'),
      _Section.voicemail => tr('Segreteria'),
      _Section.live => tr('Chiamate in corso'),
      _Section.pbxEvents => tr('Eventi PBX'),
      _Section.preferences => tr('Preferenze'),
    };
    return MobileScaffold(
      phone: p,
      title: title,
      selected: tabIndex,
      onTab: (i) => _go(_phoneTabs[i]),
      onBack: tabIndex < 0 ? () => _go(_phoneTab) : null,
      onAccount: () => showMobileAccountSheet(
        context,
        phone: p,
        onSetPresence: _setPresence,
        onFunctionKeys: _toggleFunctionKeys,
        onPreferences: _openPreferences,
        onRename: _renameProfile,
        onLogout: _logout,
        onLive: p.hasLiveCalls ? () => _go(_Section.live) : null,
        onPbxEvents: p.hasLiveCalls ? () => _go(_Section.pbxEvents) : null,
      ),
      tabs: [
        MobileTab(
          icon: Icons.grid_view_outlined,
          selectedIcon: Icons.grid_view_rounded,
          label: tr('Interni'),
        ),
        MobileTab(
          icon: Icons.schedule_outlined,
          selectedIcon: Icons.watch_later_rounded,
          label: tr('Recenti'),
          badge: p.missedUnseen,
        ),
        MobileTab(
          icon: Icons.dialpad_outlined,
          selectedIcon: Icons.dialpad_rounded,
          label: tr('Tastiera'),
        ),
        MobileTab(
          icon: Icons.contacts_outlined,
          selectedIcon: Icons.contacts_rounded,
          label: tr('Rubrica'),
        ),
        MobileTab(
          icon: Icons.voicemail_outlined,
          selectedIcon: Icons.voicemail_rounded,
          label: tr('Segreteria'),
          badge: p.voicemailUnseen,
        ),
      ],
      banners: banners,
      body: AnimatedSectionSwitch(child: _sectionView()),
      overlays: [
        if (p.call == null && p.lastEndedWrapUp != null)
          Positioned(
            left: DrinSpace.s3,
            right: DrinSpace.s3,
            bottom: 68 + DrinSpace.s3 + MediaQuery.paddingOf(context).bottom,
            child: _WrapUpCard(phone: p),
          ),
        // Chiamata a schermo intero, sopra le barre.
        CallWindow(phone: p),
      ],
    );
  }

  Widget _banner(DrinColors c, String text, {(String, VoidCallback)? action}) =>
      Container(
        margin: const EdgeInsets.fromLTRB(16, 16, 16, 0),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: c.surface,
          border: Border.all(color: c.line),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: [
            Icon(Icons.info_outline_rounded, size: 18, color: c.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Text(text, style: TextStyle(color: c.text)),
            ),
            if (action != null)
              TextButton(onPressed: action.$2, child: Text(action.$1)),
          ],
        ),
      );

  Widget _reminderBanner(DrinColors c, PhoneController p, dynamic rem) {
    final who = (rem.name as String).isNotEmpty
        ? '${rem.name} · ${rem.number}'
        : rem.number as String;
    final msg = (rem.note as String).isNotEmpty
        ? tr('Promemoria richiamata: {w} — {n}', {'w': who, 'n': rem.note})
        : tr('Promemoria richiamata: {w}', {'w': who});
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: c.surface,
        border: Border.all(color: c.primary),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 6,
        children: [
          Icon(Icons.notifications_active_rounded, size: 18, color: c.primary),
          Text(msg, style: TextStyle(color: c.text)),
          TextButton(
            onPressed: () {
              p.dismissReminder(rem.id as String);
              _call(rem.number as String);
            },
            child: Text(tr('Chiama ora')),
          ),
          TextButton(
            onPressed: () => p.postponeReminder(
              rem.id as String,
              const Duration(minutes: 15),
            ),
            child: Text(tr('Rimanda 15 min')),
          ),
          IconButton(
            tooltip: tr('Chiudi'),
            onPressed: () => p.dismissReminder(rem.id as String),
            icon: Icon(Icons.close_rounded, size: 18, color: c.muted),
          ),
        ],
      ),
    );
  }

  Widget _busyCallbackBanner(
    DrinColors c,
    PhoneController p,
    BusyCallbackWatch w,
  ) {
    final ext = w.extension;
    final who = ext.name.isNotEmpty && ext.name != ext.number
        ? '${ext.name} (${ext.number})'
        : ext.number;
    return Container(
      margin: const EdgeInsets.fromLTRB(
        DrinSpace.s4,
        DrinSpace.s3,
        DrinSpace.s4,
        0,
      ),
      padding: const EdgeInsets.symmetric(
        horizontal: DrinSpace.s4,
        vertical: DrinSpace.s2,
      ),
      decoration: BoxDecoration(
        color: c.surface,
        border: Border.all(color: c.free),
        borderRadius: BorderRadius.circular(DrinRadius.row),
      ),
      child: Row(
        children: [
          Icon(Icons.notifications_active_rounded, size: 18, color: c.freeText),
          const SizedBox(width: DrinSpace.s3),
          Expanded(
            child: Text(
              tr('{w} ora è libero', {'w': who}),
              overflow: TextOverflow.ellipsis,
              style: DrinText.body.copyWith(color: c.ink),
            ),
          ),
          const SizedBox(width: DrinSpace.s2),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: c.free,
              foregroundColor: c.onFree,
            ),
            onPressed: p.canDial ? () => p.callBusyCallback(w.key) : null,
            icon: const Icon(Icons.call_rounded, size: 16),
            label: Text(tr('Chiama ora')),
          ),
          const SizedBox(width: DrinSpace.s1),
          IconButton(
            tooltip: tr('Chiudi'),
            onPressed: () => p.dismissBusyCallback(w.key),
            icon: Icon(Icons.close_rounded, size: 18, color: c.muted),
          ),
        ],
      ),
    );
  }

  Widget _functionKeysButton(DrinColors c) {
    final open = p.viewFlag('fnKeys.open');
    final keys = p.settings.functionKeys;
    bool isWatched(FunctionKey k) => k.kind == FunctionKeyKind.blf;
    final ringing = keys.any(
      (k) =>
          isWatched(k) &&
          (p.blfOfNumber(k.target) == BlfStatus.ringing ||
              p.liveOfNumber(k.target)?.state == LiveState.ringing),
    );
    final busy = keys.any(
      (k) => isWatched(k) && p.blfOfNumber(k.target) == BlfStatus.busy,
    );
    return Tooltip(
      message: tr('Tasti funzione / BLF'),
      child: InkWell(
        onTap: _toggleFunctionKeys,
        borderRadius: BorderRadius.circular(DrinRadius.pill),
        child: AnimatedContainer(
          duration: DrinMotion.of(context, DrinMotion.fast),
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: DrinSpace.s3),
          decoration: BoxDecoration(
            color: ringing
                ? c.squillo.withValues(alpha: 0.16)
                : open
                ? c.primary.withValues(alpha: 0.14)
                : c.field,
            border: Border.all(
              color: ringing
                  ? c.squilloLine
                  : open
                  ? c.primary
                  : c.border,
            ),
            borderRadius: BorderRadius.circular(DrinRadius.pill),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.apps_rounded,
                size: 16,
                color: ringing
                    ? c.squilloLine
                    : open
                    ? c.primary
                    : c.muted,
              ),
              const SizedBox(width: 6),
              Text(
                tr('BLF'),
                style: DrinText.label.copyWith(
                  color: open ? c.primary : c.ink,
                ),
              ),
              if (ringing || busy) ...[
                const SizedBox(width: 6),
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: ringing ? c.squillo : c.busy,
                    shape: BoxShape.circle,
                  ),
                ),
              ] else if (keys.isNotEmpty) ...[
                const SizedBox(width: 6),
                Text(
                  '${keys.length}',
                  style: DrinText.number.copyWith(color: c.muted),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _topBar(DrinColors c, {bool phoneLayout = false}) {
    final reg = p.registration;
    final (dot, label) = switch (reg.status) {
      RegistrationStatus.ok => (c.ok, tr('Registrato')),
      RegistrationStatus.progress => (c.away, tr('Registrazione…')),
      RegistrationStatus.failed => (c.busy, tr('Errore registrazione')),
      _ => (c.muted, tr('Non registrato')),
    };
    final tooltip = [
      label,
      if (reg.message.isNotEmpty) reg.message,
    ].join(' · ');
    final account = p.settings.account;
    final presence = presenceOf(c, p.ownPresence);
    // La nota personalizzata del PBX spesso ripete solo lo stato
    // ("Available"): accanto al simbolo sarebbe un doppione in inglese.
    final rawNote = p.ownDetail?.customPresence.trim() ?? '';
    final noteKey = rawNote.toLowerCase().replaceAll(RegExp(r'[\s_]+'), ' ');
    final customNote =
        presence != null &&
            (noteKey == p.ownPresence.replaceAll('_', ' ') ||
                noteKey == presence.$3.toLowerCase())
        ? ''
        : rawNote;
    Widget pill(List<Widget> children) => Container(
      height: 36,
      padding: EdgeInsets.symmetric(horizontal: phoneLayout ? 10 : 12),
      decoration: BoxDecoration(
        color: c.field,
        border: Border.all(color: c.border),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: children),
    );
    final regWidget = Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: _openPreferences,
        borderRadius: BorderRadius.circular(999),
        child: pill([
          AnimatedContainer(
            duration: DrinMotion.of(context, DrinMotion.base),
            width: 9,
            height: 9,
            decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: DrinText.detail.copyWith(color: c.ink),
            ),
          ),
        ]),
      ),
    );
    final presenceWidget = presence == null
        ? null
        : PopupMenuButton<String>(
            tooltip: '${tr('Stato di presenza')} · ${presence.$3}',
            position: PopupMenuPosition.under,
            onSelected: (v) =>
                v == 'more' ? _openPreferences(1) : _setPresence(v),
            itemBuilder: (_) => [
              for (final st in presenceStatuses)
                if (presenceOf(c, st) case final pr?)
                  PopupMenuItem(
                    value: st,
                    height: 40,
                    enabled: p.ownDetail != null,
                    child: Row(
                      children: [
                        Icon(pr.$1, size: 18, color: pr.$2),
                        const SizedBox(width: DrinSpace.s3),
                        Expanded(child: Text(pr.$3)),
                        if (st == p.ownPresence) ...[
                          const SizedBox(width: DrinSpace.s3),
                          Icon(
                            Icons.check_rounded,
                            size: 18,
                            color: c.primary,
                          ),
                        ],
                      ],
                    ),
                  ),
              const PopupMenuDivider(),
              PopupMenuItem(
                value: 'more',
                height: 40,
                child: Row(
                  children: [
                    Icon(Icons.tune_rounded, size: 18, color: c.muted),
                    const SizedBox(width: DrinSpace.s3),
                    Text(tr('Impostazioni di presenza…')),
                  ],
                ),
              ),
            ],
            child: pill([
              AnimatedSwitcher(
                duration: DrinMotion.of(context, DrinMotion.base),
                transitionBuilder: (child, anim) =>
                    ScaleTransition(scale: anim, child: child),
                child: Icon(
                  presence.$1,
                  key: ValueKey(p.ownPresence),
                  size: 17,
                  color: presence.$2,
                ),
              ),
              if (customNote.isNotEmpty && !phoneLayout) ...[
                const SizedBox(width: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 140),
                  child: Text(
                    customNote,
                    overflow: TextOverflow.ellipsis,
                    style: DrinText.detail.copyWith(color: c.ink),
                  ),
                ),
              ],
            ]),
          );
    final autoDndWidget = !p.autoDndActive
        ? null
        : () {
            final target = p.autoDndTargetPresence;
            final isDnd = target == 'do_not_disturb';
            final pr = presenceOf(c, target);
            final badgeColor = isDnd ? c.busy : (pr?.$2 ?? c.busy);
            final textColor = isDnd ? c.busyText : (pr?.$2 ?? c.busyText);
            final labelText = isDnd ? 'Auto-DND' : 'Auto · ${pr?.$3 ?? 'DND'}';
            return Tooltip(
              message: p.autoDndAlertMessage.isNotEmpty
                  ? p.autoDndAlertMessage
                  : tr('Non disturbare automatico attivo'),
              child: Container(
                height: 36,
                padding: const EdgeInsets.symmetric(horizontal: DrinSpace.s3),
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: 0.14),
                  border: Border.all(color: badgeColor),
                  borderRadius: BorderRadius.circular(DrinRadius.pill),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      pr?.$1 ?? Icons.do_not_disturb_on_rounded,
                      size: 14,
                      color: textColor,
                    ),
                    if (!phoneLayout) ...[
                      const SizedBox(width: 4),
                      Text(
                        labelText,
                        style: DrinText.detail.copyWith(
                          color: textColor,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          }();
    final desktopPeerWidget = !p.desktopPeerOnline
        ? null
        : Tooltip(
            message: p.desktopPeerStatusText,
            child: InkWell(
              onTap: () {
                final messenger = ScaffoldMessenger.maybeOf(context);
                if (messenger == null) return;
                messenger.showSnackBar(
                  SnackBar(content: Text(p.desktopPeerStatusText)),
                );
              },
              borderRadius: BorderRadius.circular(DrinRadius.pill),
              child: Container(
                height: 36,
                padding: EdgeInsets.symmetric(
                  horizontal: phoneLayout ? DrinSpace.s2 : DrinSpace.s3,
                ),
                decoration: BoxDecoration(
                  color: c.primary.withValues(alpha: 0.12),
                  border: Border.all(color: c.primary.withValues(alpha: 0.4)),
                  borderRadius: BorderRadius.circular(DrinRadius.pill),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.computer_rounded, size: 15, color: c.primary),
                    if (!phoneLayout) ...[
                      const SizedBox(width: 6),
                      Text(
                        tr('Desktop'),
                        style: DrinText.detail.copyWith(
                          color: c.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
    final search = SearchBox(
      phone: p,
      onCall: _call,
      onVideoCall: (n) => p.dial(n, video: true),
      onOpenMiniHud: phoneLayout ? null : () => _setMiniHud(true),
      onOpenPreferences: _openPreferences,
      onSetPresence: _setPresence,
      focusNode: _searchFocus,
    );
    final accountMenu = PopupMenuButton<String>(
      tooltip: tr('Account'),
      position: PopupMenuPosition.under,
      onSelected: (v) => switch (v) {
        'rename' => _renameProfile(),
        'logout' => _logout(),
        'lang:it' => p.setLanguage(AppLang.it),
        'lang:en' => p.setLanguage(AppLang.en),
        'theme:system' => p.setThemeMode(ThemeMode.system),
        'theme:light' => p.setThemeMode(ThemeMode.light),
        'theme:dark' => p.setThemeMode(ThemeMode.dark),
        _ => _openPreferences(),
      },
      itemBuilder: (_) {
        // Ogni voce: icona a sinistra, testo, spunta a destra se scelta;
        // stessi rientri per tutte.
        PopupMenuItem<String> item(
          String value,
          IconData icon,
          String label, {
          bool checked = false,
          bool enabled = true,
        }) => PopupMenuItem(
          value: value,
          enabled: enabled,
          height: 40,
          child: Row(
            children: [
              Icon(icon, size: 18, color: c.muted),
              const SizedBox(width: DrinSpace.s3),
              Expanded(child: Text(label)),
              if (checked) ...[
                const SizedBox(width: DrinSpace.s3),
                Icon(Icons.check_rounded, size: 18, color: c.primary),
              ],
            ],
          ),
        );
        return [
          item('prefs', Icons.tune_rounded, tr('Preferenze')),
          item('rename', Icons.edit_outlined, tr('Rinomina account…')),
          const PopupMenuDivider(),
          // Lingua e tema: si applicano subito, restando dove si è.
          for (final (l, label) in const [
            (AppLang.it, 'Italiano'),
            (AppLang.en, 'English'),
          ])
            item(
              'lang:${l.name}',
              Icons.translate_rounded,
              label,
              checked: appLang.value == l,
            ),
          const PopupMenuDivider(),
          for (final (m, icon, label) in [
            (
              ThemeMode.system,
              Icons.brightness_auto_rounded,
              tr('Tema di sistema'),
            ),
            (ThemeMode.light, Icons.light_mode_rounded, tr('Tema chiaro')),
            (ThemeMode.dark, Icons.dark_mode_rounded, tr('Tema scuro')),
          ])
            item(
              'theme:${m.name}',
              icon,
              label,
              checked: appThemeMode.value == m,
            ),
          const PopupMenuDivider(),
          item(
            'logout',
            Icons.logout_rounded,
            tr('Esci (logout)'),
            enabled: p.calls.isEmpty,
          ),
        ];
      },
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: phoneLayout ? 4 : 10,
          vertical: 4,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircleAvatar(
              radius: 17,
              backgroundColor: c.avatar,
              // Nome della persona dal PBX se c'è ("305" non dà iniziali).
              child: initialsOrIcon(
                p.primaryConnection?.directory
                        .where((e) => e.number == account?.username)
                        .firstOrNull
                        ?.name ??
                    account?.displayName ??
                    p.settings.profileName,
                icon: Icons.person_rounded,
                style: DrinText.label.copyWith(color: c.ink),
              ),
            ),
            if (!phoneLayout) ...[
              const SizedBox(width: 10),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    account == null
                        ? tr('Nessun account')
                        : (account.displayName.isNotEmpty
                              ? account.displayName
                              : account.username),
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: c.text,
                    ),
                  ),
                  Text(
                    [
                      if (p.settings.profileName.isNotEmpty)
                        p.settings.profileName,
                      account?.domain ?? tr('Configura'),
                    ].join(' · '),
                    style: TextStyle(fontSize: 12, color: c.muted),
                  ),
                ],
              ),
            ],
            const SizedBox(width: 4),
            Icon(Icons.expand_more_rounded, size: 18, color: c.muted),
          ],
        ),
      ),
    );

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      decoration: BoxDecoration(
        color: c.side,
        border: Border(bottom: BorderSide(color: c.border)),
      ),
      child: Row(
        children: [
          regWidget,
          if (presenceWidget != null) ...[
            const SizedBox(width: 8),
            presenceWidget,
          ],
          if (autoDndWidget != null) ...[
            const SizedBox(width: 8),
            autoDndWidget,
          ],
          if (desktopPeerWidget != null) ...[
            const SizedBox(width: 8),
            desktopPeerWidget,
          ],
          // Ricerca e account sempre contro il bordo destro: prima Spacer e
          // Flexible si dividevano lo spazio e, con la ricerca al massimo di
          // 420, l'avanzo finiva dopo l'account (vuoto a destra).
          Expanded(
            child: Align(alignment: Alignment.centerRight, child: search),
          ),
          const SizedBox(width: 8),
          _functionKeysButton(c),
          const SizedBox(width: 6),
          IconButton(
            tooltip: tr('Mini-HUD compatto'),
            style: DrinButtons.iconStyle(
              context,
              size: DrinButtonSize.md,
              shrinkWrap: true,
            ),
            onPressed: () => _setMiniHud(true),
            icon: Icon(
              Icons.picture_in_picture_alt_rounded,
              size: DrinButtons.iconOf(DrinButtonSize.md),
              color: c.muted,
            ),
          ),
          const SizedBox(width: 4),
          // Account in uso (DECISIONS "Un account vivo alla volta").
          accountMenu,
        ],
      ),
    );
  }
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.section,
    required this.missed,
    required this.voicemailNew,
    required this.pbxAlerts,
    required this.showLive,
    required this.live,
    required this.menu,
    required this.onSection,
    this.update,
    this.onUpdate,
  });
  final _Section section;
  final int missed;
  final int voicemailNew;
  final int pbxAlerts;
  final bool showLive;

  /// Chiamate in corso sul PBX (badge neutro: è un'informazione, non un avviso).
  final List<LiveCall> live;

  /// Ordine delle sezioni per Ctrl+1…5 (mostrato nel tooltip).
  final List<_Section> menu;
  final ValueChanged<_Section> onSection;

  /// Versione disponibile (aggiornamento non ancora installato).
  final String? update;
  final VoidCallback? onUpdate;

  @override
  Widget build(BuildContext context) {
    final c = context.drin;
    Widget sideItem(
      IconData icon,
      String label,
      bool selected,
      VoidCallback? onTap,
      Widget? trailing,
    ) => Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: AnimatedContainer(
        duration: DrinMotion.of(context, DrinMotion.fast),
        curve: DrinMotion.curve,
        decoration: BoxDecoration(
          color: selected ? c.panel : Colors.transparent,
          borderRadius: BorderRadius.circular(DrinRadius.row),
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(DrinRadius.row),
            onTap: onTap,
            child: SizedBox(
              height: 44,
              child: Row(
                children: [
                  AnimatedContainer(
                    duration: DrinMotion.of(context, DrinMotion.fast),
                    curve: DrinMotion.curve,
                    width: 3,
                    height: selected ? 20 : 0,
                    decoration: BoxDecoration(
                      color: selected ? c.primary : Colors.transparent,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Icon(icon, size: 20, color: selected ? c.primary : c.muted),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      label,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: selected ? c.primary : c.ink,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w400,
                      ),
                    ),
                  ),
                  ?trailing,
                  const SizedBox(width: 10),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    Widget item(
      IconData icon,
      String label,
      bool selected,
      VoidCallback? onTap, {
      Widget? trailing,
      _Section? of,
    }) {
      final n = of == null ? -1 : menu.indexOf(of);
      final keys = of == _Section.preferences
          ? 'Ctrl + ,'
          : n < 0
          ? null
          : 'Ctrl + ${n + 1}';
      final row = sideItem(icon, label, selected, onTap, trailing);
      return keys == null
          ? row
          : Tooltip(message: '$label · $keys', preferBelow: false, child: row);
    }

    return Container(
      width: 228,
      padding: const EdgeInsets.fromLTRB(12, 20, 12, 20),
      decoration: BoxDecoration(
        color: c.side,
        border: Border(right: BorderSide(color: c.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const DrinLogo(height: 36),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        'DrinPhone',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.2,
                          color: c.text,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    const ChannelBadge(),
                  ],
                ),
              ],
            ),
          ),
          item(
            Icons.grid_view_rounded,
            tr('Interni'),
            section == _Section.extensions,
            () => onSection(_Section.extensions),
            of: _Section.extensions,
          ),
          if (showLive)
            item(
              Icons.graphic_eq_rounded,
              tr('Live'),
              section == _Section.live,
              () => onSection(_Section.live),
              of: _Section.live,
              trailing: LiveBadge(
                talking: live.where((x) => !x.ringing).length,
                ringing: live.where((x) => x.ringing).length,
              ),
            ),
          item(
            Icons.import_contacts_rounded,
            tr('Rubrica'),
            section == _Section.contacts,
            () => onSection(_Section.contacts),
            of: _Section.contacts,
          ),
          item(
            Icons.history_rounded,
            tr('Registro chiamate'),
            section == _Section.history,
            () => onSection(_Section.history),
            of: _Section.history,
            trailing: CountBadge(missed, alert: true),
          ),
          item(
            Icons.voicemail_rounded,
            tr('Casella vocale'),
            section == _Section.voicemail,
            () => onSection(_Section.voicemail),
            of: _Section.voicemail,
            trailing: CountBadge(voicemailNew, alert: true),
          ),
          if (showLive)
            item(
              Icons.timeline_rounded,
              tr('Eventi PBX'),
              section == _Section.pbxEvents,
              () => onSection(_Section.pbxEvents),
              of: _Section.pbxEvents,
              trailing: CountBadge(pbxAlerts, alert: true),
            ),
          const Spacer(),
          if (update != null)
            item(
              Icons.system_update_alt_rounded,
              tr('Aggiorna a {v}', {'v': update!}),
              false,
              onUpdate!,
            ),
          item(
            Icons.tune_rounded,
            tr('Preferenze'),
            section == _Section.preferences,
            () => onSection(_Section.preferences),
            of: _Section.preferences,
          ),
        ],
      ),
    );
  }
}

class _ExtensionsView extends StatefulWidget {
  const _ExtensionsView({
    super.key,
    required this.phone,
    required this.onCall,
    this.onShowLive,
  });
  final PhoneController phone;
  final ValueChanged<String> onCall;

  /// Apre Chiamate in corso con la chiamata dell'interno in evidenza.
  final ValueChanged<String>? onShowLive;

  @override
  State<_ExtensionsView> createState() => _ExtensionsViewState();
}

class _ExtensionsViewState extends State<_ExtensionsView> {
  /// Togliere un preferito si annulla dall'avviso (aggiungerlo si vede).
  void _toggleFavorite(Extension e) {
    final was = phone.isFavorite(e);
    phone.toggleFavorite(e);
    if (!was) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(tr('{n} tolto dai preferiti', {'n': e.number})),
          action: SnackBarAction(
            label: tr('Annulla'),
            onPressed: () => phone.toggleFavorite(e),
          ),
        ),
      );
  }

  int _page = 0;
  String? _pageGroup;
  BlfStatus? _blfFilter;

  /// Preferenze di vista salvate (ognuna per conto suo, PIANO-AZIONE H).
  /// Vista a righe: scelta dall'utente; sempre sul telefono (DESIGN.md §7).
  bool get _compact => phone.viewFlag('ext.rows') || isPhoneLayout(context);
  String get _sort => phone.viewPref('ext.sort', 'number');
  bool get _byState => phone.viewFlag('ext.byState');

  /// Numeri prima come numeri (2 < 10), poi come testo.
  static int _byNumber(Extension a, Extension b) {
    final x = int.tryParse(a.number), y = int.tryParse(b.number);
    if (x != null && y != null) return x.compareTo(y);
    return a.number.compareTo(b.number);
  }

  /// Gruppo di stato: 0 al telefono (chiamata attiva), 1 squilla, 2 libero,
  /// 3 in Non disturbare (senza chiamata attiva), 4 altro, 5 non registrato.
  int _stateRank(Extension e, ExtensionLive? live) {
    if (live != null) {
      return live.state == LiveState.ringing || live.state == LiveState.calling
          ? 1
          : 0;
    }
    if (phone.presenceOf(e) == 'do_not_disturb') return 3;
    return switch (phone.blfOf(e)) {
      BlfStatus.busy => 0,
      BlfStatus.ringing => 1,
      BlfStatus.idle => 2,
      BlfStatus.offline => 5,
      _ => 4,
    };
  }

  List<String> get _stateTitles => [
    tr('Al telefono'),
    tr('Squillano'),
    tr('Liberi'),
    tr('Non disturbare'),
    tr('Stato sconosciuto'),
    tr('Non registrati'),
  ];

  PhoneController get phone => widget.phone;

  /// Schede per pagina: abbastanza per riempire uno schermo grande.
  static const pageSize = 60;

  Future<void> _add(BuildContext context) async {
    final name = TextEditingController();
    final number = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Aggiungi interno')),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: name,
                decoration: InputDecoration(labelText: tr('Nome')),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: number,
                decoration: InputDecoration(labelText: tr('Numero / interno')),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Annulla')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Aggiungi')),
          ),
        ],
      ),
    );
    if (ok == true && number.text.trim().isNotEmpty) {
      final n = number.text.trim();
      await phone.addExtension(
        Extension(name.text.trim().isEmpty ? n : name.text.trim(), n),
      );
    }
    name.dispose();
    number.dispose();
  }

  static bool _hasGroups(PhoneController p) =>
      p.connections.length > 1 || p.connections.any((x) => x.orgs.isNotEmpty);

  String _groupTitle() {
    final g = phone.selectedGroup;
    if (g == null) return tr('Tutti gli interni');
    if (g == PhoneController.favoritesGroup) return tr('Preferiti');
    final parts = g.split(':');
    final conn = phone.connections.where((c) => c.id == parts[0]).firstOrNull;
    if (conn == null) return tr('Tutti gli interni');
    if (parts.length == 1) return conn.label;
    return conn.orgs.where((o) => '${o.id}' == parts[1]).firstOrNull?.name ??
        conn.label;
  }

  /// Reparto selezionato (`<pbx>:<org>`), non un PBX intero o i Preferiti.
  static bool _isOrg(String? g) => g != null && g.split(':').length > 1;

  /// Pillola filtro BLF a soli simboli (il colore/icona indica già lo stato;
  /// la parola sta nel tooltip).
  Widget _filterChip(
    DrinColors c, {
    required BlfStatus? status,
    required String tooltip,
    required Widget symbol,
    required int count,
  }) {
    final selected = _blfFilter == status;
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: Tooltip(
        message: tooltip,
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: () => setState(() {
            _blfFilter = selected && status != null ? null : status;
            _page = 0;
          }),
          child: AnimatedContainer(
            duration: DrinMotion.of(context, DrinMotion.fast),
            curve: DrinMotion.curve,
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: selected ? c.panel : c.raised,
              border: Border.all(color: selected ? c.primary : c.line),
              borderRadius: BorderRadius.circular(DrinRadius.pill),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                symbol,
                const SizedBox(width: 6),
                Text(
                  '$count',
                  style: DrinText.label.copyWith(
                    color: selected ? c.primary : c.ink,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Schede (due righe: identità, poi pulsanti) o righe dense da 52 su più
  /// colonne (densità Centralino).
  SliverGridDelegate get _delegate => SliverGridDelegateWithMaxCrossAxisExtent(
    maxCrossAxisExtent: _compact ? 520 : 300,
    mainAxisExtent: _compact ? 52 : 120,
    crossAxisSpacing: 10,
    mainAxisSpacing: _compact ? 6 : 10,
  );

  /// Raggruppati per stato: intestazione con simbolo e conteggio, poi la
  /// griglia del gruppo; tutti insieme, senza pagine.
  Widget _groupedGrid(
    DrinColors c,
    List<Extension> list,
    Widget Function(Extension) tile,
    ExtensionLive? Function(Extension) liveOf,
  ) {
    final groups = List.generate(6, (_) => <Extension>[]);
    for (final e in list) {
      groups[_stateRank(e, liveOf(e))].add(e);
    }
    final colors = [c.busy, c.squilloLine, c.ok, c.busy, c.muted, c.away];
    final icons = [
      Icons.call_rounded,
      Icons.ring_volume_rounded,
      Icons.check_circle_outline_rounded,
      Icons.do_not_disturb_on_rounded,
      Icons.help_outline_rounded,
      Icons.cloud_off_rounded,
    ];
    return CustomScrollView(
      key: ValueKey(('groups', _pageGroup, _blfFilter, _compact, _sort)),
      slivers: [
        for (var g = 0; g < groups.length; g++)
          if (groups[g].isNotEmpty) ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.only(
                  top: g == groups.indexWhere((x) => x.isNotEmpty)
                      ? 0
                      : DrinSpace.s4,
                  bottom: DrinSpace.s2,
                ),
                child: Row(
                  children: [
                    Icon(icons[g], size: 16, color: colors[g]),
                    const SizedBox(width: DrinSpace.s2),
                    Text(
                      _stateTitles[g],
                      style: DrinText.heading.copyWith(color: c.ink),
                    ),
                    const SizedBox(width: DrinSpace.s2),
                    CountBadge(groups[g].length),
                  ],
                ),
              ),
            ),
            SliverGrid(
              gridDelegate: _delegate,
              delegate: SliverChildBuilderDelegate(
                (_, i) => tile(groups[g][i]),
                childCount: groups[g].length,
              ),
            ),
          ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.drin;
    // Cambio gruppo: si riparte dalla prima pagina.
    if (_pageGroup != phone.selectedGroup) {
      _pageGroup = phone.selectedGroup;
      _page = 0;
    }
    final allInGroup = phone.visibleExtensions;
    final idleCount = allInGroup
        .where((e) => phone.blfOf(e) == BlfStatus.idle)
        .length;
    final busyCount = allInGroup
        .where((e) => phone.blfOf(e) == BlfStatus.busy)
        .length;
    final ringingCount = allInGroup
        .where((e) => phone.blfOf(e) == BlfStatus.ringing)
        .length;
    // Chi è in chiamata adesso, per connessione (calcolato una volta).
    final lives = {for (final x in phone.connections) x.id: x.extensionCalls};
    final primaryId = phone.primaryConnection?.id ?? '';
    ExtensionLive? liveOf(Extension e) =>
        lives[e.source.isEmpty ? primaryId : e.source]?[e.number];
    final list =
        (_blfFilter == null
              ? [...allInGroup]
              : allInGroup.where((e) => phone.blfOf(e) == _blfFilter).toList())
          ..sort(switch (_sort) {
            'name' => (a, b) {
              // I soli numeri in fondo, il resto alfabetico.
              final na = nameIsNumber(a.name, a.number);
              final nb = nameIsNumber(b.name, b.number);
              if (na != nb) return na ? 1 : -1;
              final r = a.name.toLowerCase().compareTo(b.name.toLowerCase());
              return r != 0 ? r : _byNumber(a, b);
            },
            'status' => (a, b) {
              final r = _stateRank(
                a,
                liveOf(a),
              ).compareTo(_stateRank(b, liveOf(b)));
              return r != 0 ? r : _byNumber(a, b);
            },
            _ => _byNumber,
          });
    final pages = (list.length + pageSize - 1) ~/ pageSize;
    if (_page >= pages && pages > 0) _page = pages - 1;
    final slice = Pager.slice(list, _page, pageSize);
    Widget dot(Color color) => Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
    Widget tile(Extension e) {
      final dir = phone.primaryConnection?.directory
          .where((x) => x.number == e.number)
          .firstOrNull;
      final live = lives[e.source.isEmpty ? primaryId : e.source]?[e.number];
      final blf = phone.blfOf(e);
      final canPickup = phone.canPickupExtension(e, live: live);
      final watchingBusy = phone.isWatchingBusy(e);
      final canWatchBusy =
          phone.isCallable(e) &&
          (blf == BlfStatus.busy ||
              (live != null && live.state != LiveState.ringing));
      return _ExtensionTile(
        live: live,
        liveName: live == null ? '' : phone.nameFor(live.other),
        details: [
          if ((dir?.email ?? '').isNotEmpty)
            (Icons.alternate_email_rounded, dir!.email),
          if ((dir?.mobile ?? '').isNotEmpty)
            (Icons.smartphone_rounded, dir!.mobile),
        ],
        compact: _compact,
        ext: e,
        callable: phone.isCallable(e),
        canDial: phone.canDial,
        blf: blf,
        blfStale: phone.blfStale(e),
        presence: phone.presenceOf(e),
        favorite: phone.isFavorite(e),
        onFavorite: () => _toggleFavorite(e),
        // Tramite l'account SIP del PBX dell'interno.
        onCall: () => phone.dial(e.number, via: e),
        onPickup: canPickup ? () => phone.pickupExtension(e) : null,
        watchingBusy: watchingBusy,
        canWatchBusy: canWatchBusy,
        onToggleBusyWatch: () => phone.toggleBusyWatch(e),
        onVideoCall: phone.videoEnabled
            ? () => phone.dial(e.number, via: e, video: true)
            : null,
        onRemove: phone.isManual(e) ? () => phone.removeExtension(e) : null,
        // Clic sul segnalino: la chiamata in Chiamate in corso.
        onLiveTap: live == null
            ? null
            : () => widget.onShowLive?.call(e.number),
      );
    }

    final narrow = MediaQuery.sizeOf(context).width < 720;
    final controls = <Widget>[
      if (allInGroup.isNotEmpty) ...[
        _filterChip(
          c,
          status: null,
          tooltip: tr('Tutti gli interni'),
          symbol: Icon(
            Icons.grid_view_rounded,
            size: 14,
            color: _blfFilter == null ? c.accent : c.muted,
          ),
          count: allInGroup.length,
        ),
        _filterChip(
          c,
          status: BlfStatus.idle,
          tooltip: tr('Libero'),
          symbol: dot(c.ok),
          count: idleCount,
        ),
        _filterChip(
          c,
          status: BlfStatus.busy,
          tooltip: tr('Occupato'),
          symbol: dot(c.busy),
          count: busyCount,
        ),
        if (ringingCount > 0 || _blfFilter == BlfStatus.ringing)
          _filterChip(
            c,
            status: BlfStatus.ringing,
            tooltip: tr('Squilla'),
            symbol: Icon(
              Icons.ring_volume_rounded,
              size: 14,
              color: c.ringing,
            ),
            count: ringingCount,
          ),
        PopupMenuButton<String>(
          tooltip: tr('Ordina e raggruppa'),
          style: DrinButtons.iconStyle(
            context,
            size: DrinButtonSize.sm,
            shrinkWrap: true,
          ),
          icon: Icon(
            Icons.sort_rounded,
            size: DrinButtons.iconOf(DrinButtonSize.sm),
            color: c.muted,
          ),
          position: PopupMenuPosition.under,
          onSelected: (v) => v == 'byState'
              ? phone.setViewFlag('ext.byState', !_byState)
              : phone.setViewPref('ext.sort', v),
          itemBuilder: (_) {
            PopupMenuItem<String> item(
              String v,
              IconData icon,
              String label,
              bool on,
            ) => PopupMenuItem(
              value: v,
              height: 40,
              child: Row(
                children: [
                  Icon(icon, size: 18, color: c.muted),
                  const SizedBox(width: DrinSpace.s3),
                  Expanded(child: Text(label)),
                  if (on)
                    Icon(
                      Icons.check_rounded,
                      size: 18,
                      color: c.primary,
                    ),
                ],
              ),
            );
            return [
              item(
                'number',
                Icons.tag_rounded,
                tr('Ordina per numero'),
                _sort == 'number',
              ),
              item(
                'name',
                Icons.sort_by_alpha_rounded,
                tr('Ordina per nome'),
                _sort == 'name',
              ),
              item(
                'status',
                Icons.call_rounded,
                tr('Ordina per stato'),
                _sort == 'status',
              ),
              const PopupMenuDivider(),
              item(
                'byState',
                Icons.view_agenda_outlined,
                tr('Raggruppa per stato'),
                _byState,
              ),
            ];
          },
        ),
        if (!isPhoneLayout(context))
        IconButton(
          tooltip: _compact ? tr('Vista a schede') : tr('Vista a righe'),
          style: DrinButtons.iconStyle(
            context,
            size: DrinButtonSize.sm,
            shrinkWrap: true,
          ),
          onPressed: () => phone.setViewFlag('ext.rows', !_compact),
          icon: Icon(
            _compact ? Icons.grid_view_rounded : Icons.view_list_rounded,
            size: DrinButtons.iconOf(DrinButtonSize.sm),
            color: c.muted,
          ),
        ),
        IconButton(
          tooltip: tr('Legenda degli stati'),
          style: DrinButtons.iconStyle(
            context,
            size: DrinButtonSize.sm,
            shrinkWrap: true,
          ),
          onPressed: () => showStatusLegend(context),
          icon: Icon(
            Icons.help_outline_rounded,
            size: DrinButtons.iconOf(DrinButtonSize.sm),
            color: c.muted,
          ),
        ),
      ],
      if (_isOrg(phone.selectedGroup))
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Checkbox(
              value: phone.directMembersOnly,
              onChanged: (v) => phone.setDirectMembersOnly(v ?? false),
            ),
            Text(
              tr('Solo membri diretti'),
              style: TextStyle(fontSize: 13, color: c.muted),
            ),
          ],
        ),
      // Senza pannello reparti, il filtro Preferiti sta nell'intestazione.
      if (!_hasGroups(phone))
        IconButton(
          tooltip: tr('Preferiti'),
          style: DrinButtons.iconStyle(
            context,
            size: DrinButtonSize.sm,
            shrinkWrap: true,
          ),
          isSelected: phone.selectedGroup == PhoneController.favoritesGroup,
          onPressed: () => phone.selectGroup(
            phone.selectedGroup == PhoneController.favoritesGroup
                ? null
                : PhoneController.favoritesGroup,
          ),
          icon: Icon(
            Icons.star_border_rounded,
            size: DrinButtons.iconOf(DrinButtonSize.sm),
            color: c.muted,
          ),
          selectedIcon: Icon(
            Icons.star_rounded,
            size: DrinButtons.iconOf(DrinButtonSize.sm),
            color: c.brand,
          ),
        ),
      // Aggiunta manuale solo nel contesto "Tutti gli interni".
      if (phone.selectedGroup == null)
        IconButton.filledTonal(
          tooltip: tr('Aggiungi interno'),
          style: DrinButtons.iconStyle(
            context,
            size: DrinButtonSize.sm,
            backgroundColor: c.keyBtn,
            foregroundColor: c.accent,
            shrinkWrap: true,
          ),
          onPressed: () => _add(context),
          icon: Icon(
            Icons.person_add_alt_1_rounded,
            size: DrinButtons.iconOf(DrinButtonSize.sm),
          ),
        ),
    ];

    void openGroupsSheet() => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: c.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: SizedBox(
          height: MediaQuery.sizeOf(ctx).height * 0.72,
          child: _GroupsPanel(
            phone: phone,
            inSheet: true,
            onPick: () => Navigator.of(ctx).pop(),
          ),
        ),
      ),
    );

    final phoneLayout = isPhoneLayout(context);
    final grid = Container(
      margin: phoneLayout ? EdgeInsets.zero : EdgeInsets.all(narrow ? 10 : 16),
      padding: phoneLayout
          ? const EdgeInsets.fromLTRB(
              DrinSpace.s4,
              DrinSpace.s2,
              DrinSpace.s4,
              0,
            )
          : EdgeInsets.all(narrow ? 12 : 16),
      decoration: phoneLayout
          ? null
          : BoxDecoration(
              color: c.surface,
              border: Border.all(color: c.border),
              borderRadius: BorderRadius.circular(14),
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Telefono: il titolo è nella barra in alto; qui solo il reparto
          // (se ce ne sono) e i filtri su una riga che scorre.
          if (phoneLayout) ...[
            if (_hasGroups(phone))
              Padding(
                padding: const EdgeInsets.only(bottom: DrinSpace.s2),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _groupTitle(),
                        overflow: TextOverflow.ellipsis,
                        style: DrinText.heading.copyWith(color: c.ink),
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed: openGroupsSheet,
                      icon: const Icon(Icons.account_tree_outlined, size: 16),
                      label: Text(tr('Reparti')),
                    ),
                  ],
                ),
              ),
            if (controls.isNotEmpty)
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final w in controls)
                      Padding(
                        padding: const EdgeInsets.only(right: DrinSpace.s1),
                        child: w,
                      ),
                  ],
                ),
              ),
          ] else if (narrow) ...[
            Row(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          _groupTitle(),
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.2,
                            color: c.text,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      CountBadge(list.length),
                    ],
                  ),
                ),
                if (_hasGroups(phone))
                  OutlinedButton.icon(
                    onPressed: openGroupsSheet,
                    icon: const Icon(Icons.account_tree_outlined, size: 16),
                    label: Text(tr('Reparti')),
                  ),
              ],
            ),
            if (controls.isNotEmpty) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: controls,
              ),
            ],
          ] else
            Row(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          _groupTitle(),
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.2,
                            color: c.text,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      CountBadge(list.length),
                    ],
                  ),
                ),
                Wrap(
                  spacing: DrinSpace.s1,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: controls,
                ),
              ],
            ),
          const SizedBox(height: 14),
          Expanded(
            child: AnimatedSectionSwitch(
              child: list.isEmpty
                  ? Center(
                      key: ValueKey(('empty', _pageGroup, _blfFilter)),
                      child: Text(
                        tr(
                          'Nessun interno. Aggiungi quelli che chiami più spesso.',
                        ),
                        textAlign: TextAlign.center,
                        style: TextStyle(color: c.muted),
                      ),
                    )
                  : _byState
                  ? _groupedGrid(c, list, tile, liveOf)
                  : GridView.builder(
                      key: ValueKey((
                        'grid',
                        _pageGroup,
                        _blfFilter,
                        _page,
                        _compact,
                        _sort,
                      )),
                      gridDelegate: _delegate,
                      itemCount: slice.length,
                      itemBuilder: (_, i) => tile(slice[i]),
                    ),
            ),
          ),
          if (!_byState) ...[
            const SizedBox(height: 8),
            Pager(
              total: list.length,
              page: _page,
              pageSize: pageSize,
              onPage: (i) => setState(() => _page = i),
            ),
          ],
          if (phone.apiSummary.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                phone.apiSummary,
                textAlign: TextAlign.right,
                style: TextStyle(fontSize: 11, color: c.muted),
              ),
            ),
        ],
      ),
    );
    // Pannello reparti solo se un PBX li fornisce: di default non c'è (DECISIONS 2026-10-28).
    if (!_hasGroups(phone) || narrow) return grid;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _GroupsPanel(phone: phone),
        Expanded(child: grid),
      ],
    );
  }
}

/// Scheda compatta: avatar (stato linea + presenza), nome, numero, simbolo di chiamata.
/// La stella dei preferiti compare al passaggio del mouse o se già preferito.
class _ExtensionTile extends StatefulWidget {
  const _ExtensionTile({
    required this.ext,
    required this.callable,
    required this.canDial,
    required this.blf,
    this.blfStale = false,
    required this.presence,
    required this.favorite,
    required this.onFavorite,
    required this.onCall,
    this.onPickup,
    this.watchingBusy = false,
    this.canWatchBusy = false,
    this.onToggleBusyWatch,
    this.onVideoCall,
    required this.onRemove,
    this.compact = false,
    this.details = const [],
    this.live,
    this.liveName = '',
    this.onLiveTap,
  });

  /// In chiamata adesso (eventi 30011) e nome dell'altro capo.
  final ExtensionLive? live;
  final String liveName;
  final VoidCallback? onLiveTap;

  /// Email e cellulare dall'elenco del PBX, per la scheda al passaggio.
  final List<(IconData, String)> details;

  /// Riga densa (vista "righe"): tutto su una riga alta 52, azioni a destra.
  final bool compact;
  final Extension ext;
  final bool callable;
  final bool canDial;
  final BlfStatus? blf;
  final bool blfStale;
  final String presence;
  final bool favorite;
  final VoidCallback onFavorite;
  final VoidCallback onCall;
  final VoidCallback? onPickup;
  final bool watchingBusy;
  final bool canWatchBusy;
  final VoidCallback? onToggleBusyWatch;

  /// Null se le videochiamate sono spente in Preferenze > Video.
  final VoidCallback? onVideoCall;
  final VoidCallback? onRemove;

  @override
  State<_ExtensionTile> createState() => _ExtensionTileState();
}

class _ExtensionTileState extends State<_ExtensionTile> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = context.drin;
    final w = widget;
    final ext = w.ext, blf = w.blf, onRemove = w.onRemove;
    final callable = w.callable, canDial = w.canDial, onCall = w.onCall;
    final favorite = w.favorite, onFavorite = w.onFavorite;
    final live = w.live;
    final liveChip = live == null
        ? null
        : Flexible(
            child: Padding(
              padding: const EdgeInsets.only(left: DrinSpace.s2),
              child: FadeIn(
                key: ValueKey(live.state),
                child: GestureDetector(
                  onTap: w.onLiveTap,
                  child: MouseRegion(
                    cursor: w.onLiveTap == null
                        ? MouseCursor.defer
                        : SystemMouseCursors.click,
                    child: LiveChip(live, otherName: w.liveName),
                  ),
                ),
              ),
            ),
          );
    final identity = Row(
      children: [
        StatusAvatar(
          name: ext.name,
          blf: blf,
          stale: w.blfStale,
          presence: w.presence,
          size: w.compact ? 32 : 40,
          badgeBg: c.card,
          details: w.details,
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (nameIsNumber(ext.name, ext.number))
                // Senza nome vero: il numero una volta sola.
                Row(
                  children: [
                    Text(
                      ext.number,
                      style: mono(blf == BlfStatus.offline ? c.muted : c.text),
                    ),
                    ?liveChip,
                  ],
                )
              else ...[
                Text(
                  ext.name,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: blf == BlfStatus.offline ? c.muted : c.text,
                  ),
                ),
                const SizedBox(height: 2),
                // Numero e, se è in chiamata, con chi e da quanto.
                Row(
                  children: [
                    Text(ext.number, style: mono(c.muted, size: 12)),
                    ?liveChip,
                  ],
                ),
              ],
            ],
          ),
        ),
        if (onRemove != null)
          Tooltip(
            message: tr('Inserito a mano · tasto destro per rimuovere'),
            child: Icon(Icons.push_pin_outlined, size: 14, color: c.muted),
          ),
        if (w.watchingBusy || (w.canWatchBusy && _hover))
          FadeIn(
            child: IconButton(
              tooltip: w.watchingBusy
                  ? tr('Annulla avviso quando si libera')
                  : tr('Avvisami appena si libera'),
              style: DrinButtons.iconStyle(
                context,
                size: DrinButtonSize.xs,
                shrinkWrap: true,
              ),
              onPressed: w.onToggleBusyWatch,
              icon: Icon(
                w.watchingBusy
                    ? Icons.notifications_active_rounded
                    : Icons.notifications_none_rounded,
                size: 16,
                color: w.watchingBusy ? c.primary : c.muted,
              ),
            ),
          ),
        if (favorite || _hover)
          FadeIn(
            child: IconButton(
              tooltip: favorite
                  ? tr('Togli dai preferiti')
                  : tr('Aggiungi ai preferiti'),
              style: DrinButtons.iconStyle(
                context,
                size: DrinButtonSize.xs,
                shrinkWrap: true,
              ),
              onPressed: onFavorite,
              icon: Icon(
                favorite ? Icons.star_rounded : Icons.star_border_rounded,
                size: 16,
                color: favorite ? c.brand : c.muted,
              ),
            ),
          ),
      ],
    );
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: DrinMotion.of(context, DrinMotion.fast),
        curve: DrinMotion.curve,
        decoration: BoxDecoration(
          color: _hover
              ? Color.alphaBlend(c.primary.withValues(alpha: 0.04), c.card)
              : c.card,
          border: Border.all(
            color: _hover ? c.primary.withValues(alpha: 0.45) : c.border,
          ),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Material(
          type: MaterialType.transparency,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
          borderRadius: BorderRadius.circular(12),
          // Doppio clic sulla scheda = chiama, come nei softphone desktop.
          onDoubleTap: canDial && callable ? onCall : null,
          // Tasto destro: tutte le azioni sull'interno.
          onSecondaryTapDown: (d) =>
              showActionsMenu(context, d.globalPosition, [
                if (w.onPickup != null)
                  (
                    Icons.phone_in_talk_rounded,
                    tr('Rispondi per {n}', {'n': ext.number}),
                    w.onPickup,
                  ),
                (
                  Icons.call_rounded,
                  tr('Chiama'),
                  canDial && callable ? onCall : null,
                ),
                if (w.onVideoCall != null)
                  (
                    Icons.videocam_rounded,
                    tr('Videochiamata'),
                    canDial && callable ? w.onVideoCall : null,
                  ),
                if (w.watchingBusy || w.canWatchBusy)
                  (
                    w.watchingBusy
                        ? Icons.notifications_off_outlined
                        : Icons.notifications_active_outlined,
                    w.watchingBusy
                        ? tr('Annulla avviso quando si libera')
                        : tr('Avvisami appena si libera'),
                    w.onToggleBusyWatch,
                  ),
                copyAction(context, ext.number),
                (
                  favorite ? Icons.star_rounded : Icons.star_outline_rounded,
                  favorite
                      ? tr('Togli dai preferiti')
                      : tr('Aggiungi ai preferiti'),
                  onFavorite,
                ),
                if (onRemove != null) ...[
                  null,
                  (Icons.delete_outline_rounded, tr('Rimuovi'), onRemove),
                ],
              ]),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final actionCount =
                  1 +
                  (w.onPickup != null ? 1 : 0) +
                  (w.onVideoCall != null ? 1 : 0);
              final actionSize = DrinButtons.adaptiveForWidth(
                constraints.maxWidth,
                count: actionCount,
                compact: w.compact,
              );
              final actionGap = DrinButtons.gapOf(actionSize);
              return Padding(
                padding: w.compact
                    ? const EdgeInsets.symmetric(horizontal: 10)
                    : const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                child: Flex(
                  direction: w.compact ? Axis.horizontal : Axis.vertical,
                  crossAxisAlignment: w.compact
                      ? CrossAxisAlignment.center
                      : CrossAxisAlignment.stretch,
                  children: [
                    // Riga: l'identità occupa lo spazio fino alle azioni; scheda:
                    // alta quanto serve, i pulsanti vanno in fondo (Spacer).
                    if (w.compact) Expanded(child: identity) else identity,
                    if (!w.compact) const Spacer(),
                    // Pulsanti su una riga a parte: pickup (se squilla), chiamata e video.
                    if (w.compact) SizedBox(width: actionGap),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (w.onPickup != null) ...[
                          FadeIn(
                            child: CallIconButton(
                              size: actionSize,
                              shrinkWrap: w.compact,
                              icon: Icons.phone_in_talk_rounded,
                              backgroundColor: c.squillo,
                              foregroundColor: c.onSquillo,
                              tooltip: tr('Rispondi per {n}', {'n': ext.number}),
                              onPressed: w.onPickup,
                            ),
                          ),
                          SizedBox(width: actionGap),
                        ],
                        CallIconButton(
                          size: actionSize,
                          shrinkWrap: w.compact,
                          tooltip: callable
                              ? tr('Chiama {n}', {'n': ext.number})
                              : tr('Nessun account SIP su questo PBX'),
                          onPressed: canDial && callable ? onCall : null,
                        ),
                        if (w.onVideoCall != null) ...[
                          SizedBox(width: actionGap),
                          CallIconButton(
                            size: actionSize,
                            shrinkWrap: w.compact,
                            icon: Icons.videocam_rounded,
                            tooltip: callable
                                ? tr('Videochiamata a {n}', {'n': ext.number})
                                : tr('Nessun account SIP su questo PBX'),
                            onPressed: canDial && callable
                                ? w.onVideoCall
                                : null,
                          ),
                        ],
                      ],
                    ),
                  ],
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

/// Una riga dell'albero reparti, già appiattita.
class _TreeRow {
  const _TreeRow({
    required this.key,
    required this.label,
    required this.depth,
    required this.count,
    required this.icon,
    required this.hasChildren,
  });
  final String key;
  final String label;
  final int depth;
  final int count;
  final IconData icon;
  final bool hasChildren;
}

class _GroupsPanel extends StatefulWidget {
  const _GroupsPanel({
    required this.phone,
    this.inSheet = false,
    this.onPick,
  });
  final PhoneController phone;
  final bool inSheet;
  final VoidCallback? onPick;

  @override
  State<_GroupsPanel> createState() => _GroupsPanelState();
}

class _GroupsPanelState extends State<_GroupsPanel> {
  /// Nodi chiusi (chiave come in PhoneController.selectedGroup).
  final _collapsed = <String>{};

  PhoneController get phone => widget.phone;

  List<_TreeRow> _rows() {
    final multi = phone.connections.length > 1;
    final rows = <_TreeRow>[];
    for (final conn in phone.connections) {
      final base = multi ? 1 : 0;
      if (multi) {
        rows.add(
          _TreeRow(
            key: conn.id,
            label: conn.label,
            depth: 0,
            count: conn.directory.length,
            icon: Icons.dns_outlined,
            hasChildren: conn.orgs.isNotEmpty,
          ),
        );
        if (_collapsed.contains(conn.id)) continue;
      }
      final byId = {for (final o in conn.orgs) o.id: o};
      final parents = {for (final o in conn.orgs) o.parentId};
      bool hidden(int parentId) {
        for (var p = parentId; p != 0; p = byId[p]?.parentId ?? 0) {
          if (_collapsed.contains('${conn.id}:$p')) return true;
        }
        return false;
      }

      for (final o in conn.orgs) {
        if (hidden(o.parentId)) continue;
        final hasChildren = parents.contains(o.id);
        rows.add(
          _TreeRow(
            key: '${conn.id}:${o.id}',
            label: o.name,
            depth: base + o.depth,
            count: o.extIds.length,
            icon: o.depth == 0
                ? Icons.apartment_outlined
                : hasChildren
                ? Icons.account_tree_outlined
                : Icons.groups_outlined,
            hasChildren: hasChildren,
          ),
        );
      }
    }
    return rows;
  }

  String _lastSync() {
    final times = [for (final c in phone.connections) c.lastSync].nonNulls;
    if (times.isEmpty) return tr('mai sincronizzato');
    final t = times.reduce((a, b) => a.isBefore(b) ? a : b);
    String two(int n) => n.toString().padLeft(2, '0');
    return tr('aggiornato alle {t}', {'t': '${two(t.hour)}:${two(t.minute)}'});
  }

  Widget _pill(DrinColors c, int n, bool selected) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
    decoration: BoxDecoration(
      color: selected ? c.accent.withValues(alpha: 0.18) : c.keyBtn,
      borderRadius: BorderRadius.circular(999),
    ),
    child: Text(
      '$n',
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w600,
        color: selected ? c.accent : (n == 0 ? c.muted : c.text),
      ),
    ),
  );

  Widget _row(DrinColors c, _TreeRow r) {
    final selected = phone.selectedGroup == r.key;
    final open = !_collapsed.contains(r.key);
    return Padding(
      key: ValueKey('tree_${r.key}'),
      padding: const EdgeInsets.only(bottom: 2),
      child: AnimatedContainer(
        duration: DrinMotion.of(context, DrinMotion.fast),
        curve: DrinMotion.curve,
        decoration: BoxDecoration(
          color: selected ? c.panel : Colors.transparent,
          borderRadius: BorderRadius.circular(DrinRadius.control),
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(DrinRadius.control),
            onTap: () {
              phone.selectGroup(r.key);
              widget.onPick?.call();
            },
            child: SizedBox(
              height: 36,
              child: Row(
                children: [
                  AnimatedContainer(
                    duration: DrinMotion.of(context, DrinMotion.fast),
                    curve: DrinMotion.curve,
                    width: 3,
                    height: selected ? 20 : 0,
                    decoration: BoxDecoration(
                      color: selected ? c.primary : Colors.transparent,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  for (var d = 0; d < r.depth; d++)
                    SizedBox(
                      width: 16,
                      child: Center(
                        child: Container(width: 1, height: 36, color: c.line),
                      ),
                    ),
                  SizedBox(
                    width: 24,
                    child: r.hasChildren
                        ? IconButton(
                            padding: EdgeInsets.zero,
                            iconSize: 18,
                            tooltip: open ? tr('Chiudi') : tr('Apri'),
                            onPressed: () => setState(
                              () => open
                                  ? _collapsed.add(r.key)
                                  : _collapsed.remove(r.key),
                            ),
                            icon: AnimatedRotation(
                              turns: open ? 0.25 : 0,
                              duration: DrinMotion.of(context, DrinMotion.fast),
                              curve: DrinMotion.curve,
                              child: Icon(Icons.chevron_right, color: c.muted),
                            ),
                          )
                        : null,
                  ),
                  Icon(r.icon, size: 18, color: selected ? c.primary : c.muted),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      r.label,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: selected ? c.primary : c.ink,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w400,
                      ),
                    ),
                  ),
                  _pill(c, r.count, selected),
                  const SizedBox(width: 8),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _favoritesRow(DrinColors c) {
    final on = phone.selectedGroup == PhoneController.favoritesGroup;
    return Material(
      color: on ? c.keyBtn : Colors.transparent,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () {
          phone.selectGroup(PhoneController.favoritesGroup);
          widget.onPick?.call();
        },
        child: SizedBox(
          height: 42,
          child: Row(
            children: [
              const SizedBox(width: 10),
              Icon(
                on ? Icons.star_rounded : Icons.star_border_rounded,
                size: 18,
                color: c.brand,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  tr('Preferiti'),
                  style: TextStyle(
                    color: on ? c.accent : c.text,
                    fontWeight: on ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ),
              _pill(c, phone.favorites.length, on),
              const SizedBox(width: 8),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.drin;
    final syncing = phone.connections.any((x) => x.syncing);
    final allSelected = phone.selectedGroup == null;
    return Container(
      width: widget.inSheet ? double.infinity : 260,
      margin: widget.inSheet ? EdgeInsets.zero : const EdgeInsets.fromLTRB(16, 16, 0, 16),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.surface,
        border: widget.inSheet ? null : Border.all(color: c.border),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            color: allSelected ? c.keyBtn : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () {
                phone.selectGroup(null);
                widget.onPick?.call();
              },
              child: SizedBox(
                height: 42,
                child: Row(
                  children: [
                    const SizedBox(width: 10),
                    Icon(
                      Icons.people_alt_outlined,
                      size: 18,
                      color: allSelected ? c.accent : c.muted,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        tr('Tutti gli interni'),
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: allSelected ? c.accent : c.text,
                          fontWeight: allSelected
                              ? FontWeight.w600
                              : FontWeight.w400,
                        ),
                      ),
                    ),
                    _pill(c, phone.allExtensions.length, allSelected),
                    const SizedBox(width: 8),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 2),
          _favoritesRow(c),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 14, 2, 6),
            child: Row(
              children: [
                Text(
                  tr('Reparti'),
                  style: DrinText.label.copyWith(color: c.muted),
                ),
                const Spacer(),
                Tooltip(
                  message: '${tr('Sincronizza ora')} · ${_lastSync()}',
                  child: IconButton(
                    iconSize: 18,
                    visualDensity: VisualDensity.compact,
                    onPressed: syncing ? null : () => phone.resync(),
                    icon: syncing
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Icon(Icons.sync_rounded, color: c.muted),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(children: [for (final r in _rows()) _row(c, r)]),
          ),
          Divider(color: c.border, height: 16),
          Row(
            children: [
              Icon(Icons.lock_outline, size: 14, color: c.muted),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  tr('Sola lettura dal PBX'),
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: c.muted),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Conferma di un link telefonico. Il fuoco parte su Annulla e Chiama si
/// attiva dopo un attimo, anche a ogni numero nuovo arrivato col dialogo
/// aperto: un Invio pensato per un'altra finestra, o un link cambiato
/// all'ultimo, non fanno partire la chiamata.
class _CallLinkDialog extends StatefulWidget {
  const _CallLinkDialog();

  static const armDelay = Duration(milliseconds: 1200);

  @override
  State<_CallLinkDialog> createState() => _CallLinkDialogState();
}

class _CallLinkDialogState extends State<_CallLinkDialog> {
  String? _number;
  Timer? _arm;

  @override
  void initState() {
    super.initState();
    pendingCallLink.addListener(_onNumber);
    _onNumber();
  }

  void _onNumber() {
    final n = pendingCallLink.value;
    if (n == null || n == _number) return;
    _arm?.cancel();
    _arm = Timer(_CallLinkDialog.armDelay, () {
      if (mounted) setState(() => _arm = null);
    });
    if (mounted) setState(() => _number = n);
  }

  @override
  void dispose() {
    _arm?.cancel();
    pendingCallLink.removeListener(_onNumber);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final n = _number ?? '';
    return AlertDialog(
      title: Text(tr('Chiamare {n}?', {'n': n})),
      content: Text(
        tr('Richiesta da un link aperto in un’altra applicazione.'),
      ),
      actions: [
        TextButton(
          autofocus: true,
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Annulla')),
        ),
        FilledButton.icon(
          onPressed: _arm != null ? null : () => Navigator.pop(context, n),
          icon: const Icon(Icons.call_rounded),
          label: Text(tr('Chiama')),
        ),
      ],
    );
  }
}

enum _HudPanel { none, dtmf, transfer }

class _MiniHudView extends StatefulWidget {
  const _MiniHudView({
    required this.phone,
    required this.dialCtl,
    required this.onExpand,
    required this.onCall,
    required this.onSetPresence,
    required this.onOpenPresencePrefs,
  });

  final PhoneController phone;
  final TextEditingController dialCtl;
  final VoidCallback onExpand;
  final ValueChanged<String> onCall;
  final ValueChanged<String> onSetPresence;
  final VoidCallback onOpenPresencePrefs;

  @override
  State<_MiniHudView> createState() => _MiniHudViewState();
}

class _MiniHudViewState extends State<_MiniHudView> {
  Timer? _tick;
  _HudPanel _panel = _HudPanel.none;
  int? _callId;

  PhoneController get p => widget.phone;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && p.call != null) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  String _duration() {
    final since = p.callConnectedAt;
    if (since == null) return '00:00';
    final d = DateTime.now().difference(since);
    String two(int n) => n.toString().padLeft(2, '0');
    return d.inHours > 0
        ? '${d.inHours}:${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)}'
        : '${two(d.inMinutes)}:${two(d.inSeconds % 60)}';
  }

  @override
  Widget build(BuildContext context) {
    final c = context.drin;
    final call = p.call;
    if (call == null || _callId != call.id) {
      _callId = call?.id;
      if (call == null) _panel = _HudPanel.none;
    }
    final favs = p.favoriteExtensions.take(6).toList();
    final dot = p.registration.status == RegistrationStatus.ok
        ? c.free
        : p.registration.status == RegistrationStatus.failed
        ? c.busy
        : c.muted;
    final presence = presenceOf(c, p.ownPresence);
    final who = call == null
        ? ''
        : (call.remoteName.isNotEmpty
              ? call.remoteName
              : p.nameFor(call.remoteNumber));
    return Scaffold(
      backgroundColor: c.ground,
      body: Padding(
        padding: const EdgeInsets.all(DrinSpace.s3),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
                ),
                const SizedBox(width: DrinSpace.s2),
                Text(
                  'DrinPhone HUD',
                  style: DrinText.label.copyWith(color: c.ink),
                ),
                if (presence != null) ...[
                  const SizedBox(width: DrinSpace.s2),
                  PopupMenuButton<String>(
                    tooltip: '${tr('Stato di presenza')} · ${presence.$3}',
                    position: PopupMenuPosition.under,
                    onSelected: (v) => v == 'more'
                        ? widget.onOpenPresencePrefs()
                        : widget.onSetPresence(v),
                    itemBuilder: (_) => [
                      for (final st in presenceStatuses)
                        if (presenceOf(c, st) case final pr?)
                          PopupMenuItem(
                            value: st,
                            height: 36,
                            enabled: p.ownDetail != null,
                            child: Row(
                              children: [
                                Icon(pr.$1, size: 16, color: pr.$2),
                                const SizedBox(width: DrinSpace.s2),
                                Expanded(child: Text(pr.$3)),
                                if (st == p.ownPresence)
                                  Icon(
                                    Icons.check_rounded,
                                    size: 16,
                                    color: c.primary,
                                  ),
                              ],
                            ),
                          ),
                      const PopupMenuDivider(),
                      PopupMenuItem(
                        value: 'more',
                        height: 36,
                        child: Text(tr('Impostazioni di presenza…')),
                      ),
                    ],
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: c.surface,
                        border: Border.all(color: c.line),
                        borderRadius: BorderRadius.circular(DrinRadius.pill),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(presence.$1, size: 14, color: presence.$2),
                          const SizedBox(width: 4),
                          Icon(
                            Icons.expand_more_rounded,
                            size: 13,
                            color: c.muted,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
                if (p.autoDndActive) ...[
                  const SizedBox(width: DrinSpace.s1),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: c.busy.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(DrinRadius.pill),
                    ),
                    child: Text(
                      'DND',
                      style: DrinText.detail.copyWith(color: c.busyText),
                    ),
                  ),
                ],
                const Spacer(),
                TextButton.icon(
                  onPressed: widget.onExpand,
                  icon: const Icon(Icons.open_in_full_rounded, size: 16),
                  label: Text(tr('Espandi')),
                ),
              ],
            ),
            const SizedBox(height: DrinSpace.s2),
            Expanded(
              child: call != null
                  ? Container(
                      padding: const EdgeInsets.all(DrinSpace.s3),
                      decoration: BoxDecoration(
                        color: c.surface,
                        border: Border.all(
                          color: call.phase == CallPhase.incoming
                              ? c.squilloLine
                              : c.line,
                        ),
                        borderRadius: BorderRadius.circular(DrinRadius.panel),
                      ),
                      child: Center(
                        child: SingleChildScrollView(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  who.isNotEmpty
                                      ? '$who · ${call.remoteNumber}'
                                      : call.remoteNumber,
                                  overflow: TextOverflow.ellipsis,
                                  style: DrinText.heading.copyWith(
                                    color: c.ink,
                                  ),
                                ),
                              ),
                              const SizedBox(width: DrinSpace.s2),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: c.panel,
                                  borderRadius: BorderRadius.circular(
                                    DrinRadius.pill,
                                  ),
                                ),
                                child: Text(
                                  call.phase == CallPhase.incoming
                                      ? tr('In arrivo')
                                      : call.phase == CallPhase.outgoing
                                      ? tr('Chiamata…')
                                      : call.phase == CallPhase.paused
                                      ? tr('In attesa')
                                      : _duration(),
                                  style: DrinText.number.copyWith(color: c.ink),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: DrinSpace.s2),
                          if (_panel == _HudPanel.dtmf &&
                              call.phase == CallPhase.active) ...[
                            Wrap(
                              spacing: 4,
                              runSpacing: 4,
                              children: [
                                for (final d in const [
                                  '1',
                                  '2',
                                  '3',
                                  '4',
                                  '5',
                                  '6',
                                  '7',
                                  '8',
                                  '9',
                                  '*',
                                  '0',
                                  '#',
                                ])
                                  SizedBox(
                                    width: 28,
                                    height: 26,
                                    child: OutlinedButton(
                                      style: OutlinedButton.styleFrom(
                                        padding: EdgeInsets.zero,
                                        backgroundColor: c.panel,
                                      ),
                                      onPressed: () => p.sendDtmf(d),
                                      child: Text(
                                        d,
                                        style: DrinText.number.copyWith(
                                          color: c.ink,
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: DrinSpace.s2),
                          ] else if (_panel == _HudPanel.transfer &&
                              call.phase == CallPhase.active &&
                              favs.isNotEmpty) ...[
                            SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                children: [
                                  for (final ext in favs)
                                    Padding(
                                      padding: const EdgeInsets.only(right: 6),
                                      child: ActionChip(
                                        label: Text(
                                          ext.name.isNotEmpty
                                              ? '${ext.name} (${ext.number})'
                                              : ext.number,
                                          style: DrinText.label.copyWith(
                                            color: c.ink,
                                          ),
                                        ),
                                        onPressed: () {
                                          p.transfer(ext.number);
                                          setState(
                                            () => _panel = _HudPanel.none,
                                          );
                                        },
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            const SizedBox(height: DrinSpace.s2),
                          ],
                          Wrap(
                            spacing: DrinSpace.s2,
                            runSpacing: DrinSpace.s1,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (call.phase == CallPhase.incoming) ...[
                                FilledButton.icon(
                                  style: FilledButton.styleFrom(
                                    backgroundColor: c.free,
                                    foregroundColor: c.onFree,
                                  ),
                                  onPressed: () => p.answer(call.id),
                                  icon: const Icon(
                                    Icons.call_rounded,
                                    size: 16,
                                  ),
                                  label: Text(tr('Rispondi')),
                                ),
                                OutlinedButton.icon(
                                  onPressed: () => p.hangup(call.id),
                                  icon: Icon(
                                    Icons.call_end_rounded,
                                    size: 16,
                                    color: c.busyText,
                                  ),
                                  label: Text(tr('Rifiuta')),
                                ),
                              ] else ...[
                                OutlinedButton(
                                  onPressed: p.toggleMute,
                                  child: Text(
                                    p.muted ? tr('Riattiva') : tr('Muto'),
                                  ),
                                ),
                                if (call.phase == CallPhase.active ||
                                    call.phase == CallPhase.paused)
                                  OutlinedButton(
                                    onPressed: p.toggleHold,
                                    child: Text(
                                      p.onHold ? tr('Riprendi') : tr('Attesa'),
                                    ),
                                  ),
                                if (call.phase == CallPhase.active) ...[
                                  IconButton.outlined(
                                    tooltip: tr('Tastiera'),
                                    style: DrinButtons.iconStyle(
                                      context,
                                      size: DrinButtonSize.sm,
                                      side: BorderSide(color: c.line),
                                      shrinkWrap: true,
                                    ),
                                    onPressed: () => setState(
                                      () => _panel = _panel == _HudPanel.dtmf
                                          ? _HudPanel.none
                                          : _HudPanel.dtmf,
                                    ),
                                    icon: Icon(
                                      Icons.dialpad_rounded,
                                      size: DrinButtons.iconOf(
                                        DrinButtonSize.sm,
                                      ),
                                      color: _panel == _HudPanel.dtmf
                                          ? c.primary
                                          : c.ink,
                                    ),
                                  ),
                                  if (favs.isNotEmpty)
                                    IconButton.outlined(
                                      tooltip: tr('Trasferisci'),
                                      style: DrinButtons.iconStyle(
                                        context,
                                        size: DrinButtonSize.sm,
                                        side: BorderSide(color: c.line),
                                        shrinkWrap: true,
                                      ),
                                      onPressed: () => setState(
                                        () => _panel =
                                            _panel == _HudPanel.transfer
                                            ? _HudPanel.none
                                            : _HudPanel.transfer,
                                      ),
                                      icon: Icon(
                                        Icons.phone_forwarded_rounded,
                                        size: DrinButtons.iconOf(
                                          DrinButtonSize.sm,
                                        ),
                                        color: _panel == _HudPanel.transfer
                                            ? c.primary
                                            : c.ink,
                                      ),
                                    ),
                                ],
                                FilledButton.icon(
                                  style: FilledButton.styleFrom(
                                    backgroundColor: c.busy,
                                    foregroundColor: c.onBusy,
                                  ),
                                  onPressed: () => p.hangup(call.id),
                                  icon: const Icon(
                                    Icons.call_end_rounded,
                                    size: 16,
                                  ),
                                  label: Text(tr('Termina')),
                                ),
                              ],
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: SizedBox(
                                height: 36,
                                child: TextField(
                                  controller: widget.dialCtl,
                                  decoration: InputDecoration(
                                    isDense: true,
                                    hintText: tr('Chiama numero…'),
                                  ),
                                  onSubmitted: (v) {
                                    final n = v.trim();
                                    if (n.isNotEmpty && p.canDial) {
                                      widget.dialCtl.clear();
                                      widget.onCall(n);
                                    }
                                  },
                                ),
                              ),
                            ),
                            const SizedBox(width: DrinSpace.s2),
                            IconButton.filled(
                              tooltip: tr('Chiama'),
                              style: DrinButtons.iconStyle(
                                context,
                                size: DrinButtonSize.md,
                                backgroundColor: c.primary,
                                foregroundColor: c.onPrimary,
                                shrinkWrap: true,
                              ),
                              onPressed: p.canDial
                                  ? () {
                                      final n = widget.dialCtl.text.trim();
                                      if (n.isNotEmpty) {
                                        widget.dialCtl.clear();
                                        widget.onCall(n);
                                      }
                                    }
                                  : null,
                              icon: Icon(
                                Icons.call_rounded,
                                size: DrinButtons.iconOf(DrinButtonSize.md),
                              ),
                            ),
                          ],
                        ),
                        if (favs.isNotEmpty) ...[
                          const SizedBox(height: DrinSpace.s2),
                          Expanded(
                            child: SingleChildScrollView(
                              child: Wrap(
                                spacing: DrinSpace.s2,
                                runSpacing: DrinSpace.s1,
                                children: [
                                  for (final ext in favs)
                                    Builder(
                                      builder: (_) {
                                        final blf = p.blfOf(ext);
                                        final canPickup =
                                            p.canPickupExtension(ext);
                                        return ActionChip(
                                          avatar: Container(
                                            width: 8,
                                            height: 8,
                                            decoration: BoxDecoration(
                                              color: switch (blf) {
                                                BlfStatus.idle => c.free,
                                                BlfStatus.ringing => c.squillo,
                                                BlfStatus.busy => c.busy,
                                                _ => c.muted,
                                              },
                                              shape: BoxShape.circle,
                                            ),
                                          ),
                                          label: Text(
                                            ext.name.isNotEmpty
                                                ? '${ext.name} (${ext.number})'
                                                : ext.number,
                                          ),
                                          tooltip: canPickup
                                              ? tr('Rispondi per {n}', {
                                                  'n': ext.number,
                                                })
                                              : null,
                                          onPressed: p.canDial
                                              ? () => canPickup
                                                    ? p.pickupExtension(ext)
                                                    : widget.onCall(ext.number)
                                              : null,
                                        );
                                      },
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Mini-scheda wrap-up dopo la chiusura della chiamata: tag esito rapidi,
/// nota e promemoria di richiamata 1-clic.
class _WrapUpCard extends StatefulWidget {
  const _WrapUpCard({required this.phone, this.inSheet = false});
  final PhoneController phone;

  /// Nel foglio del telefono: scheda completa, senza ombra.
  final bool inSheet;

  @override
  State<_WrapUpCard> createState() => _WrapUpCardState();
}

class _WrapUpCardState extends State<_WrapUpCard> {
  final _note = TextEditingController();
  DateTime? _forStart;
  String _forNumber = '';

  static const _tags = ['Richiamare', 'Supporto', 'Preventivo', 'Risolto'];

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(covariant _WrapUpCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    final w = widget.phone.lastEndedWrapUp;
    if (w != null && (_forStart != w.start || _forNumber != w.number)) {
      _forStart = w.start;
      _forNumber = w.number;
      _note.text = w.note;
    }
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  void _toggleTag(String tag) {
    widget.phone.pinWrapUp();
    final token = '[${tr(tag)}]';
    final cur = _note.text.trim();
    if (cur.contains(token)) return;
    _note.text = cur.isEmpty ? '$token ' : '$token $cur';
    _note.selection = TextSelection.collapsed(offset: _note.text.length);
  }

  Future<void> _remind(String number, String name, {Duration? delay, DateTime? dueAt}) async {
    widget.phone.pinWrapUp();
    await widget.phone.scheduleReminder(
      number: number,
      name: name,
      note: _note.text.trim(),
      delay: delay,
      dueAt: dueAt,
    );
    await widget.phone.saveWrapUpNote(_note.text);
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.phone;
    final w = p.lastEndedWrapUp;
    if (w == null) {
      // Salvata o chiusa: il foglio del telefono si chiude da solo.
      if (widget.inSheet) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) Navigator.maybePop(context);
        });
      }
      return const SizedBox.shrink();
    }
    final c = context.drin;
    final who = w.name.isNotEmpty && w.name != w.number
        ? '${w.name} · ${w.number}'
        : w.number;
    // Telefono: una striscia sottile sopra la barra in basso; la scheda
    // completa si apre in un foglio (non copre mezza pagina).
    if (isPhoneLayout(context) && !widget.inSheet) {
      return Material(
        color: c.surface,
        elevation: 6,
        shadowColor: Colors.black26,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(DrinRadius.panel),
          side: BorderSide(color: c.line),
        ),
        child: Padding(
          padding: const EdgeInsets.only(left: DrinSpace.s3),
          child: Row(
            children: [
              Icon(Icons.fact_check_outlined, size: 18, color: c.primary),
              const SizedBox(width: DrinSpace.s2),
              Expanded(
                child: Text(
                  who,
                  overflow: TextOverflow.ellipsis,
                  style: DrinText.heading.copyWith(color: c.ink),
                ),
              ),
              TextButton(
                onPressed: () {
                  p.pinWrapUp();
                  showModalBottomSheet<void>(
                    context: context,
                    isScrollControlled: true,
                    useSafeArea: true,
                    showDragHandle: true,
                    backgroundColor: c.surface,
                    builder: (ctx) => Padding(
                      padding: EdgeInsets.only(
                        bottom: MediaQuery.viewInsetsOf(ctx).bottom,
                      ),
                      child: ListenableBuilder(
                        listenable: p,
                        builder: (_, _) =>
                            _WrapUpCard(phone: p, inSheet: true),
                      ),
                    ),
                  );
                },
                child: Text(tr('Aggiungi nota')),
              ),
              IconButton(
                tooltip: tr('Chiudi'),
                onPressed: p.dismissWrapUp,
                icon: Icon(Icons.close_rounded, size: 18, color: c.muted),
              ),
            ],
          ),
        ),
      );
    }
    Widget group(List<Widget> children) => Wrap(
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: children,
    );
    return Material(
      color: c.surface,
      elevation: widget.inSheet ? 0 : 10,
      shadowColor: Colors.black38,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DrinRadius.panel),
        side: widget.inSheet ? BorderSide.none : BorderSide(color: c.line),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: widget.inSheet ? double.infinity : 380,
        ),
        child: Padding(
          padding: const EdgeInsets.all(DrinSpace.s3),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.fact_check_outlined, size: 18, color: c.primary),
                  const SizedBox(width: DrinSpace.s2),
                  Expanded(
                    child: Text(
                      who,
                      overflow: TextOverflow.ellipsis,
                      style: DrinText.heading.copyWith(color: c.ink),
                    ),
                  ),
                  IconButton(
                    tooltip: p.wrapUpPinned
                        ? tr('Scheda fissata')
                        : tr('Tieni aperto'),
                    onPressed: p.pinWrapUp,
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      p.wrapUpPinned
                          ? Icons.push_pin_rounded
                          : Icons.push_pin_outlined,
                      size: 16,
                      color: p.wrapUpPinned ? c.primary : c.muted,
                    ),
                  ),
                  IconButton(
                    tooltip: tr('Chiudi'),
                    onPressed: p.dismissWrapUp,
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.close_rounded, size: 16, color: c.muted),
                  ),
                ],
              ),
              const SizedBox(height: DrinSpace.s2),
              group([
                  for (final tag in _tags)
                    ActionChip(
                      label: Text(
                        tr(tag),
                        style: DrinText.label.copyWith(color: c.ink),
                      ),
                      onPressed: () => _toggleTag(tag),
                    ),
              ]),
              const SizedBox(height: DrinSpace.s2),
              TextField(
                controller: _note,
                onChanged: (_) => p.pinWrapUp(),
                maxLines: 2,
                decoration: InputDecoration(
                  isDense: true,
                  hintText: tr('Nota rapida post-chiamata…'),
                ),
                onSubmitted: (_) => p.saveWrapUpNote(_note.text),
              ),
              const SizedBox(height: DrinSpace.s2),
              group([
                  OutlinedButton(
                    onPressed: () => _remind(
                      w.number,
                      w.name,
                      delay: const Duration(minutes: 15),
                    ),
                    child: Text(tr('15 min')),
                  ),
                  OutlinedButton(
                    onPressed: () => _remind(
                      w.number,
                      w.name,
                      delay: const Duration(hours: 1),
                    ),
                    child: Text(tr('1 ora')),
                  ),
                  OutlinedButton(
                    onPressed: () => _remind(
                      w.number,
                      w.name,
                      dueAt: RecallReminder.nextMorning(DateTime.now()),
                    ),
                    child: Text(tr('Domani 09:00')),
                  ),
                  FilledButton(
                    onPressed: () => p.saveWrapUpNote(_note.text),
                    child: Text(tr('Salva')),
                  ),
              ]),
            ],
          ),
        ),
      ),
    );
  }
}
