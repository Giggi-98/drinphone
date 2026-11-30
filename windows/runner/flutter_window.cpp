#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"
#include "utils.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  instance_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "drinphone/instance",
          &flutter::StandardMethodCodec::GetInstance());
  hotkeys_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "drinphone/hotkeys",
          &flutter::StandardMethodCodec::GetInstance());
  hotkeys_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "setEnabled") {
          bool enabled = false;
          if (call.arguments() && std::holds_alternative<bool>(*call.arguments())) {
            enabled = std::get<bool>(*call.arguments());
          }
          flutter::EncodableMap status;
          RegisterGlobalHotkeys(GetHandle(), enabled, &status);
          result->Success(flutter::EncodableValue(status));
          return;
        }
        result->NotImplemented();
      });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::UnregisterGlobalHotkeys(HWND hwnd) {
  if (!hwnd) return;
  ::UnregisterHotKey(hwnd, 1);
  ::UnregisterHotKey(hwnd, 2);
  ::UnregisterHotKey(hwnd, 3);
}

void FlutterWindow::RegisterGlobalHotkeys(HWND hwnd, bool enabled,
                                          flutter::EncodableMap* status) {
  UnregisterGlobalHotkeys(hwnd);
  constexpr UINT mods = MOD_CONTROL | MOD_ALT | MOD_NOREPEAT;
  const bool a = hwnd && enabled && ::RegisterHotKey(hwnd, 1, mods, 'A');
  const bool m = hwnd && enabled && ::RegisterHotKey(hwnd, 2, mods, 'M');
  const bool d = hwnd && enabled && ::RegisterHotKey(hwnd, 3, mods, 'D');
  if (status) {
    (*status)[flutter::EncodableValue("answerHangup")] =
        flutter::EncodableValue(a);
    (*status)[flutter::EncodableValue("mute")] = flutter::EncodableValue(m);
    (*status)[flutter::EncodableValue("dialClipboard")] =
        flutter::EncodableValue(d);
  }
}

void FlutterWindow::OnDestroy() {
  UnregisterGlobalHotkeys(GetHandle());
  hotkeys_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
    case WM_SIZE:
    case WM_EXITSIZEMOVE: {
      LRESULT res = Win32Window::MessageHandler(hwnd, message, wparam, lparam);
      if (flutter_controller_ && wparam != SIZE_MINIMIZED) {
        flutter_controller_->ForceRedraw();
      }
      return res;
    }
    case WM_HOTKEY: {
      const char* action = nullptr;
      if (wparam == 1) action = "answerHangup";
      if (wparam == 2) action = "mute";
      if (wparam == 3) action = "dialClipboard";
      if (action && hotkeys_channel_) {
        hotkeys_channel_->InvokeMethod(
            "triggered",
            std::make_unique<flutter::EncodableValue>(std::string(action)));
      }
      return 0;
    }
    case WM_COPYDATA: {
      // Solo il formato della nostra seconda copia, con limite di lunghezza;
      // il contenuto lo valuta Dart (call_links.dart) e chiede conferma.
      auto* data = reinterpret_cast<const COPYDATASTRUCT*>(lparam);
      if (data == nullptr || data->dwData != kInstanceArgs ||
          data->lpData == nullptr || data->cbData % sizeof(wchar_t) != 0 ||
          data->cbData > (kInstanceArgsMax + 1) * sizeof(wchar_t)) {
        break;
      }
      std::wstring line(static_cast<const wchar_t*>(data->lpData),
                        data->cbData / sizeof(wchar_t));
      line = line.c_str();  // fino al primo terminatore
      ::ShowWindow(hwnd, ::IsIconic(hwnd) ? SW_RESTORE : SW_SHOW);
      ::SetForegroundWindow(hwnd);
      if (instance_channel_) {
        instance_channel_->InvokeMethod(
            "open", std::make_unique<flutter::EncodableValue>(
                        Utf8FromUtf16(line.c_str())));
      }
      return TRUE;
    }
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
