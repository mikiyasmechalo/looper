#include "tray_menu_popup.h"

#include <windowsx.h>
#include <dwmapi.h>
#include <gdiplus.h>
#include <algorithm>
#include <cstdlib>
#include <cstring>
#include <vector>

#pragma comment(lib, "dwmapi.lib")
#pragma comment(lib, "gdiplus.lib")

namespace {

constexpr wchar_t kTrayMenuClassName[] = L"LooperTrayMenuPopupClass";

Gdiplus::Color FromArgb(uint32_t argb) {
  return Gdiplus::Color(
      static_cast<BYTE>((argb >> 24) & 0xFF),
      static_cast<BYTE>((argb >> 16) & 0xFF),
      static_cast<BYTE>((argb >> 8) & 0xFF),
      static_cast<BYTE>(argb & 0xFF));
}

Gdiplus::Color WithAlpha(uint32_t rgb, BYTE alpha) {
  return Gdiplus::Color(
      alpha,
      static_cast<BYTE>((rgb >> 16) & 0xFF),
      static_cast<BYTE>((rgb >> 8) & 0xFF),
      static_cast<BYTE>(rgb & 0xFF));
}

void AddPerCornerRoundedRectPath(Gdiplus::GraphicsPath& path,
                                 const Gdiplus::RectF& rect,
                                 float r_tl,
                                 float r_tr,
                                 float r_br,
                                 float r_bl) {
  path.Reset();
  const float maxR = std::min<float>(rect.Width, rect.Height) * 0.5f;
  const float tl = std::max<float>(0.0f, std::min<float>(r_tl, maxR));
  const float tr = std::max<float>(0.0f, std::min<float>(r_tr, maxR));
  const float br = std::max<float>(0.0f, std::min<float>(r_br, maxR));
  const float bl = std::max<float>(0.0f, std::min<float>(r_bl, maxR));

  if (tl <= 0.0f && tr <= 0.0f && br <= 0.0f && bl <= 0.0f) {
    path.AddRectangle(rect);
    return;
  }

  if (tl > 0.0f) {
    path.AddArc(rect.X, rect.Y, tl * 2.0f, tl * 2.0f, 180.0f, 90.0f);
  } else {
    path.AddLine(rect.X, rect.Y, rect.X, rect.Y);
  }

  if (tr > 0.0f) {
    path.AddArc(rect.GetRight() - tr * 2.0f, rect.Y, tr * 2.0f, tr * 2.0f, 270.0f, 90.0f);
  } else {
    path.AddLine(rect.GetRight(), rect.Y, rect.GetRight(), rect.Y);
  }

  if (br > 0.0f) {
    path.AddArc(rect.GetRight() - br * 2.0f, rect.GetBottom() - br * 2.0f, br * 2.0f, br * 2.0f, 0.0f, 90.0f);
  } else {
    path.AddLine(rect.GetRight(), rect.GetBottom(), rect.GetRight(), rect.GetBottom());
  }

  if (bl > 0.0f) {
    path.AddArc(rect.X, rect.GetBottom() - bl * 2.0f, bl * 2.0f, bl * 2.0f, 90.0f, 90.0f);
  } else {
    path.AddLine(rect.X, rect.GetBottom(), rect.X, rect.GetBottom());
  }

  path.CloseFigure();
}

void AddRoundedRectPath(Gdiplus::GraphicsPath& path,
                        const Gdiplus::RectF& rect,
                        float radius) {
  AddPerCornerRoundedRectPath(path, rect, radius, radius, radius, radius);
}

std::vector<uint8_t> BuildBlurredBackdropBgra(const std::vector<uint8_t>& art_rgba,
                                              int aw,
                                              int ah,
                                              int out_size) {
  std::vector<float> buf(static_cast<size_t>(out_size) * out_size * 4, 0.0f);
  for (int y = 0; y < out_size; ++y) {
    const int sy = std::min<int>(ah - 1, (y * ah) / out_size);
    for (int x = 0; x < out_size; ++x) {
      const int sx = std::min<int>(aw - 1, (x * aw) / out_size);
      const size_t si = (static_cast<size_t>(sy) * aw + sx) * 4;
      const size_t di = (static_cast<size_t>(y) * out_size + x) * 4;
      buf[di + 0] = static_cast<float>(art_rgba[si + 0]);
      buf[di + 1] = static_cast<float>(art_rgba[si + 1]);
      buf[di + 2] = static_cast<float>(art_rgba[si + 2]);
      buf[di + 3] = 255.0f;
    }
  }

  std::vector<float> tmp(buf.size(), 0.0f);
  const int radius = 3;
  for (int pass = 0; pass < 2; ++pass) {
    // Horizontal
    for (int y = 0; y < out_size; ++y) {
      for (int x = 0; x < out_size; ++x) {
        float sr = 0, sg = 0, sb = 0;
        int cnt = 0;
        for (int dx = -radius; dx <= radius; ++dx) {
          const int nx = std::max<int>(0, std::min<int>(out_size - 1, x + dx));
          const size_t idx = (static_cast<size_t>(y) * out_size + nx) * 4;
          sr += buf[idx + 0];
          sg += buf[idx + 1];
          sb += buf[idx + 2];
          ++cnt;
        }
        const size_t di = (static_cast<size_t>(y) * out_size + x) * 4;
        tmp[di + 0] = sr / cnt;
        tmp[di + 1] = sg / cnt;
        tmp[di + 2] = sb / cnt;
        tmp[di + 3] = 255.0f;
      }
    }
    // Vertical
    for (int y = 0; y < out_size; ++y) {
      for (int x = 0; x < out_size; ++x) {
        float sr = 0, sg = 0, sb = 0;
        int cnt = 0;
        for (int dy = -radius; dy <= radius; ++dy) {
          const int ny = std::max<int>(0, std::min<int>(out_size - 1, y + dy));
          const size_t idx = (static_cast<size_t>(ny) * out_size + x) * 4;
          sr += tmp[idx + 0];
          sg += tmp[idx + 1];
          sb += tmp[idx + 2];
          ++cnt;
        }
        const size_t di = (static_cast<size_t>(y) * out_size + x) * 4;
        buf[di + 0] = sr / cnt;
        buf[di + 1] = sg / cnt;
        buf[di + 2] = sb / cnt;
        buf[di + 3] = 255.0f;
      }
    }
  }

  std::vector<uint8_t> out(static_cast<size_t>(out_size) * out_size * 4);
  for (size_t i = 0; i < static_cast<size_t>(out_size) * out_size; ++i) {
    out[i * 4 + 0] = static_cast<uint8_t>(std::min<float>(255.0f, buf[i * 4 + 2]));
    out[i * 4 + 1] = static_cast<uint8_t>(std::min<float>(255.0f, buf[i * 4 + 1]));
    out[i * 4 + 2] = static_cast<uint8_t>(std::min<float>(255.0f, buf[i * 4 + 0]));
    out[i * 4 + 3] = 255;
  }
  return out;
}

Gdiplus::Color ContrastDarkOnAccent(uint32_t argb) {
  const float r = static_cast<float>((argb >> 16) & 0xFF) * 0.22f;
  const float g = static_cast<float>((argb >> 8) & 0xFF) * 0.22f;
  const float b = static_cast<float>(argb & 0xFF) * 0.22f;
  return Gdiplus::Color(
      255,
      static_cast<BYTE>(r),
      static_cast<BYTE>(g),
      static_cast<BYTE>(b));
}

}  // namespace

TrayMenuPopup::TrayMenuPopup() {
  Gdiplus::GdiplusStartupInput input;
  if (Gdiplus::GdiplusStartup(&gdiplus_token_, &input, nullptr) == Gdiplus::Ok) {
    gdiplus_initialized_ = true;
  }
}

TrayMenuPopup::~TrayMenuPopup() {
  ClearCachedBitmap();
  if (hwnd_) {
    DestroyWindow(hwnd_);
    hwnd_ = nullptr;
  }
  if (gdiplus_initialized_) {
    Gdiplus::GdiplusShutdown(gdiplus_token_);
    gdiplus_initialized_ = false;
  }
}

void TrayMenuPopup::ClearCachedBitmap() {
  if (cached_bmp_) {
    DeleteObject(cached_bmp_);
    cached_bmp_ = nullptr;
  }
  cached_w_ = 0;
  cached_h_ = 0;
}

void TrayMenuPopup::SetActionCallback(ActionCallback callback) {
  callback_ = std::move(callback);
}

void TrayMenuPopup::SetSeekCallback(SeekCallback callback) {
  seek_callback_ = std::move(callback);
}

void TrayMenuPopup::SetHideCallback(HideCallback callback) {
  hide_callback_ = std::move(callback);
}

void TrayMenuPopup::UpdateState(const TrayMenuState& state) {
  state_ = state;
  if (seeking_) {
    state_.progress = seek_ratio_;
  }
  if (IsVisible()) {
    RenderLayered();
  }
}

bool TrayMenuPopup::IsVisible() const {
  return hwnd_ != nullptr && ::IsWindowVisible(hwnd_);
}

int TrayMenuPopup::Scale(float dp) const {
  return static_cast<int>(dp * dpi_scale_ + 0.5f);
}

bool TrayMenuPopup::EnsureWindowClassRegistered() {
  static bool registered = false;
  if (registered) return true;

  WNDCLASSEXW wc = {};
  wc.cbSize = sizeof(wc);
  wc.style = CS_HREDRAW | CS_VREDRAW;
  wc.lpfnWndProc = TrayMenuPopup::WndProc;
  wc.hInstance = GetModuleHandle(nullptr);
  wc.hCursor = LoadCursor(nullptr, IDC_ARROW);
  wc.lpszClassName = kTrayMenuClassName;

  if (RegisterClassExW(&wc) != 0 || GetLastError() == ERROR_CLASS_ALREADY_EXISTS) {
    registered = true;
    return true;
  }
  return false;
}

void TrayMenuPopup::EnsureCreated() {
  if (hwnd_) return;
  if (!EnsureWindowClassRegistered()) return;

  // Unowned popup window: showing or focusing it on right-click or hover
  // will never activate or pull the main/mini Looper window to the foreground.
  hwnd_ = CreateWindowExW(
      WS_EX_TOOLWINDOW | WS_EX_TOPMOST | WS_EX_LAYERED | WS_EX_NOACTIVATE,
      kTrayMenuClassName,
      L"",
      WS_POPUP,
      0, 0, 100, 100,
      nullptr,
      nullptr,
      GetModuleHandle(nullptr),
      this);
}

void TrayMenuPopup::ShowAtCursor(HWND dpi_reference_hwnd, bool from_hover) {
  EnsureCreated();
  if (!hwnd_) return;

  KillTimer(hwnd_, kPopupAnimTimerId);
  KillTimer(hwnd_, kPopupWatchTimerId);

  POINT cursor = {};
  GetCursorPos(&cursor);

  // Locate exact fixed tray icon & tray container geometry so the popup
  // stays anchored at a fixed offset rather than chasing cursor jitter.
  has_tray_icon_rect_ = false;
  tray_icon_rect_ = {};
  if (dpi_reference_hwnd) {
    NOTIFYICONIDENTIFIER nii = {};
    nii.cbSize = sizeof(nii);
    nii.hWnd = dpi_reference_hwnd;
    nii.uID = 1001;
    if (SUCCEEDED(Shell_NotifyIconGetRect(&nii, &tray_icon_rect_))) {
      has_tray_icon_rect_ = true;
    }
  }

  POINT anchor_center = cursor;
  if (has_tray_icon_rect_) {
    anchor_center.x = (tray_icon_rect_.left + tray_icon_rect_.right) / 2;
    anchor_center.y = (tray_icon_rect_.top + tray_icon_rect_.bottom) / 2;
  }

  has_tray_container_rect_ = false;
  tray_container_rect_ = {};
  if (HWND under_anchor = WindowFromPoint(anchor_center)) {
    if (HWND root = GetAncestor(under_anchor, GA_ROOT)) {
      if (SUCCEEDED(DwmGetWindowAttribute(
              root,
              DWMWA_EXTENDED_FRAME_BOUNDS,
              &tray_container_rect_,
              sizeof(tray_container_rect_))) ||
          GetWindowRect(root, &tray_container_rect_)) {
        has_tray_container_rect_ = true;
      }
    }
  }

  // Query DPI & work area for the monitor containing the tray icon
  HMONITOR hmon = MonitorFromPoint(anchor_center, MONITOR_DEFAULTTONEAREST);
  MONITORINFO mi = {};
  mi.cbSize = sizeof(mi);
  GetMonitorInfoW(hmon, &mi);

  UINT dpi = GetDpiForWindow(hwnd_);
  if (dpi == 0 && dpi_reference_hwnd) {
    dpi = GetDpiForWindow(dpi_reference_hwnd);
  }
  dpi_scale_ = dpi > 0 ? static_cast<float>(dpi) / 96.0f : 1.0f;

  width_ = Scale(280.0f);
  height_ = Scale(155.0f);

  // Compute hit rects in window coordinates
  const int pad_x = Scale(14.0f);
  const int inner_w = width_ - pad_x * 2;
  const int controls_y = Scale(58.0f);
  const int btn_h = Scale(36.0f);
  const int gap = Scale(5.0f);
  const int btn_w = (inner_w - gap * 2) / 3;

  rc_prev_ = {pad_x, controls_y, pad_x + btn_w, controls_y + btn_h};
  rc_play_ = {rc_prev_.right + gap, controls_y, rc_prev_.right + gap + btn_w, controls_y + btn_h};
  rc_next_ = {rc_play_.right + gap, controls_y, width_ - pad_x, controls_y + btn_h};
  rc_seek_ = {pad_x, Scale(96.0f), width_ - pad_x, Scale(113.0f)};

  const int action_gap = Scale(6.0f);
  const int action_w = (inner_w - action_gap) / 2;
  const int action_h = Scale(28.0f);
  const int action_y = Scale(115.0f);
  rc_show_hide_ = {pad_x, action_y, pad_x + action_w, action_y + action_h};
  rc_quit_ = {rc_show_hide_.right + action_gap, action_y, width_ - pad_x, action_y + action_h};

  const RECT& work = mi.rcWork;
  const int work_w = work.right - work.left;
  const int work_h = work.bottom - work.top;
  const bool is_overflow_flyout =
      has_tray_container_rect_ &&
      (tray_container_rect_.right - tray_container_rect_.left) < work_w / 2 &&
      (tray_container_rect_.bottom - tray_container_rect_.top) < work_h / 2;

  int x = anchor_center.x - width_ / 2;
  int y = work.bottom - height_ - Scale(3.0f);

  if (is_overflow_flyout) {
    x = (tray_container_rect_.left + tray_container_rect_.right) / 2 - width_ / 2;
    // Compensate Windows 11 overflow flyout internal XAML shadow margin for a snug ~4-5dp visible gap.
    const int above_y = tray_container_rect_.top - height_ + Scale(10.0f);
    if (above_y >= work.top + Scale(6.0f)) {
      y = above_y;
    } else {
      y = tray_container_rect_.bottom - Scale(10.0f);
    }
  } else if (work.top > mi.rcMonitor.top && anchor_center.y < work.top + Scale(60.0f)) {
    y = work.top + Scale(3.0f);
  } else {
    y = work.bottom - height_ - Scale(3.0f);
  }

  target_x_ = std::max<int>(work.left + Scale(8.0f), std::min<int>(x, work.right - width_ - Scale(8.0f)));
  target_y_ = std::max<int>(work.top + Scale(8.0f), std::min<int>(y, work.bottom - height_ - Scale(8.0f)));

  hovered_ = TrayMenuAction::kNone;
  opened_by_hover_ = from_hover;
  hover_entered_popup_ = false;
  hover_anchor_pt_ = anchor_center;
  outside_since_tick_ = 0;
  prev_lbtn_down_ = (GetAsyncKeyState(VK_LBUTTON) & 0x8000) != 0;
  prev_rbtn_down_ = (GetAsyncKeyState(VK_RBUTTON) & 0x8000) != 0;
  prev_mbtn_down_ = (GetAsyncKeyState(VK_MBUTTON) & 0x8000) != 0;

  const bool opening_above = target_y_ < anchor_center.y;
  slide_start_offset_y_ = opening_above ? Scale(14.0f) : -Scale(14.0f);

  if (from_hover) {
    animating_ = true;
    anim_start_tick_ = GetTickCount64();
    current_x_ = target_x_;
    current_y_ = target_y_ + slide_start_offset_y_;
    current_alpha_ = 0;
  } else {
    animating_ = false;
    current_x_ = target_x_;
    current_y_ = target_y_;
    current_alpha_ = 255;
  }

  SetWindowPos(hwnd_, HWND_TOPMOST, current_x_, current_y_, width_, height_, SWP_NOACTIVATE);
  RenderLayered();

  LONG_PTR ex = GetWindowLongPtrW(hwnd_, GWL_EXSTYLE);
  if (from_hover) {
    // Keep WS_EX_NOACTIVATE so hover popups never steal focus or raise apps.
    SetWindowLongPtrW(hwnd_, GWL_EXSTYLE, ex | WS_EX_NOACTIVATE);
    ShowWindow(hwnd_, SW_SHOWNOACTIVATE);
    SetWindowPos(hwnd_, HWND_TOPMOST, current_x_, current_y_, width_, height_, SWP_NOACTIVATE | SWP_SHOWWINDOW);
    SetTimer(hwnd_, kPopupAnimTimerId, 15, nullptr);
  } else {
    SetWindowLongPtrW(hwnd_, GWL_EXSTYLE, ex & ~WS_EX_NOACTIVATE);
    ShowWindow(hwnd_, SW_SHOW);
    SetForegroundWindow(hwnd_);
    SetFocus(hwnd_);
  }

  SetTimer(hwnd_, kPopupWatchTimerId, 45, nullptr);
}

void TrayMenuPopup::Hide() {
  animating_ = false;
  if (seeking_) {
    seeking_ = false;
    if (GetCapture() == hwnd_) {
      ReleaseCapture();
    }
  }
  if (hwnd_) {
    KillTimer(hwnd_, kPopupAnimTimerId);
    KillTimer(hwnd_, kPopupWatchTimerId);
    if (::IsWindowVisible(hwnd_)) {
      ShowWindow(hwnd_, SW_HIDE);
      if (hide_callback_) {
        hide_callback_();
      }
    }
  }
  opened_by_hover_ = false;
  hover_entered_popup_ = false;
  outside_since_tick_ = 0;
  hovered_ = TrayMenuAction::kNone;
  tracking_mouse_ = false;
}

void TrayMenuPopup::HandleAnimTimer() {
  if (!animating_ || !IsVisible()) {
    animating_ = false;
    if (hwnd_) KillTimer(hwnd_, kPopupAnimTimerId);
    return;
  }

  const ULONGLONG elapsed = GetTickCount64() - anim_start_tick_;
  float t = static_cast<float>(elapsed) / static_cast<float>(kSlideDurationMs);
  if (t >= 1.0f) {
    t = 1.0f;
    animating_ = false;
    KillTimer(hwnd_, kPopupAnimTimerId);
  }

  const float inv = 1.0f - t;
  const float eased = 1.0f - inv * inv * inv;  // easeOutCubic
  current_x_ = target_x_;
  current_y_ = target_y_ + static_cast<int>(static_cast<float>(slide_start_offset_y_) * (1.0f - eased) + (slide_start_offset_y_ >= 0 ? 0.5f : -0.5f));
  current_alpha_ = static_cast<BYTE>(std::min<int>(255, static_cast<int>(eased * 255.0f + 0.5f)));
  PresentCurrentFrame();
}

void TrayMenuPopup::HandleWatchTimer() {
  if (!IsVisible()) {
    if (hwnd_) KillTimer(hwnd_, kPopupWatchTimerId);
    return;
  }

  POINT cur = {};
  GetCursorPos(&cur);
  RECT rc_target = {target_x_, target_y_, target_x_ + width_, target_y_ + height_};
  RECT rc_cur = {};
  GetWindowRect(hwnd_, &rc_cur);

  const bool lbtn_down = (GetAsyncKeyState(VK_LBUTTON) & 0x8000) != 0;
  const bool rbtn_down = (GetAsyncKeyState(VK_RBUTTON) & 0x8000) != 0;
  const bool mbtn_down = (GetAsyncKeyState(VK_MBUTTON) & 0x8000) != 0;

  const bool clicked_outside =
      ((lbtn_down && !prev_lbtn_down_) ||
       (rbtn_down && !prev_rbtn_down_) ||
       (mbtn_down && !prev_mbtn_down_)) &&
      !PtInRect(&rc_cur, cur);

  prev_lbtn_down_ = lbtn_down;
  prev_rbtn_down_ = rbtn_down;
  prev_mbtn_down_ = mbtn_down;

  if (clicked_outside) {
    Hide();
    return;
  }

  if (!opened_by_hover_) {
    return;
  }

  if (seeking_) {
    outside_since_tick_ = 0;
    return;
  }

  if (PtInRect(&rc_target, cur) || PtInRect(&rc_cur, cur)) {
    hover_entered_popup_ = true;
    outside_since_tick_ = 0;
    return;
  }

  RECT rc_grace = rc_target;
  const int tol = Scale(8.0f);
  InflateRect(&rc_grace, tol, tol);

  bool near_tray_anchor = false;
  if (!hover_entered_popup_) {
    if (has_tray_icon_rect_) {
      RECT icon_tol = tray_icon_rect_;
      InflateRect(&icon_tol, Scale(6.0f), Scale(6.0f));
      if (PtInRect(&icon_tol, cur)) {
        near_tray_anchor = true;
      } else if (has_tray_container_rect_) {
        // Keep a vertical corridor active between the tray icon/flyout and
        // the popup while user glides upward toward the popup.
        const int corr_left = std::min<int>(tray_icon_rect_.left, rc_target.left);
        const int corr_right = std::max<int>(tray_icon_rect_.right, rc_target.right);
        const int corr_top = std::min<int>(rc_target.bottom, tray_icon_rect_.top);
        const int corr_bottom = std::max<int>(rc_target.bottom, tray_icon_rect_.top);
        if (cur.x >= corr_left && cur.x <= corr_right &&
            cur.y >= corr_top && cur.y <= corr_bottom &&
            cur.y <= hover_anchor_pt_.y + Scale(12.0f)) {
          near_tray_anchor = true;
        }
      }
    } else {
      const int anchor_tol = Scale(28.0f);
      near_tray_anchor =
          std::abs(cur.x - hover_anchor_pt_.x) <= anchor_tol &&
          std::abs(cur.y - hover_anchor_pt_.y) <= anchor_tol;
    }
  }

  if (PtInRect(&rc_grace, cur) || near_tray_anchor) {
    outside_since_tick_ = 0;
    return;
  }

  const ULONGLONG now = GetTickCount64();
  if (outside_since_tick_ == 0) {
    outside_since_tick_ = now;
    return;
  }

  const ULONGLONG dismiss_delay = hover_entered_popup_ ? 240ULL : 380ULL;
  if (now - outside_since_tick_ >= dismiss_delay) {
    Hide();
  }
}

double TrayMenuPopup::SeekRatioAtX(int px) const {
  const int w = std::max<int>(1, rc_seek_.right - rc_seek_.left);
  const double ratio = static_cast<double>(px - rc_seek_.left) / static_cast<double>(w);
  return std::max<double>(0.0, std::min<double>(1.0, ratio));
}

TrayMenuAction TrayMenuPopup::HitTest(int px, int py) const {
  POINT pt = {px, py};
  if (PtInRect(&rc_prev_, pt)) return state_.can_prev ? TrayMenuAction::kPrevious : TrayMenuAction::kNone;
  if (PtInRect(&rc_play_, pt)) return TrayMenuAction::kPlayPause;
  if (PtInRect(&rc_next_, pt)) return state_.can_next ? TrayMenuAction::kNext : TrayMenuAction::kNone;
  if (PtInRect(&rc_seek_, pt)) return TrayMenuAction::kSeek;
  if (PtInRect(&rc_show_hide_, pt)) return TrayMenuAction::kShowHide;
  if (PtInRect(&rc_quit_, pt)) return TrayMenuAction::kQuit;
  return TrayMenuAction::kNone;
}

void TrayMenuPopup::PresentCurrentFrame() {
  if (!hwnd_ || !cached_bmp_ || cached_w_ <= 0 || cached_h_ <= 0) return;

  HDC hdcScreen = GetDC(nullptr);
  HDC memDC = CreateCompatibleDC(hdcScreen);
  HBITMAP hOldBmp = static_cast<HBITMAP>(SelectObject(memDC, cached_bmp_));

  POINT ptSrc = {0, 0};
  SIZE szWnd = {cached_w_, cached_h_};
  POINT ptDst = {current_x_, current_y_};
  BLENDFUNCTION bf = {};
  bf.BlendOp = AC_SRC_OVER;
  bf.SourceConstantAlpha = current_alpha_;
  bf.AlphaFormat = AC_SRC_ALPHA;

  UpdateLayeredWindow(hwnd_, hdcScreen, &ptDst, &szWnd, memDC, &ptSrc, 0, &bf, ULW_ALPHA);

  SelectObject(memDC, hOldBmp);
  DeleteDC(memDC);
  ReleaseDC(nullptr, hdcScreen);
}

void TrayMenuPopup::RenderLayered() {
  if (!hwnd_ || !gdiplus_initialized_) return;

  const int w = width_ > 0 ? width_ : Scale(280.0f);
  const int h = height_ > 0 ? height_ : Scale(154.0f);
  if (w <= 0 || h <= 0) return;

  Gdiplus::Bitmap offBmp(w, h, PixelFormat32bppPARGB);
  {
    Gdiplus::Graphics g(&offBmp);
    g.SetSmoothingMode(Gdiplus::SmoothingModeHighQuality);
    g.SetPixelOffsetMode(Gdiplus::PixelOffsetModeHighQuality);
    g.SetTextRenderingHint(Gdiplus::TextRenderingHintAntiAliasGridFit);
    g.Clear(Gdiplus::Color(0, 0, 0, 0));

    // Card background (16dp corner radius, anti-aliased via TextureBrush so
    // corners never pixelate or leak bright fringe from SetClip).
    const float radius = 16.0f * dpi_scale_;
    Gdiplus::RectF cardRect(0.5f, 0.5f, static_cast<float>(w) - 1.0f, static_cast<float>(h) - 1.0f);
    Gdiplus::GraphicsPath cardPath;
    AddRoundedRectPath(cardPath, cardRect, radius);

    const bool hasArt =
        !state_.art_rgba.empty() &&
        state_.art_width > 0 &&
        state_.art_height > 0 &&
        state_.art_rgba.size() >=
            static_cast<size_t>(state_.art_width) *
                static_cast<size_t>(state_.art_height) * 4;

    if (state_.enable_dynamic_theming && !state_.disable_blur && hasArt) {
      constexpr int kBlurSize = 64;
      auto blurredBgra = BuildBlurredBackdropBgra(
          state_.art_rgba, state_.art_width, state_.art_height, kBlurSize);
      Gdiplus::Bitmap blurBmp(
          kBlurSize, kBlurSize, kBlurSize * 4, PixelFormat32bppPARGB,
          blurredBgra.data());

      Gdiplus::Bitmap bgCanvas(w, h, PixelFormat32bppPARGB);
      {
        Gdiplus::Graphics bgG(&bgCanvas);
        bgG.SetInterpolationMode(Gdiplus::InterpolationModeHighQualityBicubic);
        const float bleed = 12.0f * dpi_scale_;
        const float side = static_cast<float>(std::max<int>(w, h)) + bleed * 2.0f;
        const float bx = (static_cast<float>(w) - side) * 0.5f;
        const float by = (static_cast<float>(h) - side) * 0.5f;
        bgG.DrawImage(&blurBmp, Gdiplus::RectF(bx, by, side, side));
        Gdiplus::SolidBrush scrimBrush(Gdiplus::Color(199, 0, 0, 0));
        bgG.FillRectangle(&scrimBrush, 0, 0, w, h);
      }

      Gdiplus::TextureBrush texBrush(&bgCanvas);
      g.FillPath(&texBrush, &cardPath);
    } else {
      Gdiplus::SolidBrush bgBrush(Gdiplus::Color(246, 18, 18, 22));
      g.FillPath(&bgBrush, &cardPath);
    }

    // Inset hairline border strictly inside the filled anti-aliased edge
    const float borderInset = 0.6f * dpi_scale_;
    Gdiplus::RectF borderRect(
        cardRect.X + borderInset,
        cardRect.Y + borderInset,
        cardRect.Width - borderInset * 2.0f,
        cardRect.Height - borderInset * 2.0f);
    Gdiplus::GraphicsPath borderPath;
    AddRoundedRectPath(borderPath, borderRect, std::max<float>(0.0f, radius - borderInset));
    Gdiplus::Pen borderPen(Gdiplus::Color(28, 255, 255, 255), 1.0f * dpi_scale_);
    g.DrawPath(&borderPen, &borderPath);

    // Header: Rounded album artwork + track title + artist
    const float padX = 14.0f * dpi_scale_;
    const float artSize = 38.0f * dpi_scale_;
    const float artY = 12.0f * dpi_scale_;
    const float artRadius = 8.0f * dpi_scale_;

    Gdiplus::RectF artRect(padX, artY, artSize, artSize);
    Gdiplus::GraphicsPath artPath;
    AddRoundedRectPath(artPath, artRect, artRadius);

    if (hasArt) {
      const int aw = state_.art_width;
      const int ah = state_.art_height;
      std::vector<uint8_t> bgra(static_cast<size_t>(aw) * ah * 4);
      for (size_t i = 0; i < static_cast<size_t>(aw) * ah; ++i) {
        const uint8_t r = state_.art_rgba[i * 4 + 0];
        const uint8_t g8 = state_.art_rgba[i * 4 + 1];
        const uint8_t b = state_.art_rgba[i * 4 + 2];
        const uint8_t a = state_.art_rgba[i * 4 + 3];
        bgra[i * 4 + 0] = static_cast<uint8_t>((b * a) / 255);
        bgra[i * 4 + 1] = static_cast<uint8_t>((g8 * a) / 255);
        bgra[i * 4 + 2] = static_cast<uint8_t>((r * a) / 255);
        bgra[i * 4 + 3] = a;
      }

      Gdiplus::Bitmap artBmp(
          aw, ah, aw * 4, PixelFormat32bppPARGB, bgra.data());
      Gdiplus::Bitmap scaledCanvas(w, h, PixelFormat32bppPARGB);
      {
        Gdiplus::Graphics ag(&scaledCanvas);
        ag.SetInterpolationMode(Gdiplus::InterpolationModeHighQualityBicubic);
        ag.DrawImage(&artBmp, artRect);
      }
      Gdiplus::TextureBrush artTex(&scaledCanvas);
      g.FillPath(&artTex, &artPath);
    } else {
      Gdiplus::SolidBrush artBgBrush(Gdiplus::Color(22, 255, 255, 255));
      g.FillPath(&artBgBrush, &artPath);
      Gdiplus::FontFamily noteFamily(L"Segoe UI");
      Gdiplus::Font noteFont(
          &noteFamily, 16.0f * dpi_scale_, Gdiplus::FontStyleRegular,
          Gdiplus::UnitPixel);
      Gdiplus::StringFormat centerFmt;
      centerFmt.SetAlignment(Gdiplus::StringAlignmentCenter);
      centerFmt.SetLineAlignment(Gdiplus::StringAlignmentCenter);
      Gdiplus::SolidBrush noteBrush(Gdiplus::Color(150, 255, 255, 255));
      g.DrawString(L"\u266B", -1, &noteFont, artRect, &centerFmt, &noteBrush);
    }

    Gdiplus::Pen artBorderPen(
        Gdiplus::Color(32, 255, 255, 255), 1.0f * dpi_scale_);
    g.DrawPath(&artBorderPen, &artPath);

    const float textX = padX + artSize + 10.0f * dpi_scale_;
    const float titleW = static_cast<float>(w) - textX - padX;

    Gdiplus::FontFamily fontFamily(L"Segoe UI");
    Gdiplus::Font titleFont(&fontFamily, 13.0f * dpi_scale_, Gdiplus::FontStyleBold, Gdiplus::UnitPixel);
    Gdiplus::Font artistFont(&fontFamily, 11.5f * dpi_scale_, Gdiplus::FontStyleRegular, Gdiplus::UnitPixel);

    Gdiplus::StringFormat ellipFmt;
    ellipFmt.SetTrimming(Gdiplus::StringTrimmingEllipsisCharacter);
    ellipFmt.SetFormatFlags(Gdiplus::StringFormatFlagsNoWrap);
    ellipFmt.SetAlignment(Gdiplus::StringAlignmentNear);
    ellipFmt.SetLineAlignment(Gdiplus::StringAlignmentNear);

    Gdiplus::SolidBrush whiteBrush(Gdiplus::Color(255, 255, 255, 255));
    Gdiplus::SolidBrush mutedBrush(Gdiplus::Color(175, 255, 255, 255));

    const std::wstring title = state_.title.empty() ? L"No Track Playing" : state_.title;
    const std::wstring artist = state_.artist.empty() ? L"Looper Player" : state_.artist;

    g.DrawString(title.c_str(), -1, &titleFont,
                 Gdiplus::RectF(textX, 13.0f * dpi_scale_, titleW, 20.0f * dpi_scale_),
                 &ellipFmt, &whiteBrush);
    g.DrawString(artist.c_str(), -1, &artistFont,
                 Gdiplus::RectF(textX, 33.0f * dpi_scale_, titleW, 18.0f * dpi_scale_),
                 &ellipFmt, &mutedBrush);

    // Media control buttons modeled after Fullscreen Expanded Player's segmented capsule row
    auto drawControlBtn = [&](const RECT& r, TrayMenuAction act, bool enabled) {
      Gdiplus::RectF fr(
          static_cast<float>(r.left),
          static_cast<float>(r.top),
          static_cast<float>(r.right - r.left),
          static_cast<float>(r.bottom - r.top));
      const float outerR = fr.Height * 0.5f;
      const float innerR = 7.5f * dpi_scale_;

      Gdiplus::GraphicsPath bp;
      if (act == TrayMenuAction::kPrevious) {
        AddPerCornerRoundedRectPath(bp, fr, outerR, innerR, innerR, outerR);
      } else if (act == TrayMenuAction::kNext) {
        AddPerCornerRoundedRectPath(bp, fr, innerR, outerR, outerR, innerR);
      } else {
        AddRoundedRectPath(bp, fr, innerR);
      }

      const bool isHovered = hovered_ == act && enabled;
      const bool isPausedAccent = (act == TrayMenuAction::kPlayPause && !state_.is_playing);
      Gdiplus::Color fillColor;
      if (isPausedAccent) {
        fillColor = WithAlpha(state_.accent_color, isHovered ? 255 : 230);
      } else if (isHovered) {
        fillColor = Gdiplus::Color(44, 255, 255, 255);
      } else {
        fillColor = Gdiplus::Color(22, 255, 255, 255);
      }
      Gdiplus::SolidBrush btnBrush(fillColor);
      g.FillPath(&btnBrush, &bp);

      if (isPausedAccent) {
        Gdiplus::Pen accentPen(WithAlpha(state_.accent_color, 220), 1.0f * dpi_scale_);
        g.DrawPath(&accentPen, &bp);
      } else {
        Gdiplus::Pen btnPen(Gdiplus::Color(isHovered ? 48 : 16, 255, 255, 255), 1.0f * dpi_scale_);
        g.DrawPath(&btnPen, &bp);
      }

      const BYTE iconAlpha = enabled ? 250 : 95;
      Gdiplus::SolidBrush iconBrush(
          isPausedAccent
              ? ContrastDarkOnAccent(state_.accent_color)
              : Gdiplus::Color(iconAlpha, 255, 255, 255));

      const float cx = fr.X + fr.Width * 0.5f;
      const float cy = fr.Y + fr.Height * 0.5f;
      const float sz = 5.8f * dpi_scale_;

      if (act == TrayMenuAction::kPrevious) {
        Gdiplus::RectF bar(cx - sz * 0.95f, cy - sz, 2.0f * dpi_scale_, sz * 2.0f);
        g.FillRectangle(&iconBrush, bar);
        Gdiplus::PointF pts[3] = {
            {cx - sz * 0.45f, cy},
            {cx + sz * 0.95f, cy - sz},
            {cx + sz * 0.95f, cy + sz},
        };
        g.FillPolygon(&iconBrush, pts, 3);
      } else if (act == TrayMenuAction::kNext) {
        Gdiplus::PointF pts[3] = {
            {cx + sz * 0.45f, cy},
            {cx - sz * 0.95f, cy - sz},
            {cx - sz * 0.95f, cy + sz},
        };
        g.FillPolygon(&iconBrush, pts, 3);
        Gdiplus::RectF bar(cx + sz * 0.65f, cy - sz, 2.0f * dpi_scale_, sz * 2.0f);
        g.FillRectangle(&iconBrush, bar);
      } else if (state_.is_playing) {
        const float barW = 2.6f * dpi_scale_;
        const float barH = sz * 1.9f;
        g.FillRectangle(&iconBrush, cx - barW - 1.8f * dpi_scale_, cy - barH * 0.5f, barW, barH);
        g.FillRectangle(&iconBrush, cx + 1.8f * dpi_scale_, cy - barH * 0.5f, barW, barH);
      } else {
        Gdiplus::PointF pts[3] = {
            {cx - sz * 0.55f, cy - sz},
            {cx + sz * 0.95f, cy},
            {cx - sz * 0.55f, cy + sz},
        };
        g.FillPolygon(&iconBrush, pts, 3);
      }
    };

    drawControlBtn(rc_prev_, TrayMenuAction::kPrevious, state_.can_prev);
    drawControlBtn(rc_play_, TrayMenuAction::kPlayPause, true);
    drawControlBtn(rc_next_, TrayMenuAction::kNext, state_.can_next);

    // Interactive track seekbar (Corner Widget style with hover/drag thumb)
    const bool seekActive = seeking_ || hovered_ == TrayMenuAction::kSeek;
    const float progH = (seekActive ? 4.5f : 3.5f) * dpi_scale_;
    const float progR = progH * 0.5f;
    const float progCenterY = 104.75f * dpi_scale_;
    const float progY = progCenterY - progH * 0.5f;
    const float progW = static_cast<float>(w) - padX * 2.0f;
    Gdiplus::RectF trackRect(padX, progY, progW, progH);
    Gdiplus::GraphicsPath trackPath;
    AddRoundedRectPath(trackPath, trackRect, progR);
    Gdiplus::SolidBrush trackBrush(Gdiplus::Color(seekActive ? 46 : 28, 255, 255, 255));
    g.FillPath(&trackBrush, &trackPath);

    const double clampedProg = std::max<double>(0.0, std::min<double>(1.0, state_.progress));
    float fillEndX = padX;
    if (clampedProg > 0.0) {
      const float fillW = std::max<float>(progH, static_cast<float>(progW * clampedProg));
      Gdiplus::RectF fillRect(padX, progY, std::min<float>(progW, fillW), progH);
      fillEndX = fillRect.GetRight();
      Gdiplus::GraphicsPath fillPath;
      AddRoundedRectPath(fillPath, fillRect, std::min<float>(progR, fillRect.Width * 0.5f));
      Gdiplus::SolidBrush fillBrush(WithAlpha(state_.accent_color, seekActive ? 255 : 235));
      g.FillPath(&fillBrush, &fillPath);
    }
    if (seekActive) {
      const float thumbDia = 9.0f * dpi_scale_;
      const float thumbX = std::max<float>(padX, std::min<float>(padX + progW - thumbDia, fillEndX - thumbDia * 0.5f));
      const float thumbY = progCenterY - thumbDia * 0.5f;
      Gdiplus::SolidBrush thumbBrush(Gdiplus::Color(255, 255, 255, 255));
      g.FillEllipse(&thumbBrush, thumbX, thumbY, thumbDia, thumbDia);
    }

    // Compact horizontal side-by-side action pills (Show/Hide | Quit Looper)
    Gdiplus::Font actionFont(&fontFamily, 11.5f * dpi_scale_, Gdiplus::FontStyleRegular, Gdiplus::UnitPixel);
    Gdiplus::StringFormat actionFmt;
    actionFmt.SetAlignment(Gdiplus::StringAlignmentNear);
    actionFmt.SetLineAlignment(Gdiplus::StringAlignmentCenter);
    actionFmt.SetFormatFlags(Gdiplus::StringFormatFlagsNoWrap);
    actionFmt.SetTrimming(Gdiplus::StringTrimmingEllipsisCharacter);

    auto drawActionPill = [&](const RECT& r, TrayMenuAction act, const wchar_t* label, bool isDanger) {
      const bool isHovered = hovered_ == act;
      Gdiplus::RectF fr(
          static_cast<float>(r.left),
          static_cast<float>(r.top),
          static_cast<float>(r.right - r.left),
          static_cast<float>(r.bottom - r.top));
      Gdiplus::GraphicsPath rp;
      AddRoundedRectPath(rp, fr, 10.0f * dpi_scale_);

      Gdiplus::SolidBrush pillBrush(
          isHovered
              ? (isDanger ? Gdiplus::Color(52, 239, 68, 68) : Gdiplus::Color(34, 255, 255, 255))
              : Gdiplus::Color(15, 255, 255, 255));
      g.FillPath(&pillBrush, &rp);

      Gdiplus::Pen pillPen(
          isHovered
              ? (isDanger ? Gdiplus::Color(120, 248, 113, 113) : Gdiplus::Color(40, 255, 255, 255))
              : Gdiplus::Color(14, 255, 255, 255),
          1.0f * dpi_scale_);
      g.DrawPath(&pillPen, &rp);

      Gdiplus::Color fgColor = (isDanger && isHovered)
          ? Gdiplus::Color(255, 248, 113, 113)
          : Gdiplus::Color(232, 255, 255, 255);
      Gdiplus::SolidBrush fgBrush(fgColor);
      Gdiplus::Pen fgPen(fgColor, 1.4f * dpi_scale_);

      const float iconSz = 9.0f * dpi_scale_;
      const float ix = fr.X + 12.0f * dpi_scale_;
      const float iy = fr.Y + fr.Height * 0.5f;
      if (!isDanger) {
        Gdiplus::RectF box(ix, iy - iconSz * 0.5f, iconSz, iconSz);
        Gdiplus::GraphicsPath boxPath;
        AddRoundedRectPath(boxPath, box, 2.2f * dpi_scale_);
        g.DrawPath(&fgPen, &boxPath);
        if (state_.is_window_visible) {
          g.DrawLine(&fgPen, ix + 2.2f * dpi_scale_, iy + 1.2f * dpi_scale_,
                     ix + iconSz - 2.2f * dpi_scale_, iy + 1.2f * dpi_scale_);
        }
      } else {
        const float rSz = 3.8f * dpi_scale_;
        g.DrawLine(&fgPen, ix + 1.0f * dpi_scale_, iy - rSz, ix + 1.0f * dpi_scale_ + rSz * 2.0f, iy + rSz);
        g.DrawLine(&fgPen, ix + 1.0f * dpi_scale_ + rSz * 2.0f, iy - rSz, ix + 1.0f * dpi_scale_, iy + rSz);
      }

      Gdiplus::RectF textRect(
          ix + iconSz + 7.0f * dpi_scale_,
          fr.Y,
          fr.GetRight() - (ix + iconSz + 13.0f * dpi_scale_),
          fr.Height);
      g.DrawString(label, -1, &actionFont, textRect, &actionFmt, &fgBrush);
    };

    drawActionPill(
        rc_show_hide_,
        TrayMenuAction::kShowHide,
        state_.is_window_visible ? L"Hide to Tray" : L"Show Looper",
        false);
    drawActionPill(rc_quit_, TrayMenuAction::kQuit, L"Quit Looper", true);
  }

  if (!cached_bmp_ || cached_w_ != w || cached_h_ != h) {
    ClearCachedBitmap();
    HDC hdcScreen = GetDC(nullptr);
    BITMAPINFO bmi = {};
    bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    bmi.bmiHeader.biWidth = w;
    bmi.bmiHeader.biHeight = -h;
    bmi.bmiHeader.biPlanes = 1;
    bmi.bmiHeader.biBitCount = 32;
    bmi.bmiHeader.biCompression = BI_RGB;
    void* dummy = nullptr;
    cached_bmp_ = CreateDIBSection(hdcScreen, &bmi, DIB_RGB_COLORS, &dummy, nullptr, 0);
    ReleaseDC(nullptr, hdcScreen);
    if (cached_bmp_) {
      cached_w_ = w;
      cached_h_ = h;
    }
  }

  if (cached_bmp_) {
    DIBSECTION ds = {};
    if (GetObjectW(cached_bmp_, sizeof(ds), &ds) && ds.dsBm.bmBits) {
      Gdiplus::Rect lockRect(0, 0, w, h);
      Gdiplus::BitmapData bd = {};
      if (offBmp.LockBits(&lockRect, Gdiplus::ImageLockModeRead, PixelFormat32bppPARGB, &bd) == Gdiplus::Ok) {
        const auto* src = static_cast<const uint8_t*>(bd.Scan0);
        auto* dst = static_cast<uint8_t*>(ds.dsBm.bmBits);
        const int rowBytes = w * 4;
        for (int row = 0; row < h; ++row) {
          std::memcpy(dst + row * ds.dsBm.bmWidthBytes, src + row * bd.Stride, static_cast<size_t>(rowBytes));
        }
        offBmp.UnlockBits(&bd);
      }
    }
  }

  PresentCurrentFrame();
}

LRESULT CALLBACK TrayMenuPopup::WndProc(HWND hwnd, UINT msg, WPARAM wparam, LPARAM lparam) {
  if (msg == WM_NCCREATE) {
    auto* cs = reinterpret_cast<CREATESTRUCTW*>(lparam);
    auto* self = static_cast<TrayMenuPopup*>(cs->lpCreateParams);
    SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(self));
    return DefWindowProcW(hwnd, msg, wparam, lparam);
  }
  auto* self = reinterpret_cast<TrayMenuPopup*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  if (self) {
    return self->HandleMessage(hwnd, msg, wparam, lparam);
  }
  return DefWindowProcW(hwnd, msg, wparam, lparam);
}

LRESULT TrayMenuPopup::HandleMessage(HWND hwnd, UINT msg, WPARAM wparam, LPARAM lparam) {
  switch (msg) {
    case WM_TIMER:
      if (wparam == kPopupAnimTimerId) {
        HandleAnimTimer();
        return 0;
      }
      if (wparam == kPopupWatchTimerId) {
        HandleWatchTimer();
        return 0;
      }
      break;
    case WM_ACTIVATE:
      if (LOWORD(wparam) == WA_INACTIVE) {
        Hide();
        return 0;
      }
      break;
    case WM_KILLFOCUS:
      Hide();
      return 0;
    case WM_KEYDOWN:
      if (wparam == VK_ESCAPE) {
        Hide();
        return 0;
      }
      break;
    case WM_SETCURSOR:
      if (LOWORD(lparam) == HTCLIENT) {
        SetCursor(LoadCursor(nullptr, hovered_ != TrayMenuAction::kNone ? IDC_HAND : IDC_ARROW));
        return TRUE;
      }
      break;
    case WM_CAPTURECHANGED:
      if (seeking_) {
        seeking_ = false;
        RenderLayered();
      }
      return 0;
    case WM_LBUTTONDOWN: {
      const int x = GET_X_LPARAM(lparam);
      const int y = GET_Y_LPARAM(lparam);
      if (PtInRect(&rc_seek_, POINT{x, y})) {
        seeking_ = true;
        hovered_ = TrayMenuAction::kSeek;
        SetCapture(hwnd);
        seek_ratio_ = SeekRatioAtX(x);
        state_.progress = seek_ratio_;
        last_seek_dispatch_tick_ = GetTickCount64();
        RenderLayered();
        if (seek_callback_) {
          seek_callback_(seek_ratio_);
        }
        return 0;
      }
      break;
    }
    case WM_MOUSEMOVE: {
      if (seeking_) {
        const int x = GET_X_LPARAM(lparam);
        seek_ratio_ = SeekRatioAtX(x);
        state_.progress = seek_ratio_;
        RenderLayered();
        const ULONGLONG now = GetTickCount64();
        if (seek_callback_ && now - last_seek_dispatch_tick_ >= 90ULL) {
          last_seek_dispatch_tick_ = now;
          seek_callback_(seek_ratio_);
        }
        return 0;
      }
      if (!tracking_mouse_) {
        TRACKMOUSEEVENT tme = {};
        tme.cbSize = sizeof(tme);
        tme.dwFlags = TME_LEAVE;
        tme.hwndTrack = hwnd;
        TrackMouseEvent(&tme);
        tracking_mouse_ = true;
      }
      const int x = GET_X_LPARAM(lparam);
      const int y = GET_Y_LPARAM(lparam);
      const TrayMenuAction next = HitTest(x, y);
      if (next != hovered_) {
        hovered_ = next;
        RenderLayered();
      }
      return 0;
    }
    case WM_MOUSELEAVE:
      tracking_mouse_ = false;
      if (!seeking_ && hovered_ != TrayMenuAction::kNone) {
        hovered_ = TrayMenuAction::kNone;
        RenderLayered();
      }
      return 0;
    case WM_LBUTTONUP: {
      const int x = GET_X_LPARAM(lparam);
      const int y = GET_Y_LPARAM(lparam);
      if (seeking_) {
        seeking_ = false;
        if (GetCapture() == hwnd) {
          ReleaseCapture();
        }
        seek_ratio_ = SeekRatioAtX(x);
        state_.progress = seek_ratio_;
        hovered_ = HitTest(x, y);
        RenderLayered();
        if (seek_callback_) {
          seek_callback_(seek_ratio_);
        }
        return 0;
      }
      const TrayMenuAction act = HitTest(x, y);
      if (act != TrayMenuAction::kNone) {
        if (act == TrayMenuAction::kShowHide || act == TrayMenuAction::kQuit) {
          Hide();
        }
        if (callback_) {
          callback_(act);
        }
      }
      return 0;
    }
  }
  return DefWindowProcW(hwnd, msg, wparam, lparam);
}
