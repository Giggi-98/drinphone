// Finestre Win32 dove liblinphone disegna il video (contesto MSOGL).
//
// Popup *di proprietà* della finestra dell'app, senza attivazione né icona:
// il compositore di Windows le tiene sopra l'app e le nasconde con essa (da
// figlie, sorelle della superficie Flutter, venivano ridisegnate sopra: tremolio).
//
// Le finestre appartengono a un **thread dedicato** (isolate con il suo ciclo
// di messaggi), non al thread dell'interfaccia: il thread di disegno di MSOGL
// crea la superficie EGL sulla finestra e per farlo aspetta il thread che la
// possiede; se fosse quello dell'interfaccia, mentre questo aspetta liblinphone
// (es. impostando la finestra video) i due si bloccherebbero a vicenda (visto
// con la videochiamata in uscita). Dall'interfaccia partono solo messaggi non
// bloccanti: crea, sposta (SWP_ASYNCWINDOWPOS), distruggi.
//
// Le due finestre (video remoto, anteprima) si creano una volta all'avvio e
// restano consegnate al core per sempre: MSOGL ha sempre una finestra vera
// (anche nell'early media della chiamata in uscita) e non si cambia mai
// finestra a stream avviato. L'interfaccia le mostra, sposta e nasconde.
//
// Limite: le finestre stanno sopra a menu e dialoghi Flutter aperti lì.
import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

final class _Point extends Struct {
  @Int32()
  external int x;
  @Int32()
  external int y;
}

/// MSG di Win32 (x64).
final class _Msg extends Struct {
  @IntPtr()
  external int hwnd;
  @Uint32()
  external int message;
  @IntPtr()
  external int wParam;
  @IntPtr()
  external int lParam;
  @Uint32()
  external int time;
  @Int32()
  external int x;
  @Int32()
  external int y;
  @Uint32()
  external int private;
}

const _wmCreate = 0x8000 + 1; // WM_APP + 1: wParam = richiesta, lParam = owner
const _wmDestroy = 0x8000 + 2; // WM_APP + 2: wParam = hwnd

abstract final class _Win32Video {
  static final _user32 = DynamicLibrary.open('user32.dll');
  static final _kernel32 = DynamicLibrary.open('kernel32.dll');

  static final findWindow = _user32
      .lookupFunction<
        IntPtr Function(Pointer<Utf16>, Pointer<Utf16>),
        int Function(Pointer<Utf16>, Pointer<Utf16>)
      >('FindWindowW');
  static final createWindow = _user32
      .lookupFunction<
        IntPtr Function(
          Uint32,
          Pointer<Utf16>,
          Pointer<Utf16>,
          Uint32,
          Int32,
          Int32,
          Int32,
          Int32,
          IntPtr,
          IntPtr,
          IntPtr,
          Pointer<Void>,
        ),
        int Function(
          int,
          Pointer<Utf16>,
          Pointer<Utf16>,
          int,
          int,
          int,
          int,
          int,
          int,
          int,
          int,
          Pointer<Void>,
        )
      >('CreateWindowExW');
  static final setPos = _user32
      .lookupFunction<
        Int32 Function(IntPtr, IntPtr, Int32, Int32, Int32, Int32, Uint32),
        int Function(int, int, int, int, int, int, int)
      >('SetWindowPos');
  static final clientToScreen = _user32
      .lookupFunction<
        Int32 Function(IntPtr, Pointer<_Point>),
        int Function(int, Pointer<_Point>)
      >('ClientToScreen');
  static final showAsync = _user32
      .lookupFunction<Int32 Function(IntPtr, Int32), int Function(int, int)>(
        'ShowWindowAsync',
      );
  static final destroyWindow = _user32
      .lookupFunction<Int32 Function(IntPtr), int Function(int)>(
        'DestroyWindow',
      );
  static final getMessage = _user32
      .lookupFunction<
        Int32 Function(Pointer<_Msg>, IntPtr, Uint32, Uint32),
        int Function(Pointer<_Msg>, int, int, int)
      >('GetMessageW');
  static final peekMessage = _user32
      .lookupFunction<
        Int32 Function(Pointer<_Msg>, IntPtr, Uint32, Uint32, Uint32),
        int Function(Pointer<_Msg>, int, int, int, int)
      >('PeekMessageW');
  static final translate = _user32
      .lookupFunction<Int32 Function(Pointer<_Msg>), int Function(Pointer<_Msg>)>(
        'TranslateMessage',
      );
  static final dispatch = _user32
      .lookupFunction<
        IntPtr Function(Pointer<_Msg>),
        int Function(Pointer<_Msg>)
      >('DispatchMessageW');
  static final postThreadMessage = _user32
      .lookupFunction<
        Int32 Function(Uint32, Uint32, IntPtr, IntPtr),
        int Function(int, int, int, int)
      >('PostThreadMessageW');
  static final currentThreadId = _kernel32
      .lookupFunction<Uint32 Function(), int Function()>('GetCurrentThreadId');
}

/// Corpo del thread delle finestre video: ciclo di messaggi che non torna mai
/// all'event loop Dart (così l'isolate resta sullo stesso thread di sistema).
void _videoThread(SendPort out) {
  const wsPopup = 0x80000000, wsClipSiblings = 0x04000000, ssBlackRect = 0x4;
  const wsExNoActivate = 0x08000000, wsExToolWindow = 0x00000080;
  final msg = calloc<_Msg>();
  final cls = 'STATIC'.toNativeUtf16();
  final title = ''.toNativeUtf16();
  // Crea la coda dei messaggi prima di annunciare il thread.
  _Win32Video.peekMessage(msg, 0, 0, 0, 0);
  out.send(_Win32Video.currentThreadId());
  while (_Win32Video.getMessage(msg, 0, 0, 0) > 0) {
    final m = msg.ref;
    if (m.hwnd == 0 && m.message == _wmCreate) {
      final hwnd = _Win32Video.createWindow(
        wsExNoActivate | wsExToolWindow,
        cls,
        title,
        wsPopup | wsClipSiblings | ssBlackRect,
        0,
        0,
        1,
        1,
        m.lParam,
        0,
        0,
        nullptr,
      );
      out.send((m.wParam, hwnd));
    } else if (m.hwnd == 0 && m.message == _wmDestroy) {
      _Win32Video.destroyWindow(m.wParam);
    } else {
      _Win32Video.translate(msg);
      _Win32Video.dispatch(msg);
    }
  }
}

class _VideoThread {
  _VideoThread._();
  static final instance = _VideoThread._();

  Future<int>? _tid;
  final _pending = <int, Completer<int>>{};
  int _next = 1;

  Future<int> _start() => _tid ??= () async {
    final port = ReceivePort();
    final tid = Completer<int>();
    port.listen((m) {
      if (m is int && !tid.isCompleted) {
        tid.complete(m);
      } else if (m is (int, int)) {
        _pending.remove(m.$1)?.complete(m.$2);
      }
    });
    await Isolate.spawn(_videoThread, port.sendPort, debugName: 'video-win');
    return tid.future;
  }();

  Future<int> create(int owner) async {
    final tid = await _start();
    final id = _next++;
    final done = Completer<int>();
    _pending[id] = done;
    _Win32Video.postThreadMessage(tid, _wmCreate, id, owner);
    return done.future;
  }

  Future<void> destroy(int hwnd) async =>
      _Win32Video.postThreadMessage(await _start(), _wmDestroy, hwnd, 0);
}

class VideoSurface {
  VideoSurface._(
    this.handle,
    this._owner, {
    this.isAndroidView = false,
    this.isPreview = false,
  });

  /// HWND come intero su Windows (0 = nessuna / vista Android).
  final int handle;
  final int _owner;
  final bool isAndroidView;
  final bool isPreview;
  (int, int, int, int)? _last;

  // Classe della finestra del runner Flutter (windows/runner/win32_window.cpp).
  static const _ownerClass = 'FLUTTER_RUNNER_WIN32_WINDOW';
  static const _swpNoActivate = 0x10;
  static const _swpShow = 0x40;
  static const _swpNoOwnerZOrder = 0x200;
  static const _swpAsync = 0x4000;

  /// Su Android usa Flutter `PlatformView` (`TextureView` / `CaptureTextureView`),
  /// su Windows una finestra nativa child HWND; null su altre piattaforme.
  /// [owner] = finestra proprietaria (0 = quella dell'app).
  static Future<VideoSurface?> create({
    int owner = 0,
    bool preview = false,
  }) async {
    if (Platform.isAndroid) {
      return VideoSurface._(0, 0, isAndroidView: true, isPreview: preview);
    }
    if (!Platform.isWindows) return null;
    if (owner == 0) {
      owner = using(
        (a) => _Win32Video.findWindow(
          _ownerClass.toNativeUtf16(allocator: a),
          nullptr,
        ),
      );
    }
    if (owner == 0) return null;
    final hwnd = await _VideoThread.instance.create(owner);
    return hwnd == 0 ? null : VideoSurface._(hwnd, owner);
  }

  /// Posizione in pixel fisici relativa all'area client della finestra
  /// dell'app; convertita in coordinate di schermo (segue gli spostamenti).
  void place(int x, int y, int w, int h) {
    if (isAndroidView || !Platform.isWindows) return;
    final (sx, sy) = using((a) {
      final p = a<_Point>()
        ..ref.x = x
        ..ref.y = y;
      _Win32Video.clientToScreen(_owner, p);
      return (p.ref.x, p.ref.y);
    });
    final r = (sx, sy, w, h);
    if (r == _last) return;
    _last = r;
    // Asincrono: la finestra è di un altro thread, mai aspettarlo da qui.
    _Win32Video.setPos(
      handle,
      0,
      sx,
      sy,
      w,
      h,
      _swpNoActivate | _swpShow | _swpNoOwnerZOrder | _swpAsync,
    );
  }

  /// Nascosta (asincrono: la finestra è del thread video).
  void hide() {
    if (isAndroidView || !Platform.isWindows) return;
    _last = null;
    _Win32Video.showAsync(handle, 0);
  }

  void destroy() {
    if (isAndroidView || !Platform.isWindows) return;
    _VideoThread.instance.destroy(handle);
  }
}
