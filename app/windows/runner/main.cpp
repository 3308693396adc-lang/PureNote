#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>
#include <exdisp.h>
#include <shellapi.h>
#include <shldisp.h>
#include <shlobj.h>

#include <algorithm>
#include <iterator>
#include <string>

#include "flutter_window.h"
#include "utils.h"

namespace {

constexpr wchar_t kRtpEscapedFlag[] = L"--purenote-rtp-escaped";

// Detects whether this process inherited Windows 11 ProcessRedirectionTrustPolicy
// (RedirectionGuard) from Inno Setup 6/7 post-install launch. Under this policy,
// traversing user-owned NTFS junctions (e.g. %APPDATA%\app.recording or moved
// vault folders) fails with ERROR_UNTRUSTED_MOUNT_POINT (os error 448), which
// would silently block legacy settings migration (PN-BUG-041).
bool HasEnforcedRedirectionTrustPolicy() {
  using GetMitigationPolicyFn =
      BOOL(WINAPI*)(HANDLE, PROCESS_MITIGATION_POLICY, PVOID, SIZE_T);
  HMODULE kernel32 = ::GetModuleHandleW(L"kernel32.dll");
  if (!kernel32) return false;
  auto fn = reinterpret_cast<GetMitigationPolicyFn>(
      ::GetProcAddress(kernel32, "GetProcessMitigationPolicy"));
  if (!fn) return false;
  DWORD flags = 0;
  // ProcessRedirectionTrustPolicy == 16; bit 0 == EnforceRedirectionTrust
  constexpr auto kProcessRedirectionTrustPolicy =
      static_cast<PROCESS_MITIGATION_POLICY>(16);
  if (!fn(::GetCurrentProcess(), kProcessRedirectionTrustPolicy, &flags,
          sizeof(flags))) {
    return false;
  }
  return (flags & 0x1u) != 0;
}

// Relaunches a clean instance via desktop explorer.exe COM (IShellDispatch2)
// so Windows drops the inherited RedirectionGuard mitigation token.
bool RelaunchViaDesktopExplorer(const std::wstring& exe_path,
                                const std::wstring& args,
                                const std::wstring& work_dir) {
  IShellWindows* shell_windows = nullptr;
  HRESULT hr = ::CoCreateInstance(
      CLSID_ShellWindows, nullptr, CLSCTX_LOCAL_SERVER, IID_IShellWindows,
      reinterpret_cast<void**>(&shell_windows));
  if (SUCCEEDED(hr) && shell_windows) {
    VARIANT vt_empty;
    ::VariantInit(&vt_empty);
    long hwnd = 0;
    IDispatch* disp_desktop = nullptr;
    hr = shell_windows->FindWindowSW(&vt_empty, &vt_empty, SWC_DESKTOP, &hwnd,
                                     SWFO_NEEDDISPATCH, &disp_desktop);
    if (SUCCEEDED(hr) && disp_desktop) {
      IServiceProvider* svc_provider = nullptr;
      hr = disp_desktop->QueryInterface(
          IID_IServiceProvider, reinterpret_cast<void**>(&svc_provider));
      if (SUCCEEDED(hr) && svc_provider) {
        IShellBrowser* shell_browser = nullptr;
        hr = svc_provider->QueryService(
            SID_STopLevelBrowser, IID_IShellBrowser,
            reinterpret_cast<void**>(&shell_browser));
        if (SUCCEEDED(hr) && shell_browser) {
          IShellView* shell_view = nullptr;
          hr = shell_browser->QueryActiveShellView(&shell_view);
          if (SUCCEEDED(hr) && shell_view) {
            IDispatch* disp_bg = nullptr;
            hr = shell_view->GetItemObject(
                SVGIO_BACKGROUND, IID_IDispatch,
                reinterpret_cast<void**>(&disp_bg));
            if (SUCCEEDED(hr) && disp_bg) {
              IShellFolderViewDual* folder_view = nullptr;
              hr = disp_bg->QueryInterface(
                  IID_IShellFolderViewDual,
                  reinterpret_cast<void**>(&folder_view));
              if (SUCCEEDED(hr) && folder_view) {
                IDispatch* disp_app = nullptr;
                hr = folder_view->get_Application(&disp_app);
                if (SUCCEEDED(hr) && disp_app) {
                  IShellDispatch2* shell_dispatch = nullptr;
                  hr = disp_app->QueryInterface(
                      IID_IShellDispatch2,
                      reinterpret_cast<void**>(&shell_dispatch));
                  if (SUCCEEDED(hr) && shell_dispatch) {
                    BSTR bstr_file = ::SysAllocString(exe_path.c_str());
                    VARIANT vt_args;
                    ::VariantInit(&vt_args);
                    vt_args.vt = VT_BSTR;
                    vt_args.bstrVal = ::SysAllocString(args.c_str());
                    VARIANT vt_dir;
                    ::VariantInit(&vt_dir);
                    vt_dir.vt = VT_BSTR;
                    vt_dir.bstrVal = ::SysAllocString(work_dir.c_str());
                    VARIANT vt_op;
                    ::VariantInit(&vt_op);
                    vt_op.vt = VT_BSTR;
                    vt_op.bstrVal = ::SysAllocString(L"open");
                    VARIANT vt_show;
                    ::VariantInit(&vt_show);
                    vt_show.vt = VT_I4;
                    vt_show.lVal = SW_SHOWNORMAL;

                    hr = shell_dispatch->ShellExecute(bstr_file, vt_args,
                                                      vt_dir, vt_op, vt_show);

                    ::SysFreeString(bstr_file);
                    ::VariantClear(&vt_args);
                    ::VariantClear(&vt_dir);
                    ::VariantClear(&vt_op);
                    ::VariantClear(&vt_show);
                    shell_dispatch->Release();
                    disp_app->Release();
                    folder_view->Release();
                    disp_bg->Release();
                    shell_view->Release();
                    shell_browser->Release();
                    svc_provider->Release();
                    disp_desktop->Release();
                    shell_windows->Release();
                    return SUCCEEDED(hr);
                  }
                  disp_app->Release();
                }
                folder_view->Release();
              }
              disp_bg->Release();
            }
            shell_view->Release();
          }
          shell_browser->Release();
        }
        svc_provider->Release();
      }
      disp_desktop->Release();
    }
    shell_windows->Release();
  }

  std::wstring quoted_exe = L"\"" + exe_path + L"\"";
  HINSTANCE res = ::ShellExecuteW(nullptr, L"open", L"explorer.exe",
                                  quoted_exe.c_str(), work_dir.c_str(),
                                  SW_SHOWNORMAL);
  return reinterpret_cast<INT_PTR>(res) > 32;
}

bool TryEscapeRedirectionTrustPolicy(const wchar_t* command_line) {
  std::wstring raw_args = command_line ? command_line : L"";
  if (raw_args.find(kRtpEscapedFlag) != std::wstring::npos) {
    return false;
  }
  if (!HasEnforcedRedirectionTrustPolicy()) {
    return false;
  }
  wchar_t exe_buf[MAX_PATH * 4] = {};
  DWORD len = ::GetModuleFileNameW(nullptr, exe_buf,
                                   static_cast<DWORD>(std::size(exe_buf)));
  if (len == 0 || len >= std::size(exe_buf)) {
    return false;
  }
  std::wstring exe_path(exe_buf, len);
  std::wstring work_dir = exe_path;
  size_t sep = work_dir.find_last_of(L"\\/");
  if (sep != std::wstring::npos) {
    work_dir.resize(sep);
  }
  std::wstring next_args = raw_args.empty()
                               ? std::wstring(kRtpEscapedFlag)
                               : (raw_args + L" " + kRtpEscapedFlag);
  return RelaunchViaDesktopExplorer(exe_path, next_args, work_dir);
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM first so we can self-heal if launched under Inno Setup
  // RedirectionGuard (ProcessRedirectionTrustPolicy=1) via desktop Explorer.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  if (TryEscapeRedirectionTrustPolicy(command_line)) {
    ::CoUninitialize();
    return EXIT_SUCCESS;
  }

  flutter::DartProject project(L"data");

  // Disable Windows experimental Impeller (OpenGLESSDF over ANGLE/D3D11) to
  // prevent massive idle GPU/driver private memory inflation (560MB–1.4GB on
  // Intel iGPUs, PN-BUG-040 / GitHub #1) and use the mature low-RAM Skia path.
  project.set_impeller_switch(flutter::ImpellerSwitch::Disabled);

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();
  command_line_arguments.erase(
      std::remove(command_line_arguments.begin(), command_line_arguments.end(),
                  "--purenote-rtp-escaped"),
      command_line_arguments.end());

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"PureNote", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
