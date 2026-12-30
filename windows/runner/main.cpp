#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"

namespace {

// Plain launches share one SocialSave window. Phone control, Open with, and
// the headless test switches still start their own process.
bool AllowSecondInstance(const std::vector<std::string>& args) {
  for (const auto& arg : args) {
    if (arg == "--phone-control" || arg == "--play" || arg == "--test-data" ||
        arg == "--drop-only" || arg == "--push-only" || arg == "--send-only" ||
        arg == "--call-selftest" || arg == "--nearby-recv" ||
        arg == "--nearby-send" || arg == "--nearby-send-dir" ||
        arg == "--session-host" || arg == "--session-join" ||
        arg == "--session-quiet" || arg == "--recycle-test") {
      return true;
    }
    if (arg.size() > 4) {
      auto dot = arg.find_last_of('.');
      if (dot != std::string::npos) {
        auto ext = arg.substr(dot + 1);
        for (auto& c : ext) {
          if (c >= 'A' && c <= 'Z') c = static_cast<char>(c - 'A' + 'a');
        }
        if (ext == "mp4" || ext == "mkv" || ext == "webm" || ext == "mov" ||
            ext == "m4v") {
          return true;
        }
      }
    }
  }
  return false;
}

// Returns true when this process should exit because SocialSave is already open.
bool FocusExistingInstance() {
  HWND existing = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"SocialSave");
  if (existing == nullptr) {
    return false;
  }
  if (::IsIconic(existing) || !::IsWindowVisible(existing)) {
    ::ShowWindow(existing, SW_RESTORE);
  }
  ::ShowWindow(existing, SW_SHOW);
  ::SetForegroundWindow(existing);
  ::BringWindowToTop(existing);
  return true;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  HANDLE instance_mutex = nullptr;
  if (!AllowSecondInstance(command_line_arguments)) {
    instance_mutex = ::CreateMutexW(nullptr, TRUE, L"Local\\SocialSaveMain");
    if (instance_mutex != nullptr && ::GetLastError() == ERROR_ALREADY_EXISTS) {
      // The first copy may still be creating its window.
      for (int i = 0; i < 25 && !FocusExistingInstance(); i++) {
        ::Sleep(120);
      }
      ::CloseHandle(instance_mutex);
      ::CoUninitialize();
      return EXIT_SUCCESS;
    }
  }

  flutter::DartProject project(L"data");

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Size size(1280, 800);
  if (!window.CreateCentered(L"SocialSave", size)) {
    if (instance_mutex != nullptr) {
      ::CloseHandle(instance_mutex);
    }
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  if (instance_mutex != nullptr) {
    ::CloseHandle(instance_mutex);
  }
  ::CoUninitialize();
  return EXIT_SUCCESS;
}
