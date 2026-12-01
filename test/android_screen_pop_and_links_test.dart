import 'package:drinphone/core/platform/call_links.dart';
import 'package:drinphone/core/platform/screen_pop.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const platformChannel = MethodChannel('drinphone/platform');
  const instanceChannel = MethodChannel('drinphone/instance');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    registerScreenPopOpener(null);
    pendingCallLink.value = null;
    messenger.setMockMethodCallHandler(platformChannel, null);
    messenger.setMockMethodCallHandler(instanceChannel, null);
  });

  group('Android Screen Pop', () {
    test('invoca drinphone/platform openUrl solo per http/https con host', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(platformChannel, (call) async {
        calls.add(call);
        return call.arguments is Map &&
            (call.arguments as Map)['url'] ==
                'https://crm.example.com/client?n=301';
      });
      registerScreenPopOpener(openAndroidScreenPopUrl);

      final ok = await openScreenPopUrl(
        Uri.parse('https://crm.example.com/client?n=301'),
      );
      expect(ok, isTrue);
      expect(calls, hasLength(1));
      expect(calls.single.method, 'openUrl');
      expect(
        calls.single.arguments,
        {'url': 'https://crm.example.com/client?n=301'},
      );

      final missingActivity = await openScreenPopUrl(
        Uri.parse('http://intranet.local/no-browser'),
      );
      expect(missingActivity, isFalse);
      expect(calls, hasLength(2));

      for (final bad in [
        Uri.parse('javascript:alert(1)'),
        Uri.parse('file:///etc/passwd'),
        Uri.parse('https:///no-host'),
      ]) {
        expect(await openScreenPopUrl(bad), isFalse);
      }
      expect(calls, hasLength(2));
    });

    test('gestisce MissingPluginException e PlatformException senza eccezioni', () async {
      expect(
        await openAndroidScreenPopUrl(Uri.parse('https://crm.example.com/ok')),
        isFalse,
      );

      messenger.setMockMethodCallHandler(platformChannel, (_) async {
        throw PlatformException(code: 'UNAVAILABLE');
      });
      expect(
        await openAndroidScreenPopUrl(Uri.parse('https://crm.example.com/ok')),
        isFalse,
      );
    });
  });

  group('Android Call Links (tel:/callto:/sip:/sips:)', () {
    test('legge getInitialLink all avvio e aggiorna su open da onNewIntent', () async {
      messenger.setMockMethodCallHandler(instanceChannel, (call) async {
        if (call.method == 'getInitialLink') {
          return 'tel:+39%20081-7347838';
        }
        return null;
      });

      await listenForAndroidCallLinks();
      expect(pendingCallLink.value, '+390817347838');

      // Simula onNewIntent Android che spinge un nuovo link su drinphone/instance.
      final codec = const StandardMethodCodec();
      await messenger.handlePlatformMessage(
        instanceChannel.name,
        codec.encodeMethodCall(
          const MethodCall('open', 'sip:301@pbx.econnet.it;transport=tls'),
        ),
        (_) {},
      );
      expect(pendingCallLink.value, '301');

      // Codici di servizio PBX o schemi non ammessi vengono ignorati.
      await messenger.handlePlatformMessage(
        instanceChannel.name,
        codec.encodeMethodCall(const MethodCall('open', 'tel:*72301')),
        (_) {},
      );
      expect(pendingCallLink.value, '301');
    });

    test('ignora MissingPluginException se il canale non e disponibile', () async {
      await listenForAndroidCallLinks();
      expect(pendingCallLink.value, isNull);
    });
  });
}
