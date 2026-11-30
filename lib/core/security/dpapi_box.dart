import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'secure_box.dart';

final class _Blob extends Struct {
  @Uint32()
  external int cbData;
  external Pointer<Uint8> pbData;
}

typedef _ProtectC = Int32 Function(
  Pointer<_Blob>,
  Pointer<Utf16>,
  Pointer<_Blob>,
  Pointer<Void>,
  Pointer<Void>,
  Uint32,
  Pointer<_Blob>,
);
typedef _ProtectDart = int Function(
  Pointer<_Blob>,
  Pointer<Utf16>,
  Pointer<_Blob>,
  Pointer<Void>,
  Pointer<Void>,
  int,
  Pointer<_Blob>,
);
typedef _UnprotectC = Int32 Function(
  Pointer<_Blob>,
  Pointer<Pointer<Utf16>>,
  Pointer<_Blob>,
  Pointer<Void>,
  Pointer<Void>,
  Uint32,
  Pointer<_Blob>,
);
typedef _UnprotectDart = int Function(
  Pointer<_Blob>,
  Pointer<Pointer<Utf16>>,
  Pointer<_Blob>,
  Pointer<Void>,
  Pointer<Void>,
  int,
  Pointer<_Blob>,
);

/// Testo cifrato con DPAPI (utente Windows + PC) in un file JSON
/// `{format, salt, blob}`; entropia = segreto applicativo + sale casuale.
/// Usato su Windows per credenziali API, CDR DB e cache PBX.
class DpapiBox implements SecureBox {
  DpapiBox(this.path);

  @override
  final String path;
  static const _magic = 'DPAPI1';
  static const _cryptprotectUiForbidden = 0x1;
  // Segreto applicativo: offusca, non è una barriera contro chi analizza l'exe.
  static final _pepper = utf8.encode('DrinPhone/Econnet/yeastar-openapi/v1');

  static DynamicLibrary? _crypt32Lib;
  static DynamicLibrary? _kernel32Lib;

  static _ProtectDart get _protect =>
      (_crypt32Lib ??= DynamicLibrary.open('crypt32.dll'))
          .lookupFunction<_ProtectC, _ProtectDart>('CryptProtectData');

  static _UnprotectDart get _unprotect =>
      (_crypt32Lib ??= DynamicLibrary.open('crypt32.dll'))
          .lookupFunction<_UnprotectC, _UnprotectDart>('CryptUnprotectData');

  static Pointer<Void> Function(Pointer<Void>) get _localFree =>
      (_kernel32Lib ??= DynamicLibrary.open('kernel32.dll')).lookupFunction<
        Pointer<Void> Function(Pointer<Void>),
        Pointer<Void> Function(Pointer<Void>)
      >('LocalFree');

  @override
  bool get exists => File(path).existsSync();

  @override
  Future<void> write(String plain) async {
    final salt = Uint8List.fromList(
      List.generate(32, (_) => Random.secure().nextInt(256)),
    );
    final sealed = _dpapi(utf8.encode(plain), salt, protect: true);
    await writeSecureEnvelope(path, {
      'format': _magic,
      'salt': base64Encode(salt),
      'blob': base64Encode(sealed),
    });
  }

  /// Null se assente o non decifrabile da questo utente/PC/app.
  @override
  Future<String?> read() async {
    final file = File(path);
    if (!await file.exists()) return null;
    try {
      final j = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      if (j['format'] != _magic) return null;
      return utf8.decode(
        _dpapi(
          base64Decode(j['blob'] as String),
          base64Decode(j['salt'] as String),
          protect: false,
        ),
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> clear() => clearSecureFile(path);

  Uint8List _dpapi(List<int> input, List<int> salt, {required bool protect}) {
    return using((a) {
      Pointer<_Blob> blobOf(List<int> bytes) {
        final b = a<_Blob>();
        final data = a<Uint8>(bytes.length);
        data.asTypedList(bytes.length).setAll(0, bytes);
        b.ref
          ..cbData = bytes.length
          ..pbData = data;
        return b;
      }

      final inBlob = blobOf(input);
      final entropy = blobOf([..._pepper, ...salt]);
      final out = a<_Blob>();
      final ok = protect
          ? _protect(
              inBlob,
              'DrinPhone'.toNativeUtf16(allocator: a),
              entropy,
              nullptr,
              nullptr,
              _cryptprotectUiForbidden,
              out,
            )
          : _unprotect(
              inBlob,
              nullptr,
              entropy,
              nullptr,
              nullptr,
              _cryptprotectUiForbidden,
              out,
            );
      if (ok == 0) throw StateError('DPAPI non riuscita');
      final result = Uint8List.fromList(
        out.ref.pbData.asTypedList(out.ref.cbData),
      );
      // Il buffer di output è allocato da DPAPI: azzerarlo e liberarlo con LocalFree.
      out.ref.pbData
          .asTypedList(out.ref.cbData)
          .fillRange(0, out.ref.cbData, 0);
      _localFree(out.ref.pbData.cast());
      return result;
    });
  }
}
