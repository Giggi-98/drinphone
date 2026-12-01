import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../sip/peer_presence.dart';

/// Account SIP attualmente registrato associato alla sua impronta SHA-256.
class RegisteredPeerAccount {
  const RegisteredPeerAccount({
    required this.accountId,
    required this.accountHash,
  });

  final String accountId;
  final String accountHash;
}

/// Discovery locale su LAN/VPN per rilevare istanze DrinPhone gemelle
/// registrate sullo stesso interno e server SIP anche su PBX senza RFC 3680
/// (es. Yeastar P-Series / Asterisk).
///
/// Sul filo viaggia solo un pacchetto UDP minimale con `accountHash` (SHA-256
/// di `username@host`) e `peer` (impronta 12 hex): nessuna credenziale o numero
/// interno in chiaro.
class PeerDiscovery {
  PeerDiscovery({
    this.port = defaultPort,
    this.announceInterval = const Duration(seconds: 15),
    this.peerTtl = const Duration(seconds: 45),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  static const int defaultPort = 47832;
  static final InternetAddress _multicastGroup = InternetAddress('239.255.77.88');
  static final InternetAddress _broadcastAddr = InternetAddress(
    '255.255.255.255',
  );

  final int port;
  final Duration announceInterval;
  final Duration peerTtl;
  final DateTime Function() _clock;

  final _peersCtl = StreamController<List<PeerClientInfo>>.broadcast();
  Stream<List<PeerClientInfo>> get peers => _peersCtl.stream;

  String _role = 'desktop';
  String _selfPeerId = '';
  List<RegisteredPeerAccount> _accounts = const [];
  final _seen = <String, PeerClientInfo>{};

  RawDatagramSocket? _socket;
  Timer? _timer;
  bool _disposed = false;

  Future<void> start({required String role, required String peerId}) async {
    _role = role;
    _selfPeerId = peerId;
    if (_disposed || _socket != null) return;
    try {
      final sock = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        port,
        reuseAddress: true,
      );
      if (_disposed) {
        sock.close();
        return;
      }
      sock.broadcastEnabled = true;
      try {
        sock.joinMulticast(_multicastGroup);
      } catch (_) {
        // Alcune interfacce virtuali/Android senza MulticastLock ignorano joinMulticast.
      }
      _socket = sock;
      sock.listen(
        (ev) {
          if (ev != RawSocketEvent.read) return;
          while (true) {
            final dg = sock.receive();
            if (dg == null) break;
            if (dg.data.length > 512) continue;
            try {
              ingestPacket(utf8.decode(dg.data));
            } on FormatException {
              // Ignora datagrammi non UTF-8.
            }
          }
        },
        onError: (_) {},
      );
      _timer = Timer.periodic(announceInterval, (_) {
        _pruneExpired();
        _announceAll(offline: false);
      });
      _announceAll(offline: false);
    } catch (_) {
      // Porta occupata o rete non pronta: degrada silenziosamente senza bloccare l'app.
    }
  }

  /// Aggiorna la lista degli account registrati (`RegistrationStatus.ok`).
  void updateAccounts(List<RegisteredPeerAccount> accounts) {
    _accounts = accounts;
    final validIds = {for (final a in accounts) a.accountId};
    final removed = _seen.keys
        .where((k) => !validIds.contains(_seen[k]!.accountId))
        .toList();
    for (final k in removed) {
      _seen.remove(k);
    }
    if (removed.isNotEmpty) _emit();
    _announceAll(offline: false);
  }

  /// Elabora un pacchetto JSON ricevuto sulla rete locale (usabile anche dai test).
  void ingestPacket(String raw, {DateTime? now}) {
    if (_disposed || raw.length > 512) return;
    final dynamic decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return;
    }
    if (decoded is! Map) return;
    if (decoded['v'] != 1) return;
    final roleRaw = decoded['role'];
    final peerId = decoded['peer'];
    final acctHash = decoded['acct'];
    if (roleRaw is! String || peerId is! String || acctHash is! String) return;
    if (peerId.isEmpty || (_selfPeerId.isNotEmpty && peerId == _selfPeerId)) {
      return;
    }
    final role = switch (roleRaw) {
      'desktop' => PeerRole.desktop,
      'mobile' => PeerRole.mobile,
      _ => null,
    };
    if (role == null) return;

    final matched = _accounts
        .where((a) => a.accountHash.isNotEmpty && a.accountHash == acctHash)
        .toList();
    if (matched.isEmpty) return;

    final offline = decoded['offline'] == true;
    final ts = now ?? _clock();
    var changed = false;
    for (final acct in matched) {
      final key = '${acct.accountId}|${role.name}|$peerId';
      if (offline) {
        if (_seen.remove(key) != null) changed = true;
      } else {
        final had = _seen.containsKey(key);
        _seen[key] = PeerClientInfo(
          accountId: acct.accountId,
          role: role,
          peerId: peerId,
          source: PeerSource.lanPeer,
          seenAt: ts,
        );
        if (!had) changed = true;
      }
    }
    if (changed) _emit();
  }

  /// Forza la pulizia dei peer scaduti (esposto anche per test deterministici).
  void pruneExpired({DateTime? now}) => _pruneExpired(now: now);

  void _pruneExpired({DateTime? now}) {
    final ts = now ?? _clock();
    final expired = [
      for (final e in _seen.entries)
        if (ts.difference(e.value.seenAt) > peerTtl) e.key,
    ];
    if (expired.isEmpty) return;
    for (final k in expired) {
      _seen.remove(k);
    }
    _emit();
  }

  void _announceAll({required bool offline}) {
    final sock = _socket;
    if (_disposed || sock == null || _selfPeerId.isEmpty || _accounts.isEmpty) {
      return;
    }
    final seenHashes = <String>{};
    for (final acct in _accounts) {
      if (acct.accountHash.isEmpty || !seenHashes.add(acct.accountHash)) {
        continue;
      }
      final payload = utf8.encode(
        jsonEncode({
          'v': 1,
          'role': _role,
          'peer': _selfPeerId,
          'acct': acct.accountHash,
          if (offline) 'offline': true,
        }),
      );
      try {
        sock.send(payload, _multicastGroup, port);
      } catch (_) {}
      try {
        sock.send(payload, _broadcastAddr, port);
      } catch (_) {}
    }
  }

  void _emit() {
    if (!_peersCtl.isClosed) {
      _peersCtl.add(List.unmodifiable(_seen.values));
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _announceAll(offline: true);
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    _socket?.close();
    _socket = null;
    _seen.clear();
    await _peersCtl.close();
  }
}
