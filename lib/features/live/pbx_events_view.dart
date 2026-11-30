import 'package:flutter/material.dart';

import '../../app/l10n.dart';
import '../../app/phone_controller.dart';
import '../../app/theme.dart';
import '../../core/pbx/pbx_connection.dart';
import '../shell/widgets.dart';

/// Sezione dedicata agli eventi in tempo reale del PBX (voce separata nella
/// barra laterale): mostra i log sessione dei topic WebSocket Yeastar solo
/// quando l'utente sceglie di consultarli.
class PbxEventsView extends StatefulWidget {
  const PbxEventsView({
    super.key,
    required this.phone,
    required this.onOpenPreferences,
    this.onSelectExtension,
  });

  final PhoneController phone;
  final VoidCallback onOpenPreferences;
  final ValueChanged<String>? onSelectExtension;

  @override
  State<PbxEventsView> createState() => _PbxEventsViewState();
}

class _PbxEventsViewState extends State<PbxEventsView> {
  String? _connId;

  PhoneController get p => widget.phone;

  PbxConnection? get _conn =>
      p.connections.where((c) => c.id == _connId).firstOrNull ??
      p.primaryConnection ??
      p.connections.firstOrNull;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: p,
      builder: (context, _) => _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    final c = context.drin;
    final conn = _conn;
    if (conn == null) {
      return Center(
        child: Text(
          tr('Collega un PBX in Preferenze > Integrazione PBX.'),
          style: DrinText.body.copyWith(color: c.muted),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.all(DrinSpace.s4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(c, conn),
          if (!conn.eventsConnected) _eventsBanner(c, conn),
          const SizedBox(height: DrinSpace.s3),
          Expanded(
            child: _LiveEventsPanel(
              conn: conn,
              onClear: conn.clearLiveEvents,
              onSelectExtension: widget.onSelectExtension ?? (_) {},
            ),
          ),
        ],
      ),
    );
  }

  Widget _header(DrinColors c, PbxConnection conn) => Row(
    children: [
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                tr('Eventi PBX'),
                style: DrinText.title.copyWith(color: c.ink),
              ),
              const SizedBox(width: DrinSpace.s3),
              CountBadge(conn.liveEvents.length),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            tr('Cronaca eventi in tempo reale del PBX'),
            style: DrinText.detail.copyWith(color: c.muted),
          ),
        ],
      ),
      const Spacer(),
      Tooltip(
        message: conn.eventsStatus,
        child: Icon(
          Icons.bolt_rounded,
          color: conn.eventsConnected ? c.ok : c.muted,
        ),
      ),
      const SizedBox(width: DrinSpace.s2),
      if (p.connections.length > 1)
        DropdownButton<String>(
          value: conn.id,
          underline: const SizedBox.shrink(),
          items: [
            for (final x in p.connections)
              DropdownMenuItem(value: x.id, child: Text(x.label)),
          ],
          onChanged: (v) => setState(() => _connId = v),
        )
      else
        Text(conn.label, style: DrinText.detail.copyWith(color: c.muted)),
    ],
  );

  Widget _eventsBanner(DrinColors c, PbxConnection conn) => Container(
    margin: const EdgeInsets.only(top: DrinSpace.s3),
    padding: const EdgeInsets.symmetric(
      horizontal: DrinSpace.s4,
      vertical: DrinSpace.s2,
    ),
    decoration: BoxDecoration(
      border: Border.all(color: c.line),
      borderRadius: BorderRadius.circular(DrinRadius.row),
    ),
    child: Row(
      children: [
        Icon(Icons.info_outline_rounded, size: 18, color: c.primary),
        const SizedBox(width: DrinSpace.s3),
        Expanded(
          child: Text(
            conn.realtime
                ? conn.eventsStatus
                : tr(
                    'Le chiamate in corso arrivano dagli eventi in tempo reale '
                    'del PBX: attivali per questa connessione.',
                  ),
            style: DrinText.body.copyWith(color: c.ink),
          ),
        ),
        if (!conn.realtime)
          TextButton(
            onPressed: widget.onOpenPreferences,
            child: Text(tr('Integrazione PBX')),
          ),
      ],
    ),
  );
}

/// Cronaca in tempo reale degli eventi ricevuti dal PBX (WebSocket 30007–30039).
class _LiveEventsPanel extends StatefulWidget {
  const _LiveEventsPanel({
    required this.conn,
    required this.onClear,
    required this.onSelectExtension,
  });

  final PbxConnection conn;
  final VoidCallback onClear;
  final ValueChanged<String> onSelectExtension;

  @override
  State<_LiveEventsPanel> createState() => _LiveEventsPanelState();
}

class _LiveEventsPanelState extends State<_LiveEventsPanel> {
  String _filter = 'all'; // all | call | alert | queue | presence

  static String _hhmmss(DateTime dt) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}';
  }

  @override
  Widget build(BuildContext context) {
    final c = context.drin;
    final all = widget.conn.liveEvents;
    final list = [
      for (final ev in all)
        if (_filter == 'all' ||
            (_filter == 'call' &&
                (ev.category == LiveEventCategory.call ||
                    ev.category == LiveEventCategory.routing)) ||
            (_filter == 'alert' && ev.severity != LiveEventSeverity.info) ||
            (_filter == 'queue' && ev.category == LiveEventCategory.queue) ||
            (_filter == 'presence' &&
                (ev.category == LiveEventCategory.presence ||
                    ev.category == LiveEventCategory.system)))
          ev,
    ];

    Widget chip(String key, String label) {
      final sel = _filter == key;
      return InkWell(
        borderRadius: BorderRadius.circular(DrinRadius.pill),
        onTap: () => setState(() => _filter = key),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: sel ? c.primary.withValues(alpha: 0.14) : c.panel,
            borderRadius: BorderRadius.circular(DrinRadius.pill),
            border: Border.all(color: sel ? c.primary : c.line),
          ),
          child: Text(
            label,
            style: DrinText.label.copyWith(color: sel ? c.primary : c.ink),
          ),
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(DrinRadius.panel),
        border: Border.all(color: c.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              DrinSpace.s3,
              DrinSpace.s2,
              DrinSpace.s2,
              DrinSpace.s2,
            ),
            child: Row(
              children: [
                Icon(Icons.timeline_rounded, size: 16, color: c.primary),
                const SizedBox(width: DrinSpace.s2),
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        chip('all', tr('Tutti')),
                        const SizedBox(width: 6),
                        chip('call', tr('Chiamate')),
                        const SizedBox(width: 6),
                        chip(
                          'alert',
                          widget.conn.liveAlertCount > 0
                              ? '${tr('Avvisi')} (${widget.conn.liveAlertCount})'
                              : tr('Avvisi'),
                        ),
                        const SizedBox(width: 6),
                        chip('queue', tr('Code')),
                        const SizedBox(width: 6),
                        chip('presence', tr('Stati e sistema')),
                      ],
                    ),
                  ),
                ),
                if (all.isNotEmpty)
                  IconButton(
                    tooltip: tr('Svuota cronaca'),
                    style: DrinButtons.iconStyle(
                      context,
                      size: DrinButtonSize.sm,
                      shrinkWrap: true,
                    ),
                    onPressed: widget.onClear,
                    icon: Icon(
                      Icons.delete_sweep_outlined,
                      size: DrinButtons.iconOf(DrinButtonSize.sm),
                      color: c.muted,
                    ),
                  ),
              ],
            ),
          ),
          Divider(color: c.line, height: 1),
          Expanded(
            child: list.isEmpty
                ? Center(
                    child: Text(
                      tr('Nessun evento ricevuto finora in questa sessione.'),
                      style: DrinText.detail.copyWith(color: c.muted),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.symmetric(vertical: DrinSpace.s1),
                    itemCount: list.length,
                    separatorBuilder: (_, _) =>
                        Divider(color: c.line, height: 1),
                    itemBuilder: (_, i) {
                      final ev = list[i];
                      final color = switch (ev.severity) {
                        LiveEventSeverity.error => c.busy,
                        LiveEventSeverity.warning => c.squilloLine,
                        LiveEventSeverity.info => switch (ev.category) {
                          LiveEventCategory.call => c.free,
                          LiveEventCategory.routing => c.primary,
                          LiveEventCategory.queue => c.brand,
                          LiveEventCategory.presence => c.away,
                          LiveEventCategory.system => c.muted,
                        },
                      };
                      final ext = ev.extensions.firstOrNull;
                      return InkWell(
                        onTap: ext != null && ext.isNotEmpty
                            ? () => widget.onSelectExtension(ext)
                            : null,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: DrinSpace.s3,
                            vertical: 6,
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 8,
                                height: 8,
                                decoration: BoxDecoration(
                                  color: color,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: DrinSpace.s2),
                              Text(
                                _hhmmss(ev.at),
                                style: DrinText.number.copyWith(
                                  fontSize: 12,
                                  color: c.muted,
                                ),
                              ),
                              const SizedBox(width: DrinSpace.s2),
                              Expanded(
                                child: Text.rich(
                                  TextSpan(
                                    text: ev.summary,
                                    style: DrinText.body.copyWith(
                                      fontSize: 13,
                                      color: c.ink,
                                    ),
                                    children: [
                                      if (ev.detail.isNotEmpty)
                                        TextSpan(
                                          text: ' · ${ev.detail}',
                                          style: DrinText.detail.copyWith(
                                            color: c.muted,
                                          ),
                                        ),
                                    ],
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              const SizedBox(width: DrinSpace.s2),
                              Text(
                                '#${ev.topic}',
                                style: DrinText.number.copyWith(
                                  fontSize: 11,
                                  color: c.muted,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
