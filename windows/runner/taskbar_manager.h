#ifndef RUNNER_TASKBAR_MANAGER_H_
#define RUNNER_TASKBAR_MANAGER_H_

#include <windows.h>
#include <dwmapi.h>
#include <shellapi.h>
#include <shobjidl.h>
#include <flutter/binary_messenger.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <memory>
#include <string>
#include <vector>

#include "tray_menu_popup.h"

#ifndef WM_DWMSENDICONICTHUMBNAIL
#define WM_DWMSENDICONICTHUMBNAIL 0x0323
#endif

#ifndef WM_DWMSENDICONICLIVEPREVIEWBITMAP
#define WM_DWMSENDICONICLIVEPREVIEWBITMAP 0x0326
#endif

#ifndef DWMWA_FORCE_ICONIC_REPRESENTATION
#define DWMWA_FORCE_ICONIC_REPRESENTATION 7
#endif

#ifndef DWMWA_HAS_ICONIC_BITMAP
#define DWMWA_HAS_ICONIC_BITMAP 10
#endif

#ifndef DWMWA_WINDOW_CORNER_PREFERENCE
#define DWMWA_WINDOW_CORNER_PREFERENCE 33
#endif

#ifndef DWMWA_BORDER_COLOR
#define DWMWA_BORDER_COLOR 34
#endif

#ifndef DWMWCP_DONOTROUND
#define DWMWCP_DONOTROUND 1
#endif

#ifndef DWMWCP_ROUND
#define DWMWCP_ROUND 2
#endif

#ifndef DWMWA_COLOR_NONE
#define DWMWA_COLOR_NONE 0xFFFFFFFE
#endif

#ifndef DWMWA_COLOR_DEFAULT
#define DWMWA_COLOR_DEFAULT 0xFFFFFFFF
#endif

class TaskbarManager {
 public:
  static TaskbarManager& GetInstance();
  static UINT GetTaskbarCreatedMessage();
  static constexpr UINT kTrayCallbackMessage = WM_APP + 101;
  static constexpr UINT_PTR kTrayHoverTimerId = 9001;

  void Initialize(HWND hwnd, flutter::BinaryMessenger* messenger);
  void Shutdown();

  void OnTaskbarButtonCreated();
  bool HandleCommand(WPARAM wparam, LPARAM lparam);
  bool HandleTrayMessage(LPARAM lparam);
  bool HandleTimer(WPARAM timer_id);
  void HandleSendIconicThumbnail(int max_w, int max_h);
  void HandleSendIconicLivePreview(int max_w, int max_h);

  bool IsHiddenFromTaskbar() const { return hidden_from_taskbar_; }
  bool IsAlwaysOnTop() const { return always_on_top_; }
  void NotifyMinimizeRequested();
  void ReassertAlwaysOnTop(bool force = false);

 private:
  TaskbarManager();
  ~TaskbarManager();

  void EnsureTaskbarList();
  void SetupMethodChannel(flutter::BinaryMessenger* messenger);
  void CreateThumbButtons();
  void UpdateButtons(bool is_playing, bool can_skip_prev, bool can_skip_next);
  void SetHideFromTaskbarAndAltTab(bool hide);
  void SetMiniPlayerWindowMode(bool is_mini);
  void SetAlwaysOnTopState(bool always_on_top);
  void ApplyWindowChromeAttributes();
  void ShowCustomTrayMenu(bool is_window_visible, bool from_hover = false);
  void SyncTrayPopupState();
  bool CreateNativeTray(const std::string& icon_path, const std::string& tooltip);
  void DestroyNativeTray();
  void ReinstallNativeTrayIcon();
  void SetShowTrayMenuOnHover(bool show_on_hover);

  void InvalidateLivePreviewCache();
  void UpdateLivePreviewCache();

  HBITMAP CreateThumbnailBitmap(int target_w, int target_h);
  HICON CreateIconFromShape(int shape_type, int size = 20);

  HWND hwnd_ = nullptr;
  ITaskbarList3* taskbar_list_ = nullptr;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;

  HBITMAP cached_preview_bmp_ = nullptr;
  int cached_preview_w_ = 0;
  int cached_preview_h_ = 0;

  HICON icon_prev_ = nullptr;
  HICON icon_play_ = nullptr;
  HICON icon_pause_ = nullptr;
  HICON icon_next_ = nullptr;

  bool initialized_ = false;
  bool buttons_added_ = false;
  bool hidden_from_taskbar_ = false;
  bool is_mini_player_ = false;
  bool always_on_top_ = false;
  bool enforcing_topmost_ = false;
  bool is_window_visible_ = true;
  bool is_playing_ = false;
  bool can_prev_ = true;
  bool can_next_ = true;

  bool native_tray_active_ = false;
  bool show_tray_menu_on_hover_ = false;
  HICON tray_icon_ = nullptr;
  std::wstring tray_tooltip_ = L"Looper";
  std::wstring tray_icon_path_;
  bool tray_hover_timer_armed_ = false;
  POINT last_hover_cursor_ = {};
  ULONGLONG last_click_hide_tick_ = 0;

  std::unique_ptr<TrayMenuPopup> tray_menu_;

  // Metadata for custom iconic thumbnail (Corner Mini Player style)
  std::wstring current_title_ = L"No Track Playing";
  std::wstring current_artist_ = L"Looper Player";
  std::wstring current_album_ = L"";
  std::wstring current_time_text_ = L"0:00 / 0:00";
  double progress_ = 0.0;
  uint32_t accent_color_ = 0xFF55DF69;
  bool enable_dynamic_theming_ = true;
  bool disable_blur_ = false;
  std::vector<uint8_t> art_rgba_;
  int art_width_ = 0;
  int art_height_ = 0;
};

#endif  // RUNNER_TASKBAR_MANAGER_H_
