#ifndef RUNNER_TRAY_MENU_POPUP_H_
#define RUNNER_TRAY_MENU_POPUP_H_

#include <windows.h>
#include <cstdint>
#include <functional>
#include <string>
#include <vector>

enum class TrayMenuAction {
  kNone = 0,
  kPrevious,
  kPlayPause,
  kNext,
  kSeek,
  kShowHide,
  kQuit,
};

struct TrayMenuState {
  std::wstring title = L"No Track Playing";
  std::wstring artist = L"Looper Player";
  bool is_playing = false;
  bool can_prev = false;
  bool can_next = false;
  bool is_window_visible = true;
  double progress = 0.0;
  uint32_t accent_color = 0xFF55DF69;
  bool enable_dynamic_theming = true;
  bool disable_blur = false;
  std::vector<uint8_t> art_rgba;
  int art_width = 0;
  int art_height = 0;
};

/// Custom dark native Win32 layered popup menu for the Windows system tray icon.
class TrayMenuPopup {
 public:
  using ActionCallback = std::function<void(TrayMenuAction)>;
  using SeekCallback = std::function<void(double)>;
  using HideCallback = std::function<void()>;

  TrayMenuPopup();
  ~TrayMenuPopup();

  void SetActionCallback(ActionCallback callback);
  void SetSeekCallback(SeekCallback callback);
  void SetHideCallback(HideCallback callback);
  void UpdateState(const TrayMenuState& state);
  void ShowAtCursor(HWND dpi_reference_hwnd, bool from_hover = false);
  void Hide();
  bool IsVisible() const;

 private:
  static bool EnsureWindowClassRegistered();
  static LRESULT CALLBACK WndProc(HWND hwnd, UINT msg, WPARAM wparam, LPARAM lparam);
  LRESULT HandleMessage(HWND hwnd, UINT msg, WPARAM wparam, LPARAM lparam);

  static constexpr UINT_PTR kPopupWatchTimerId = 9102;
  static constexpr UINT_PTR kPopupAnimTimerId = 9103;
  void EnsureCreated();
  void HandleWatchTimer();
  void HandleAnimTimer();
  void RenderLayered();
  void PresentCurrentFrame();
  void ClearCachedBitmap();
  double SeekRatioAtX(int px) const;
  TrayMenuAction HitTest(int px, int py) const;
  int Scale(float dp) const;

  HWND hwnd_ = nullptr;
  TrayMenuState state_;
  ActionCallback callback_;
  SeekCallback seek_callback_;
  HideCallback hide_callback_;
  TrayMenuAction hovered_ = TrayMenuAction::kNone;
  bool tracking_mouse_ = false;
  bool seeking_ = false;
  double seek_ratio_ = 0.0;
  ULONGLONG last_seek_dispatch_tick_ = 0;
  bool opened_by_hover_ = false;
  bool hover_entered_popup_ = false;
  bool prev_lbtn_down_ = false;
  bool prev_rbtn_down_ = false;
  bool prev_mbtn_down_ = false;
  POINT hover_anchor_pt_ = {};
  RECT tray_icon_rect_ = {};
  bool has_tray_icon_rect_ = false;
  RECT tray_container_rect_ = {};
  bool has_tray_container_rect_ = false;
  ULONGLONG outside_since_tick_ = 0;
  float dpi_scale_ = 1.0f;

  int target_x_ = 0;
  int target_y_ = 0;
  int current_x_ = 0;
  int current_y_ = 0;
  int width_ = 0;
  int height_ = 0;
  int slide_start_offset_y_ = 0;
  BYTE current_alpha_ = 255;
  bool animating_ = false;
  ULONGLONG anim_start_tick_ = 0;
  static constexpr ULONGLONG kSlideDurationMs = 175ULL;

  HBITMAP cached_bmp_ = nullptr;
  int cached_w_ = 0;
  int cached_h_ = 0;

  RECT rc_prev_ = {};
  RECT rc_play_ = {};
  RECT rc_next_ = {};
  RECT rc_seek_ = {};
  RECT rc_show_hide_ = {};
  RECT rc_quit_ = {};

  ULONG_PTR gdiplus_token_ = 0;
  bool gdiplus_initialized_ = false;
};

#endif  // RUNNER_TRAY_MENU_POPUP_H_
