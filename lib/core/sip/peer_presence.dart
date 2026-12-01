import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Tipo di client DrinPhone rilevato sullo stesso interno e server SIP.
enum PeerRole { desktop, mobile }

/// Canale con cui è stato rilevato il client gemello.
enum PeerSource { sipReginfo, lanPeer }

/// Istanza gemella di DrinPhone registrata allo stesso interno e server SIP.
class PeerClientInfo {
  const PeerClientInfo({
    required this.accountId,
    required this.role,
    required this.peerId,
    required this.source,
    required this.seenAt,
  });

  final String accountId;
  final PeerRole role;
  final String peerId;
  final PeerSource source;
  final DateTime seenAt;
}

/// Impronta breve non reversibile dell'installazione locale (12 hex), usata
/// come `x-dp-id` / `peer` per distinguere questa app dalle altre istanze.
String peerFingerprint(String installId) {
  final raw = installId.trim();
  if (raw.isEmpty) return '';
  final digest = sha256.convert(utf8.encode('drinphone-id|v1|$raw')).toString();
  return digest.substring(0, 12);
}

/// Impronta condivisa tra client registrati allo stesso interno e server SIP
/// (`username` + `host` normalizzato). Non espone mai utente né dominio in chiaro.
String accountPeerHash(String username, String hostOrDomain) {
  final u = username.trim();
  final h = hostOrDomain.split(':').first.trim().toLowerCase();
  if (u.isEmpty || h.isEmpty) return '';
  final digest = sha256
      .convert(utf8.encode('drinphone-peer|v1|$u@$h'))
      .toString();
  return digest.substring(0, 24);
}

final _dtdOrEntity = RegExp(r'<!(?:DOCTYPE|ENTITY)\b', caseSensitive: false);
final _registrationBlock = RegExp(
  r'<(?:\w+:)?registration\b([^>]*)>(.*?)</(?:\w+:)?registration>',
  dotAll: true,
  caseSensitive: false,
);
final _contactBlock = RegExp(
  r'<(?:\w+:)?contact\b([^>]*?)(?:/>|>(.*?)</(?:\w+:)?contact>)',
  dotAll: true,
  caseSensitive: false,
);
final _unknownParam = RegExp(
  r'''<(?:\w+:)?unknown-param\b[^>]*\bname\s*=\s*["']([^"']+)["'][^>]*>([^<]*)</(?:\w+:)?unknown-param>''',
  dotAll: true,
  caseSensitive: false,
);

String _attr(String attrs, String name) {
  final m = RegExp(
    '(?:^|\\s)$name\\s*=\\s*(?:"([^"]*)"|\'([^\']*)\')',
    caseSensitive: false,
  ).firstMatch(attrs);
  return (m?[1] ?? m?[2] ?? '').trim();
}

Map<String, String> _uriParams(String rawUri) {
  final out = <String, String>{};
  final cleaned = rawUri.replaceAll('&amp;', '&').replaceAll('&quot;', '"');
  final stripped = cleaned.split('>').first.replaceFirst(RegExp('^<'), '');
  for (final part in stripped.split(RegExp('[;?&]'))) {
    final eq = part.indexOf('=');
    if (eq <= 0) continue;
    final k = part.substring(0, eq).trim().toLowerCase();
    final v = part.substring(eq + 1).trim();
    if (k.isNotEmpty) out[k] = v;
  }
  return out;
}

/// Estrae eventuali istanze DrinPhone (`x-dp=desktop|mobile`, `x-dp-id=...`) da
/// un documento `application/reginfo+xml` (RFC 3680). Scarta documenti con
/// DOCTYPE/ENTITY (protezione XXE) ed esclude [selfPeerId].
List<PeerClientInfo> parseReginfoXml(
  String xml, {
  String accountId = 'main',
  String selfPeerId = '',
  DateTime? now,
}) {
  if (xml.isEmpty || _dtdOrEntity.hasMatch(xml)) return const [];
  final ts = now ?? DateTime.now();
  final out = <PeerClientInfo>[];
  final seen = <String>{};

  for (final reg in _registrationBlock.allMatches(xml)) {
    final regAttrs = reg[1] ?? '';
    final regState = _attr(regAttrs, 'state').toLowerCase();
    if (regState == 'terminated') continue;

    final body = reg[2] ?? '';
    for (final contact in _contactBlock.allMatches(body)) {
      final attrs = contact[1] ?? '';
      final inner = contact[2] ?? '';
      final state = _attr(attrs, 'state').toLowerCase();
      final event = _attr(attrs, 'event').toLowerCase();
      if (state == 'terminated' ||
          event == 'expired' ||
          event == 'rejected' ||
          event == 'deactivated' ||
          event == 'unregistered') {
        continue;
      }

      final params = _uriParams(_attr(attrs, 'uri'));
      for (final up in _unknownParam.allMatches(inner)) {
        final k = (up[1] ?? '').trim().toLowerCase();
        final v = (up[2] ?? '').trim();
        if (k.isNotEmpty && v.isNotEmpty) params[k] = v;
      }

      final roleRaw = (params['x-dp'] ?? '').toLowerCase();
      final role = switch (roleRaw) {
        'desktop' => PeerRole.desktop,
        'mobile' => PeerRole.mobile,
        _ => null,
      };
      if (role == null) continue;

      final peerId = params['x-dp-id'] ?? _attr(attrs, 'id');
      if (selfPeerId.isNotEmpty && peerId == selfPeerId) continue;

      final key = '${role.name}|${peerId.isEmpty ? _attr(attrs, 'uri') : peerId}';
      if (!seen.add(key)) continue;

      out.add(
        PeerClientInfo(
          accountId: accountId,
          role: role,
          peerId: peerId,
          source: PeerSource.sipReginfo,
          seenAt: ts,
        ),
      );
    }
  }
  return out;
}
