#include "flutter_window.h"

#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include "taskbar_manager.h"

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
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  // Initialize Windows Taskbar Thumbnail Toolbar Controls
  TaskbarManager::GetInstance().Initialize(
      GetHandle(), flutter_controller_->engine()->messenger());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    HWND hwnd = this->GetHandle();
    if (hwnd && ::IsZoomed(hwnd)) {
      ::ShowWindow(hwnd, SW_SHOWMAXIMIZED);
    } else if (hwnd && !::IsWindowVisible(hwnd)) {
      this->Show();
    }
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  TaskbarManager::GetInstance().Shutdown();

  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == WM_SYSCOMMAND &&
      (wparam & 0xFFF0) == SC_MINIMIZE &&
      TaskbarManager::GetInstance().IsHiddenFromTaskbar()) {
    TaskbarManager::GetInstance().NotifyMinimizeRequested();
    return 0;
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      if ((message == WM_WINDOWPOSCHANGED ||
           (message == WM_ACTIVATEAPP && wparam == FALSE)) &&
          TaskbarManager::GetInstance().IsAlwaysOnTop()) {
        TaskbarManager::GetInstance().ReassertAlwaysOnTop(
            message == WM_ACTIVATEAPP);
      }
      return *result;
    }
  }

  if (message == TaskbarManager::kTrayCallbackMessage) {
    if (TaskbarManager::GetInstance().HandleTrayMessage(lparam)) {
      return 0;
    }
  }

  if (message == WM_TIMER &&
      TaskbarManager::GetInstance().HandleTimer(wparam)) {
    return 0;
  }

  if (message == TaskbarManager::GetTaskbarCreatedMessage()) {
    TaskbarManager::GetInstance().OnTaskbarButtonCreated();
    return 0;
  }

  switch (message) {
    case WM_DWMSENDICONICTHUMBNAIL:
      TaskbarManager::GetInstance().HandleSendIconicThumbnail(HIWORD(lparam), LOWORD(lparam));
      return 0;
    case WM_DWMSENDICONICLIVEPREVIEWBITMAP:
      TaskbarManager::GetInstance().HandleSendIconicLivePreview(HIWORD(lparam), LOWORD(lparam));
      return 0;
    case WM_COMMAND:
      if (TaskbarManager::GetInstance().HandleCommand(wparam, lparam)) {
        return 0;
      }
      break;
    case WM_WINDOWPOSCHANGED:
      if (TaskbarManager::GetInstance().IsAlwaysOnTop()) {
        TaskbarManager::GetInstance().ReassertAlwaysOnTop(false);
      }
      break;
    case WM_ACTIVATEAPP:
      if (wparam == FALSE && TaskbarManager::GetInstance().IsAlwaysOnTop()) {
        TaskbarManager::GetInstance().ReassertAlwaysOnTop(true);
      }
      break;
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
