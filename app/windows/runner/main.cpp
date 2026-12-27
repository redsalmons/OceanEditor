#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"
#include "app_links/app_links_plugin_c_api.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // A adamant:// launch while the app is already running forwards the link to that
  // instance and exits; otherwise fall through to the normal single-instance path.
  if (SendAppLinkToInstance()) {
    return EXIT_SUCCESS;
  }
  // Localized display name: the Chinese name on Chinese UIs, Adamant elsewhere (macOS MainFlutterWindow.title
  // uses the combined form). ASCII \u escapes keep this source encoding-independent.
  const std::wstring kWindowTitle =
      PRIMARYLANGID(::GetUserDefaultUILanguage()) == LANG_CHINESE
          ? std::wstring(L"\u6D1B\u4E66")
          : std::wstring(L"Adamant");

#ifndef _DEBUG
  // One instance per user session: two processes must not share oceandiary.db and the DPAPI key files. A second
  // launch brings the running window to the front instead. Debug builds skip this so `flutter run/test` can relaunch.
  HANDLE instance_mutex =
      ::CreateMutexW(nullptr, FALSE, L"Local\\OceanDiary.SingleInstance");
  if (instance_mutex && ::GetLastError() == ERROR_ALREADY_EXISTS) {
    if (HWND existing = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW",
                                      kWindowTitle.c_str())) {
      ::ShowWindow(existing, ::IsIconic(existing) ? SW_RESTORE : SW_SHOW);
      ::SetForegroundWindow(existing);
    }
    ::CloseHandle(instance_mutex);
    return EXIT_SUCCESS;
  }
#endif

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(kWindowTitle, origin, size)) {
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
