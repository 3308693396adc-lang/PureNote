#include "flutter_window.h"

#include <dwmapi.h>
#include <flutter/standard_method_codec.h>

#include <algorithm>
#include <cmath>
#include <optional>
#include <set>
#include <vector>

#include "flutter/generated_plugin_registrant.h"

namespace {

double QueryDwmRefreshRate() {
  DWM_TIMING_INFO timing{};
  timing.cbSize = sizeof(DWM_TIMING_INFO);
  if (SUCCEEDED(::DwmGetCompositionTimingInfo(nullptr, &timing)) &&
      timing.rateRefresh.uiDenominator > 0 &&
      timing.rateRefresh.uiNumerator > 0) {
    const double hz = static_cast<double>(timing.rateRefresh.uiNumerator) /
                      static_cast<double>(timing.rateRefresh.uiDenominator);
    if (std::isfinite(hz) && hz >= 24.0 && hz <= 1000.0) {
      return hz;
    }
  }
  return 0.0;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

flutter::EncodableMap FlutterWindow::QueryDisplayInfo() const {
  HWND hwnd = const_cast<FlutterWindow*>(this)->GetHandle();
  HMONITOR monitor =
      hwnd ? ::MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST) : nullptr;

  double current_hz = 0.0;
  double max_hz = 0.0;
  int width = 0;
  int height = 0;
  std::set<int> supported_rates;

  MONITORINFOEXW mi{};
  mi.cbSize = sizeof(MONITORINFOEXW);
  const wchar_t* device_name = nullptr;
  if (monitor != nullptr && ::GetMonitorInfoW(monitor, &mi)) {
    device_name = mi.szDevice;
  }

  DEVMODEW current_mode{};
  current_mode.dmSize = sizeof(DEVMODEW);
  if (::EnumDisplaySettingsExW(device_name, ENUM_CURRENT_SETTINGS,
                               &current_mode, 0)) {
    width = static_cast<int>(current_mode.dmPelsWidth);
    height = static_cast<int>(current_mode.dmPelsHeight);
    if (current_mode.dmDisplayFrequency > 1 &&
        current_mode.dmDisplayFrequency <= 1000) {
      current_hz = static_cast<double>(current_mode.dmDisplayFrequency);
      supported_rates.insert(static_cast<int>(current_mode.dmDisplayFrequency));
      max_hz = current_hz;
    }
  }

  DEVMODEW mode{};
  mode.dmSize = sizeof(DEVMODEW);
  for (DWORD idx = 0; ::EnumDisplaySettingsExW(device_name, idx, &mode, 0);
       ++idx) {
    const int freq = static_cast<int>(mode.dmDisplayFrequency);
    if (freq <= 1 || freq > 1000) {
      continue;
    }
    const bool matches_resolution =
        width <= 0 || height <= 0 ||
        (static_cast<int>(mode.dmPelsWidth) == width &&
         static_cast<int>(mode.dmPelsHeight) == height);
    if (matches_resolution) {
      supported_rates.insert(freq);
      if (static_cast<double>(freq) > max_hz) {
        max_hz = static_cast<double>(freq);
      }
    }
  }

  const double dwm_hz = QueryDwmRefreshRate();
  if (current_hz <= 0.0) {
    current_hz = dwm_hz > 0.0 ? dwm_hz : 60.0;
  }
  if (max_hz < current_hz) {
    max_hz = current_hz;
  }
  if (dwm_hz > max_hz && std::abs(dwm_hz - current_hz) <= 1.5) {
    max_hz = dwm_hz;
  }

  flutter::EncodableList supported_list;
  std::vector<int> desc_rates(supported_rates.begin(), supported_rates.end());
  std::sort(desc_rates.begin(), desc_rates.end(), std::greater<int>());
  for (int hz : desc_rates) {
    supported_list.push_back(flutter::EncodableValue(static_cast<double>(hz)));
  }

  flutter::EncodableMap payload;
  payload[flutter::EncodableValue("currentHz")] =
      flutter::EncodableValue(current_hz);
  payload[flutter::EncodableValue("maxHz")] = flutter::EncodableValue(max_hz);
  payload[flutter::EncodableValue("dwmHz")] =
      flutter::EncodableValue(dwm_hz > 0.0 ? dwm_hz : current_hz);
  payload[flutter::EncodableValue("supportedHz")] =
      flutter::EncodableValue(supported_list);
  payload[flutter::EncodableValue("width")] = flutter::EncodableValue(width);
  payload[flutter::EncodableValue("height")] = flutter::EncodableValue(height);
  payload[flutter::EncodableValue("platform")] =
      flutter::EncodableValue("windows");
  return payload;
}

void FlutterWindow::NotifyDisplayChanged() {
  if (!system_channel_) {
    return;
  }
  system_channel_->InvokeMethod(
      "onDisplayChanged",
      std::make_unique<flutter::EncodableValue>(QueryDisplayInfo()));
}

void FlutterWindow::NotifyMaximizedStateIfChanged(HWND hwnd) {
  if (!window_channel_ || hwnd == nullptr || ::IsIconic(hwnd)) {
    return;
  }
  const bool maximized = ::IsZoomed(hwnd) != FALSE;
  if (maximized != last_maximized_) {
    last_maximized_ = maximized;
    window_channel_->InvokeMethod(
        "onWindowMaximizedChanged",
        std::make_unique<flutter::EncodableValue>(maximized));
  }
}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  HWND hwnd = GetHandle();
  last_monitor_ =
      hwnd ? ::MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST) : nullptr;
  last_maximized_ = hwnd != nullptr && ::IsZoomed(hwnd) != FALSE;

  system_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "app.recording/system",
          &flutter::StandardMethodCodec::GetInstance());
  system_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const auto& method = call.method_name();
        if (method == "displayInfo" || method == "enableMaxRefreshRate") {
          result->Success(flutter::EncodableValue(QueryDisplayInfo()));
        } else if (method == "isLowRamDevice") {
          result->Success(flutter::EncodableValue(false));
        } else if (method == "setWindowDarkMode") {
          bool dark = false;
          if (const auto* map =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            auto it = map->find(flutter::EncodableValue("dark"));
            if (it != map->end()) {
              if (const auto* val = std::get_if<bool>(&it->second)) {
                dark = *val;
              }
            }
          } else if (const auto* val = std::get_if<bool>(call.arguments())) {
            dark = *val;
          }
          SetDarkModeFrame(dark);
          result->Success(flutter::EncodableValue(true));
        } else {
          result->NotImplemented();
        }
      });

  window_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "app.recording/window",
          &flutter::StandardMethodCodec::GetInstance());
  window_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        HWND target = GetHandle();
        const auto& method = call.method_name();
        if (method == "isMaximized") {
          const bool zoomed = target != nullptr && ::IsZoomed(target) != FALSE;
          result->Success(flutter::EncodableValue(zoomed));
        } else if (method == "minimize") {
          if (target != nullptr) {
            ::ShowWindow(target, SW_MINIMIZE);
          }
          result->Success(flutter::EncodableValue(true));
        } else if (method == "toggleMaximize") {
          if (target != nullptr) {
            if (::IsZoomed(target)) {
              ::ShowWindow(target, SW_RESTORE);
            } else {
              ::ShowWindow(target, SW_MAXIMIZE);
            }
          }
          const bool zoomed = target != nullptr && ::IsZoomed(target) != FALSE;
          last_maximized_ = zoomed;
          result->Success(flutter::EncodableValue(zoomed));
        } else if (method == "close") {
          if (target != nullptr) {
            ::PostMessageW(target, WM_CLOSE, 0, 0);
          }
          result->Success(flutter::EncodableValue(true));
        } else if (method == "startDrag") {
          if (target != nullptr) {
            ::ReleaseCapture();
            ::PostMessageW(target, WM_SYSCOMMAND, SC_MOVE | HTCAPTION, 0);
          }
          result->Success(flutter::EncodableValue(true));
        } else if (method == "startResizeTop") {
          if (target != nullptr && !::IsZoomed(target)) {
            ::ReleaseCapture();
            ::PostMessageW(target, WM_NCLBUTTONDOWN, HTTOP, 0);
          }
          result->Success(flutter::EncodableValue(true));
        } else if (method == "startResize") {
          int hit_code = 0;
          if (const auto* args =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            auto it = args->find(flutter::EncodableValue("hitCode"));
            if (it != args->end()) {
              if (const auto* code = std::get_if<int32_t>(&it->second)) {
                hit_code = *code;
              } else if (const auto* code64 = std::get_if<int64_t>(&it->second)) {
                hit_code = static_cast<int>(*code64);
              }
            }
          }
          if (target != nullptr && !::IsZoomed(target) && hit_code >= HTLEFT &&
              hit_code <= HTBOTTOMRIGHT) {
            ::ReleaseCapture();
            ::PostMessageW(target, WM_NCLBUTTONDOWN,
                           static_cast<WPARAM>(hit_code), 0);
          }
          result->Success(flutter::EncodableValue(true));
        } else {
          result->NotImplemented();
        }
      });

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  window_channel_ = nullptr;
  system_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == WM_SIZE) {
    NotifyMaximizedStateIfChanged(hwnd);
  }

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
      if (flutter_controller_ && flutter_controller_->engine()) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      break;
    case WM_DISPLAYCHANGE:
    case WM_DPICHANGED:
      last_monitor_ = ::MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
      NotifyDisplayChanged();
      break;
    case WM_EXITSIZEMOVE: {
      HMONITOR current_monitor =
          ::MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
      if (current_monitor != last_monitor_) {
        last_monitor_ = current_monitor;
        NotifyDisplayChanged();
      }
      break;
    }
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
