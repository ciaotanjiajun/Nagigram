#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <shellapi.h>

#include <memory>
#include <string>

#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  static constexpr UINT kTrayCallbackMessage = WM_APP + 101;
  static constexpr UINT kTrayIconId = 1;
  static constexpr UINT kTrayMenuShow = 1001;
  static constexpr UINT kTrayMenuQuit = 1002;

  void SetupDesktopChannel();
  void OnDesktopMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void EnsureTrayIcon();
  void RemoveTrayIcon();
  void UpdateTrayTooltip();
  void ShowMainWindow();
  void HideToTray();
  void ShowTrayMenu();
  void QuitApplication();
  HICON LoadAvatarIcon(const std::wstring& path);
  HICON LoadAppBalloonIcon();
  void ReleaseNotificationIcons();
  void ShowDesktopNotification(const std::wstring& title,
                               const std::wstring& body, int chat_id,
                               const std::wstring& avatar_path);

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // Dart 侧桌面宿主通道：托盘配置、未读数与系统通知。
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      desktop_channel_;
  NOTIFYICONDATAW tray_data_{};
  HICON tray_icon_ = nullptr;
  bool tray_icon_owned_ = false;
  bool tray_added_ = false;
  UINT taskbar_created_message_ = 0;
  bool close_to_tray_ = false;
  bool quitting_ = false;
  int unread_count_ = 0;
  int last_notification_chat_id_ = 0;
  ULONG_PTR gdiplus_token_ = 0;
  bool gdiplus_ready_ = false;
  std::wstring notification_avatar_path_;
  HICON notification_avatar_icon_ = nullptr;
  HICON app_balloon_icon_ = nullptr;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
