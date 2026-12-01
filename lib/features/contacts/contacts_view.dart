import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../../app/l10n.dart';
import '../../app/phone_controller.dart';
import '../../app/theme.dart';
import '../../core/contacts/personal_contacts.dart';
import '../../core/pbx/pbx_connection.dart' show PbxConnection;
import '../../core/pbx/yeastar_api.dart' show PbxContact;
import '../shell/widgets.dart';

/// Rubrica: contatti personali del profilo (modificabili, importabili da CSV
/// o vCard) e rubrica aziendale dei PBX (sola lettura), filtrabile e a pagine.
class ContactsView extends StatefulWidget {
  const ContactsView({super.key, required this.phone, required this.onCall});
  final PhoneController phone;
  final ValueChanged<String> onCall;

  @override
  State<ContactsView> createState() => _ContactsViewState();
}

class _ContactsViewState extends State<ContactsView> {
  final _filter = TextEditingController();

  /// Rubrica (phonebook) selezionata; null = tutte.
  String? _book;

  /// Lista continua (niente pagine): righe da 58 + divisore da 1.
  final _scroll = ScrollController();
  static const _rowExtent = 59.0;

  @override
  void dispose() {
    _filter.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// Filtro o rubrica cambiati: si riparte dall'inizio.
  void _top() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  Widget _bookPill(DrinColors c, String? value, String label) {
    final active = _book == value;
    return Padding(
      padding: const EdgeInsets.only(right: DrinSpace.s1),
      child: ChoiceChip(
        label: Text(label, style: DrinText.label.copyWith(color: active ? c.primary : c.ink)),
        selected: active,
        showCheckmark: false,
        shape: const StadiumBorder(),
        onSelected: (_) => setState(() {
          _book = value;
          _top();
        }),
      ),
    );
  }

  /// Lettera dell'indice per un nome: A–Z, altrimenti "#".
  static String _letter(String name) {
    final t = name.trim().toUpperCase();
    if (t.isEmpty) return '#';
    final ch = t[0];
    return RegExp('[A-Z]').hasMatch(ch) ? ch : '#';
  }

  static IconData _iconFor(String label) => label.startsWith(tr('Cellulare'))
      ? Icons.smartphone_rounded
      : label.startsWith(tr('Casa'))
      ? Icons.home_outlined
      : label.startsWith(tr('Ufficio'))
      ? Icons.business_rounded
      : Icons.call_rounded;

  Future<void> _edit(BuildContext context, [PersonalContact? contact]) =>
      showDialog<void>(
        context: context,
        builder: (_) => _ContactDialog(phone: widget.phone, contact: contact),
      );

  Future<void> _delete(BuildContext context, PersonalContact contact) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Eliminare {n}?', {'n': contact.name})),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Annulla')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Elimina')),
          ),
        ],
      ),
    );
    if (ok == true) await widget.phone.deletePersonal(contact.id);
  }

  /// Importazione: scelta del file, anteprima con i doppioni, conferma.
  Future<void> _import(BuildContext context) async {
    final file = await openFile(
      acceptedTypeGroups: [
        XTypeGroup(label: tr('Contatti'), extensions: const ['csv', 'vcf']),
      ],
    );
    if (file == null || !context.mounted) return;
    List<PersonalContact> found;
    try {
      found = ContactImport.parse(file.name, await file.readAsString());
    } on FormatException {
      found = const [];
    }
    if (!context.mounted) return;
    final dup = found.where(widget.phone.isPersonalDuplicate).length;
    final choice = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Importa contatti')),
        content: Text(
          found.isEmpty
              ? tr('Nessun contatto con numero di telefono in {f}.', {
                  'f': file.name,
                })
              : tr(
                  '{n} contatti in {f}, di cui {d} già presenti (stesso numero).',
                  {'n': found.length, 'f': file.name, 'd': dup},
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('Annulla')),
          ),
          if (found.isNotEmpty && dup > 0)
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('Importa tutti')),
            ),
          if (found.length > dup)
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(dup > 0 ? tr('Importa i nuovi') : tr('Importa')),
            ),
        ],
      ),
    );
    if (choice == null) return;
    final n = await widget.phone.importPersonal(found, skipDuplicates: choice);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(tr('{n} contatti importati', {'n': n}))),
    );
    setState(() {
      _book = PhoneController.personalBook;
      _top();
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.drin;
    final p = widget.phone;
    final all = p.contactsMatching(_filter.text);
    final books = {
      for (final x in all)
        if (x.$3 == null) ...x.$2.phonebooks,
    }.toList()..sort();
    final hasPersonal = p.personal.isNotEmpty;
    final list = [
      for (final x in all)
        if (_book == null || x.$2.phonebooks.contains(_book)) x,
    ];
    // Per azienda (scelta salvata): ordinati per azienda e nome, con
    // un'intestazione per azienda; senza azienda in fondo.
    final byCompany = p.viewFlag('contacts.byCompany');
    final List<Object> slice;
    if (byCompany) {
      final sorted = [...list]
        ..sort((a, b) {
          final ca = a.$2.company.trim().toLowerCase();
          final cb = b.$2.company.trim().toLowerCase();
          if (ca.isEmpty != cb.isEmpty) return ca.isEmpty ? 1 : -1;
          final r = ca.compareTo(cb);
          return r != 0
              ? r
              : a.$2.name.toLowerCase().compareTo(b.$2.name.toLowerCase());
        });
      slice = [];
      String? last;
      for (final x in sorted) {
        final co = x.$2.company.trim();
        if (co.toLowerCase() != last) {
          last = co.toLowerCase();
          final n = sorted
              .where((y) => y.$2.company.trim().toLowerCase() == last)
              .length;
          slice.add((co.isEmpty ? tr('Senza azienda') : co, n));
        }
        slice.add(x);
      }
    } else {
      slice = list;
    }
    // Prima riga di ogni lettera (del nome, o dell'azienda se raggruppati),
    // per l'indice A–Z a destra.
    final firstOf = <String, int>{};
    for (var i = 0; i < slice.length; i++) {
      final e = slice[i];
      if (byCompany) {
        if (e is (String, int)) firstOf.putIfAbsent(_letter(e.$1), () => i);
      } else {
        firstOf.putIfAbsent(
          _letter(
            (e as (PbxConnection?, PbxContact, PersonalContact?)).$2.name,
          ),
          () => i,
        );
      }
    }
    final multi = p.connections.length > 1;

    final narrow = MediaQuery.sizeOf(context).width < 640;
    final filterField = TextField(
      controller: _filter,
      onChanged: (_) => setState(_top),
      decoration: InputDecoration(
        prefixIcon: const Icon(Icons.filter_list_rounded, size: 18),
        hintText: tr('Filtra per nome, azienda o numero'),
        hintStyle: DrinText.detail.copyWith(color: c.muted),
      ),
    );
    final bookPills = books.length + (hasPersonal ? 1 : 0) > 1
        ? SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _bookPill(c, null, tr('Tutte le rubriche')),
                if (hasPersonal)
                  _bookPill(
                    c,
                    PhoneController.personalBook,
                    tr('Contatti personali'),
                  ),
                for (final b in books) _bookPill(c, b, b),
              ],
            ),
          )
        : null;
    final actions = <Widget>[
      IconButton(
        tooltip: byCompany
            ? tr('Elenco alfabetico')
            : tr('Raggruppa per azienda'),
        isSelected: byCompany,
        onPressed: () => p.setViewFlag('contacts.byCompany', !byCompany),
        icon: Icon(Icons.domain_rounded, color: c.muted),
        selectedIcon: Icon(Icons.domain_rounded, color: c.primary),
      ),
      IconButton(
        tooltip: tr('Importa contatti (CSV, vCard)'),
        onPressed: () => _import(context),
        icon: Icon(Icons.upload_file_rounded, color: c.muted),
      ),
      IconButton.filledTonal(
        tooltip: tr('Nuovo contatto'),
        style: DrinButtons.iconStyle(
          context,
          size: DrinButtonSize.md,
          backgroundColor: c.keyBtn,
          foregroundColor: c.accent,
        ),
        onPressed: () => _edit(context),
        icon: Icon(
          Icons.person_add_alt_1_rounded,
          size: DrinButtons.iconOf(DrinButtonSize.md),
        ),
      ),
    ];

    final phoneLayout = isPhoneLayout(context);
    final body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Telefono: il titolo è nella barra in alto (DESIGN.md §7).
          if (phoneLayout) ...[
            Row(children: [Expanded(child: filterField), ...actions]),
            if (bookPills != null) ...[
              const SizedBox(height: 8),
              bookPills,
            ],
          ] else if (narrow) ...[
            Row(
              children: [
                Flexible(
                  child: Text(
                    tr('Rubrica'),
                    overflow: TextOverflow.ellipsis,
                    style: DrinText.title.copyWith(color: c.ink),
                  ),
                ),
                const SizedBox(width: 8),
                CountBadge(list.length),
                const Spacer(),
                ...actions,
              ],
            ),
            const SizedBox(height: 10),
            filterField,
            if (bookPills != null) ...[
              const SizedBox(height: 8),
              bookPills,
            ],
          ] else
            Row(
              children: [
                Text(
                  tr('Rubrica'),
                  style: DrinText.title.copyWith(color: c.ink),
                ),
                const SizedBox(width: 12),
                CountBadge(list.length),
                // Personali e rubriche del PBX a pillola (DESIGN.md §6).
                if (bookPills != null) ...[
                  const SizedBox(width: DrinSpace.s3),
                  Expanded(child: bookPills),
                ] else
                  const Spacer(),
                const SizedBox(width: DrinSpace.s2),
                SizedBox(width: 280, child: filterField),
                const SizedBox(width: 8),
                ...actions,
              ],
            ),
          const SizedBox(height: 10),
          Expanded(
            child: list.isEmpty
                ? Center(
                    child: Text(
                      _filter.text.isEmpty && all.isEmpty
                          ? tr(
                              'Nessun contatto. Aggiungine uno con + o importali da CSV o vCard.',
                            )
                          : tr('Nessun contatto.'),
                      style: TextStyle(color: c.muted),
                    ),
                  )
                : Row(
                    children: [
                      Expanded(
                        child: ListView.builder(
                          controller: _scroll,
                          itemExtent: _rowExtent,
                          itemCount: slice.length,
                          itemBuilder: (_, i) {
                            final e = slice[i];
                            if (e is (String, int)) {
                              return _CompanyHeader(name: e.$1, count: e.$2);
                            }
                            final (conn, x, own) =
                                e
                                    as (
                                      PbxConnection?,
                                      PbxContact,
                                      PersonalContact?,
                                    );
                            final sub = [
                              if (x.company.isNotEmpty) x.company,
                              if (x.jobTitle.isNotEmpty) x.jobTitle,
                              if (own != null &&
                                  x.company.isEmpty &&
                                  x.email.isNotEmpty)
                                x.email,
                              if (multi && conn != null) conn.label,
                            ].join(' · ');
                            return DecoratedBox(
                              decoration: BoxDecoration(
                                border: Border(
                                  bottom: BorderSide(color: c.border),
                                ),
                              ),
                              child: Row(
                                children: [
                                  StatusAvatar(name: x.name, size: 34),
                                  if (own != null)
                                    Padding(
                                      padding: const EdgeInsets.only(left: 6),
                                      child: Tooltip(
                                        message: tr('Contatto personale'),
                                        child: Icon(
                                          Icons.person_outline_rounded,
                                          size: 14,
                                          color: c.accent,
                                        ),
                                      ),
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
                                          x.name,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontWeight: FontWeight.w600,
                                            color: c.text,
                                          ),
                                        ),
                                        if (sub.isNotEmpty)
                                          Text(
                                            sub,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 12,
                                              color: c.muted,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                  for (final (label, number) in x.numbers)
                                    Padding(
                                      padding: const EdgeInsets.only(left: 6),
                                      child: Tooltip(
                                        message: '${tr(label)} · $number',
                                        child: GestureDetector(
                                          onSecondaryTapDown: (d) =>
                                              showActionsMenu(
                                                context,
                                                d.globalPosition,
                                                [
                                                  (
                                                    Icons.call_rounded,
                                                    tr('Chiama'),
                                                    p.canDial
                                                        ? () => widget.onCall(
                                                            number,
                                                          )
                                                        : null,
                                                  ),
                                                  copyAction(context, number),
                                                ],
                                              ),
                                          child: OutlinedButton.icon(
                                            style: OutlinedButton.styleFrom(
                                              visualDensity:
                                                  VisualDensity.compact,
                                              side: BorderSide(color: c.border),
                                            ),
                                            onPressed: p.canDial
                                                ? () => widget.onCall(number)
                                                : null,
                                            icon: Icon(
                                              _iconFor(tr(label)),
                                              size: 16,
                                              color: c.accent,
                                            ),
                                            label: Text(
                                              number,
                                              style: mono(c.text, size: 12),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  if (own != null)
                                    PopupMenuButton<String>(
                                      tooltip: '',
                                      icon: Icon(
                                        Icons.more_vert,
                                        color: c.muted,
                                      ),
                                      onSelected: (v) => v == 'edit'
                                          ? _edit(context, own)
                                          : _delete(context, own),
                                      itemBuilder: (_) => [
                                        PopupMenuItem(
                                          value: 'edit',
                                          child: Text(tr('Modifica')),
                                        ),
                                        PopupMenuItem(
                                          value: 'delete',
                                          child: Text(tr('Elimina')),
                                        ),
                                      ],
                                    )
                                  else
                                    // Sola lettura: detto una volta sotto la lista,
                                    // qui solo lo spazio del menu per allineare.
                                    const SizedBox(width: 48),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                      // Indice A–Z: salta alla prima riga della lettera.
                      if (firstOf.length > 1)
                        _AlphaIndex(
                          letters: firstOf.keys.toList(),
                          onLetter: (l) => _scroll.animateTo(
                            firstOf[l]! * _rowExtent,
                            duration: DrinMotion.of(context, DrinMotion.base),
                            curve: DrinMotion.curve,
                          ),
                        ),
                    ],
                  ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              if (list.any((e) => e.$3 == null)) ...[
                Icon(Icons.lock_outline, size: 14, color: c.muted),
                const SizedBox(width: DrinSpace.s1),
                Text(
                  tr('Sola lettura dal PBX'),
                  style: DrinText.detail.copyWith(color: c.muted),
                ),
                const SizedBox(width: DrinSpace.s4),
              ],
              const Spacer(),
              Text(
                tr('{n} contatti', {'n': list.length}),
                style: DrinText.detail.copyWith(color: c.muted),
              ),
            ],
          ),
        ],
      );
    if (phoneLayout) return SectionFrame(child: body);
    return Container(
      margin: EdgeInsets.all(narrow ? 10 : 16),
      padding: EdgeInsets.all(narrow ? 12 : 16),
      decoration: BoxDecoration(
        color: c.surface,
        border: Border.all(color: c.line),
        borderRadius: BorderRadius.circular(DrinRadius.panel),
      ),
      child: body,
    );
  }
}

/// Nuovo contatto personale o modifica: nome, azienda, email, numeri.
class _ContactDialog extends StatefulWidget {
  const _ContactDialog({required this.phone, this.contact});
  final PhoneController phone;
  final PersonalContact? contact;

  @override
  State<_ContactDialog> createState() => _ContactDialogState();
}

class _ContactDialogState extends State<_ContactDialog> {
  late final _name = TextEditingController(text: widget.contact?.name);
  late final _company = TextEditingController(text: widget.contact?.company);
  late final _email = TextEditingController(text: widget.contact?.email);
  late final _numbers = [
    for (final (l, n) in widget.contact?.numbers ?? const [('Cellulare', '')])
      (l, TextEditingController(text: n)),
  ];

  @override
  void dispose() {
    for (final t in [_name, _company, _email, for (final n in _numbers) n.$2]) {
      t.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final numbers = [
      for (final (l, t) in _numbers)
        if (t.text.trim().isNotEmpty) (l, t.text.trim()),
    ];
    final name = _name.text.trim();
    if (name.isEmpty || numbers.isEmpty) return;
    await widget.phone.savePersonal(
      PersonalContact(
        id: widget.contact?.id ?? PersonalContact.newId(),
        name: name,
        company: _company.text.trim(),
        email: _email.text.trim(),
        numbers: numbers,
      ),
    );
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.drin;
    return AlertDialog(
      title: Text(
        widget.contact == null ? tr('Nuovo contatto') : tr('Modifica contatto'),
      ),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _name,
                autofocus: true,
                decoration: InputDecoration(labelText: tr('Nome')),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _company,
                decoration: InputDecoration(labelText: tr('Azienda')),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _email,
                decoration: InputDecoration(labelText: tr('Email')),
              ),
              const SizedBox(height: 14),
              for (var i = 0; i < _numbers.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      DropdownButton<String>(
                        value: _numbers[i].$1,
                        underline: const SizedBox.shrink(),
                        items: [
                          for (final l in PersonalContact.labels)
                            DropdownMenuItem(value: l, child: Text(tr(l))),
                        ],
                        onChanged: (v) => setState(
                          () => _numbers[i] = (v ?? 'Altro', _numbers[i].$2),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: _numbers[i].$2,
                          style: mono(c.text),
                          decoration: InputDecoration(hintText: tr('Numero')),
                        ),
                      ),
                      IconButton(
                        tooltip: tr('Rimuovi'),
                        onPressed: _numbers.length < 2
                            ? null
                            : () => setState(() {
                                _numbers.removeAt(i).$2.dispose();
                              }),
                        icon: const Icon(Icons.remove_circle_outline),
                      ),
                    ],
                  ),
                ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => setState(
                    () => _numbers.add(('Ufficio', TextEditingController())),
                  ),
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: Text(tr('Aggiungi numero')),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Annulla')),
        ),
        FilledButton(onPressed: _save, child: Text(tr('Salva'))),
      ],
    );
  }
}

/// Colonna di lettere a destra della rubrica; si rimpicciolisce se la
/// finestra è bassa.
class _AlphaIndex extends StatelessWidget {
  const _AlphaIndex({required this.letters, required this.onLetter});
  final List<String> letters;
  final ValueChanged<String> onLetter;

  @override
  Widget build(BuildContext context) {
    final c = context.drin;
    return Padding(
      padding: const EdgeInsets.only(left: DrinSpace.s2),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.topCenter,
        child: Column(
          children: [
            for (final l in letters)
              InkWell(
                borderRadius: BorderRadius.circular(DrinRadius.control),
                onTap: () => onLetter(l),
                child: SizedBox(
                  width: 24,
                  height: 20,
                  child: Center(
                    child: Text(
                      l,
                      style: DrinText.label.copyWith(color: c.primary),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Intestazione di un'azienda nella rubrica raggruppata (alta come una riga,
/// così l'indice A–Z resta preciso).
class _CompanyHeader extends StatelessWidget {
  const _CompanyHeader({required this.name, required this.count});
  final String name;
  final int count;

  @override
  Widget build(BuildContext context) {
    final c = context.drin;
    return Container(
      alignment: Alignment.bottomLeft,
      padding: const EdgeInsets.only(bottom: DrinSpace.s2),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.line)),
      ),
      child: Row(
        children: [
          Icon(Icons.domain_rounded, size: 16, color: c.primary),
          const SizedBox(width: DrinSpace.s2),
          Flexible(
            child: Text(
              name,
              overflow: TextOverflow.ellipsis,
              style: DrinText.heading.copyWith(color: c.ink),
            ),
          ),
          const SizedBox(width: DrinSpace.s2),
          CountBadge(count),
        ],
      ),
    );
  }
}
