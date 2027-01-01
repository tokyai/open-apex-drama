#include "window_placement.h"

#include <cstdlib>
#include <iostream>
#include <string>

namespace {
RECT tracked_bounds{};
bool tracking = false;

void Check(bool condition, const char* message) {
  if (!condition) {
    std::cerr << message << '\n';
    std::exit(1);
  }
}

LRESULT CALLBACK WindowProc(HWND hwnd, UINT message, WPARAM wparam,
                            LPARAM lparam) {
  if (tracking && (message == WM_MOVE || message == WM_SIZE ||
                   message == WM_CLOSE) &&
      window_placement::CanTrackNormalBounds(hwnd)) {
    GetWindowRect(hwnd, &tracked_bounds);
  }
  if (message == WM_CLOSE) return 0;
  return DefWindowProcW(hwnd, message, wparam, lparam);
}
}  // namespace

int main() {
  // 在未显示的独立桌面创建测试窗口，不触碰用户窗口或保存位置的系统设置。
  const std::wstring desktop_name =
      L"ApexPlacementTest_" + std::to_wstring(GetCurrentProcessId());
  HDESK original = GetThreadDesktop(GetCurrentThreadId());
  HDESK desktop = CreateDesktopW(
      desktop_name.c_str(), nullptr, nullptr, 0,
      DESKTOP_CREATEWINDOW | DESKTOP_READOBJECTS | DESKTOP_WRITEOBJECTS, nullptr);
  Check(desktop && SetThreadDesktop(desktop), "无法创建测试桌面");
  WNDCLASSW window_class{};
  window_class.lpfnWndProc = WindowProc;
  window_class.hInstance = GetModuleHandleW(nullptr);
  window_class.lpszClassName = L"ApexPlacementTest";
  Check(RegisterClassW(&window_class) != 0, "无法注册测试窗口");
  HWND hwnd = CreateWindowExW(
      0, window_class.lpszClassName, L"窗口位置回归检查", WS_OVERLAPPEDWINDOW,
      200, 160, 800, 650, nullptr, nullptr, window_class.hInstance, nullptr);
  Check(hwnd != nullptr, "无法创建测试窗口");
  ShowWindow(hwnd, SW_SHOWNOACTIVATE);
  Check(window_placement::CanTrackNormalBounds(hwnd), "普通窗口应记录位置");
  GetWindowRect(hwnd, &tracked_bounds);
  tracking = true;

  // 按 window_manager 的实际顺序：先移除样式，再移动，最后放大。
  RECT original_bounds = tracked_bounds;
  const LONG_PTR style = GetWindowLongPtrW(hwnd, GWL_STYLE);
  MONITORINFO monitor{};
  monitor.cbSize = sizeof(monitor);
  Check(GetMonitorInfoW(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST),
                        &monitor) != FALSE, "无法读取显示器尺寸");
  SetWindowLongPtrW(hwnd, GWL_STYLE,
                    style & ~(WS_THICKFRAME | WS_MAXIMIZEBOX));
  SetWindowPos(hwnd, nullptr, monitor.rcMonitor.left, monitor.rcMonitor.top,
               0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
  Check(EqualRect(&tracked_bounds, &original_bounds) != FALSE,
        "进入全屏时的第一次移动覆盖了普通窗口位置");
  SetWindowPos(hwnd, nullptr, 0, 0,
               monitor.rcMonitor.right - monitor.rcMonitor.left,
               monitor.rcMonitor.bottom - monitor.rcMonitor.top,
               SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
  Check(!window_placement::CanTrackNormalBounds(hwnd), "全屏窗口不应记录位置");
  SendMessageW(hwnd, WM_CLOSE, 0, 0);
  Check(EqualRect(&tracked_bounds, &original_bounds) != FALSE,
        "全屏关闭应保留普通窗口位置");

  SetWindowLongPtrW(hwnd, GWL_STYLE, style);
  SetWindowPos(hwnd, nullptr, original_bounds.left, original_bounds.top,
               original_bounds.right - original_bounds.left,
               original_bounds.bottom - original_bounds.top,
               SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
  SetWindowPos(hwnd, nullptr, 250, 190, 780, 630, SWP_NOZORDER | SWP_NOACTIVATE);
  RECT moved{};
  GetWindowRect(hwnd, &moved);
  Check(EqualRect(&tracked_bounds, &moved) != FALSE,
        "退出全屏后应继续记录普通窗口的移动");
  ShowWindow(hwnd, SW_MAXIMIZE);
  Check(!window_placement::CanTrackNormalBounds(hwnd), "最大化不应记录普通位置");
  ShowWindow(hwnd, SW_MINIMIZE);
  Check(!window_placement::CanTrackNormalBounds(hwnd), "最小化不应记录普通位置");
  ShowWindow(hwnd, SW_HIDE);
  Check(!window_placement::CanTrackNormalBounds(hwnd), "隐藏窗口不应记录位置");

  tracking = false;
  DestroyWindow(hwnd);
  UnregisterClassW(window_class.lpszClassName, window_class.hInstance);
  Check(SetThreadDesktop(original) != FALSE, "无法恢复原桌面");
  CloseDesktop(desktop);
  std::cout << "窗口位置回归检查通过\n";
}
