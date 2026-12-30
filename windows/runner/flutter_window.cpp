#include "flutter_window.h"

#include <cwchar>
#include <optional>
#include <variant>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"

namespace {

std::wstring Utf8ToWide(const std::string& value) {
  if (value.empty()) return std::wstring();
  const int size = ::MultiByteToWideChar(CP_UTF8, 0, value.data(),
                                         static_cast<int>(value.size()),
                                         nullptr, 0);
  if (size <= 0) return std::wstring();
  std::wstring result(static_cast<size_t>(size), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, value.data(),
                        static_cast<int>(value.size()), result.data(), size);
  return result;
}

int EncodableInt(const flutter::EncodableValue* value) {
  if (value == nullptr) return 0;
  if (const auto* v = std::get_if<int32_t>(value)) return *v;
  if (const auto* v = std::get_if<int64_t>(value)) {
    return static_cast<int>(*v);
  }
  if (const auto* v = std::get_if<double>(value)) {
    return static_cast<int>(*v);
  }
  return 0;
}

const flutter::EncodableValue* MapValue(const flutter::EncodableMap* map,
                                        const char* key) {
  if (map == nullptr) return nullptr;
  auto it = map->find(flutter::EncodableValue(std::string(key)));
  if (it == map->end()) return nullptr;
  return &it->second;
}

}  // namespace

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
  taskbar_created_message_ =
      ::RegisterWindowMessageW(L"TaskbarCreated");
  SetupDesktopChannel();
  EnsureTrayIcon();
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

void FlutterWindow::OnDestroy() {
  RemoveTrayIcon();
  desktop_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::SetupDesktopChannel() {
  if (!flutter_controller_ || !flutter_controller_->engine()) return;
  desktop_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "nagigram/desktop_host",
          &flutter::StandardMethodCodec::GetInstance());
  desktop_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        OnDesktopMethodCall(call, std::move(result));
      });
}

void FlutterWindow::OnDesktopMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const auto* map = std::get_if<flutter::EncodableMap>(call.arguments());
  if (call.method_name() == "configure") {
    const auto* v = MapValue(map, "closeToTray");
    if (v != nullptr) {
      if (const bool* enabled = std::get_if<bool>(v)) {
        close_to_tray_ = *enabled;
      }
    }
    result->Success(flutter::EncodableValue(true));
    return;
  }
  if (call.method_name() == "setUnreadCount") {
    unread_count_ = EncodableInt(call.arguments());
    if (unread_count_ < 0) unread_count_ = 0;
    UpdateTrayTooltip();
    result->Success(flutter::EncodableValue(true));
    return;
  }
  if (call.method_name() == "showNotification") {
    std::wstring title;
    std::wstring body;
    int chat_id = 0;
    if (const auto* v = MapValue(map, "title")) {
      if (const auto* s = std::get_if<std::string>(v)) title = Utf8ToWide(*s);
    }
    if (const auto* v = MapValue(map, "body")) {
      if (const auto* s = std::get_if<std::string>(v)) body = Utf8ToWide(*s);
    }
    chat_id = EncodableInt(MapValue(map, "chatId"));
    HWND hwnd = GetHandle();
    const bool active = hwnd != nullptr && ::IsWindowVisible(hwnd) &&
                        !::IsIconic(hwnd) &&
                        ::GetForegroundWindow() == hwnd;
    if (!active) {
      ShowDesktopNotification(title, body, chat_id);
    }
    result->Success(flutter::EncodableValue(true));
    return;
  }
  if (call.method_name() == "showWindow") {
    ShowMainWindow();
    result->Success(flutter::EncodableValue(true));
    return;
  }
  if (call.method_name() == "quit") {
    QuitApplication();
    result->Success(flutter::EncodableValue(true));
    return;
  }
  result->NotImplemented();
}

void FlutterWindow::EnsureTrayIcon() {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr || tray_added_) return;
  HINSTANCE instance = ::GetModuleHandle(nullptr);
  wchar_t exe_path[MAX_PATH];
  if (::GetModuleFileNameW(nullptr, exe_path, MAX_PATH) > 0) {
    tray_icon_ = ::ExtractIconW(instance, exe_path, 0);
    tray_icon_owned_ = tray_icon_ != nullptr;
  }
  if (tray_icon_ == nullptr) {
    tray_icon_ = ::LoadIconW(instance, MAKEINTRESOURCEW(IDI_APP_ICON));
    tray_icon_owned_ = false;
  }
  if (tray_icon_ == nullptr) {
    tray_icon_ = ::LoadIconW(nullptr, IDI_APPLICATION);
    tray_icon_owned_ = false;
  }
  tray_data_ = NOTIFYICONDATAW{};
  tray_data_.cbSize = sizeof(tray_data_);
  tray_data_.hWnd = hwnd;
  tray_data_.uID = kTrayIconId;
  tray_data_.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  tray_data_.uCallbackMessage = kTrayCallbackMessage;
  tray_data_.hIcon = tray_icon_;
  wcsncpy_s(tray_data_.szTip, _countof(tray_data_.szTip), L"Nagigram",
            _TRUNCATE);
  tray_added_ = ::Shell_NotifyIconW(NIM_ADD, &tray_data_) != FALSE;
  if (tray_added_) {
    UpdateTrayTooltip();
  }
}

void FlutterWindow::RemoveTrayIcon() {
  if (tray_added_) {
    ::Shell_NotifyIconW(NIM_DELETE, &tray_data_);
    tray_added_ = false;
  }
  if (tray_icon_owned_ && tray_icon_ != nullptr) {
    ::DestroyIcon(tray_icon_);
  }
  tray_icon_ = nullptr;
  tray_icon_owned_ = false;
}

void FlutterWindow::UpdateTrayTooltip() {
  std::wstring tip = L"Nagigram";
  if (unread_count_ > 0) {
    tip += L" \u00B7 ";
    tip += std::to_wstring(unread_count_);
    tip += L" \u6761\u672a\u8bfb";
  }
  wcsncpy_s(tray_data_.szTip, _countof(tray_data_.szTip), tip.c_str(),
            _TRUNCATE);
  if (!tray_added_) return;
  NOTIFYICONDATAW data = tray_data_;
  data.uFlags = NIF_TIP;
  ::Shell_NotifyIconW(NIM_MODIFY, &data);
}

void FlutterWindow::ShowDesktopNotification(const std::wstring& title,
                                             const std::wstring& body,
                                             int chat_id) {
  EnsureTrayIcon();
  if (!tray_added_) return;
  last_notification_chat_id_ = chat_id;
  NOTIFYICONDATAW data = tray_data_;
  data.uFlags = NIF_INFO;
  data.uTimeout = 5000;
  DWORD info_flags = NIIF_INFO;
#ifdef NIIF_RESPECT_QUIET_TIME
  info_flags |= NIIF_RESPECT_QUIET_TIME;
#endif
  data.dwInfoFlags = info_flags;
  const std::wstring safe_title =
      title.empty() ? std::wstring(L"Nagigram") : title;
  const std::wstring safe_body = body.empty() ? std::wstring(L"Nagigram")
                                              : body;
  wcsncpy_s(data.szInfoTitle, _countof(data.szInfoTitle), safe_title.c_str(),
            _countof(data.szInfoTitle) - 1);
  wcsncpy_s(data.szInfo, _countof(data.szInfo), safe_body.c_str(),
            _countof(data.szInfo) - 1);
  ::Shell_NotifyIconW(NIM_MODIFY, &data);
}

void FlutterWindow::ShowMainWindow() {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr) return;
  if (::IsIconic(hwnd)) {
    ::ShowWindow(hwnd, SW_RESTORE);
  } else {
    ::ShowWindow(hwnd, SW_SHOW);
  }
  ::SetForegroundWindow(hwnd);
}

void FlutterWindow::HideToTray() {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr) return;
  EnsureTrayIcon();
  ::ShowWindow(hwnd, SW_HIDE);
}

void FlutterWindow::ShowTrayMenu() {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr) return;
  HMENU menu = ::CreatePopupMenu();
  if (menu == nullptr) return;
  ::AppendMenuW(menu, MF_STRING, kTrayMenuShow,
                L"\u663e\u793a Nagigram");
  ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  ::AppendMenuW(menu, MF_STRING, kTrayMenuQuit, L"\u9000\u51fa");
  POINT point{};
  ::GetCursorPos(&point);
  ::SetForegroundWindow(hwnd);
  ::TrackPopupMenu(menu, TPM_RIGHTBUTTON, point.x, point.y, 0, hwnd, nullptr);
  ::PostMessage(hwnd, WM_NULL, 0, 0);
  ::DestroyMenu(menu);
}

void FlutterWindow::QuitApplication() {
  quitting_ = true;
  RemoveTrayIcon();
  HWND hwnd = GetHandle();
  if (hwnd != nullptr) {
    if (!::DestroyWindow(hwnd)) {
      ::PostQuitMessage(0);
    }
  } else {
    ::PostQuitMessage(0);
  }
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == WM_CLOSE) {
    if (close_to_tray_ && !quitting_ && tray_added_) {
      HideToTray();
      return 0;
    }
    quitting_ = true;
    RemoveTrayIcon();
  } else if (taskbar_created_message_ != 0 &&
             message == taskbar_created_message_) {
    if (tray_added_) {
      ::Shell_NotifyIconW(NIM_DELETE, &tray_data_);
      tray_added_ = false;
    }
    EnsureTrayIcon();
    return 0;
  } else if (message == WM_QUERYENDSESSION) {
    quitting_ = true;
    return TRUE;
  } else if (message == WM_COMMAND) {
    const UINT command = LOWORD(wparam);
    if (command == kTrayMenuShow) {
      ShowMainWindow();
      return 0;
    }
    if (command == kTrayMenuQuit) {
      QuitApplication();
      return 0;
    }
  } else if (message == kTrayCallbackMessage) {
    switch (static_cast<UINT>(lparam)) {
      case WM_LBUTTONUP:
      case WM_LBUTTONDBLCLK:
        ShowMainWindow();
        return 0;
      case WM_RBUTTONUP:
      case WM_CONTEXTMENU:
        ShowTrayMenu();
        return 0;
      case NIN_BALLOONUSERCLICK:
        ShowMainWindow();
        if (desktop_channel_) {
          flutter::EncodableMap args;
          args[flutter::EncodableValue(std::string("chatId"))] =
              flutter::EncodableValue(
                  static_cast<int32_t>(last_notification_chat_id_));
          desktop_channel_->InvokeMethod(
              "notificationClicked",
              std::make_unique<flutter::EncodableValue>(args));
        }
        return 0;
      default:
        break;
    }
  }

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
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
