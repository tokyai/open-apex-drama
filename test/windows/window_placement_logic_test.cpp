#include <windows.h>
#include <algorithm>
#include <cstdio>
#include <map>
#include <string>
#include <vector>

// 本检查直接包含项目实现，以内存中的显示器和设置代替系统状态。
struct TestMonitor { RECT work; UINT dpi; };
static std::vector<TestMonitor> test_monitors;
static std::map<std::wstring, DWORD> test_values;
static POINT test_cursor{};
static bool test_has_registry = false;
static int test_checks = 0;

static size_t TestMonitorIndex(HMONITOR monitor) {
  return reinterpret_cast<size_t>(monitor) - 1;
}
UINT FlutterDesktopGetDpiForMonitor(HMONITOR monitor) {
  return test_monitors.at(TestMonitorIndex(monitor)).dpi;
}
static HMONITOR TestMonitorFromRect(const RECT* rect, DWORD) {
  LONG best_area = -1;
  size_t best = 0;
  for (size_t i = 0; i < test_monitors.size(); ++i) {
    const RECT& work = test_monitors[i].work;
    const LONG width = std::max<LONG>(0, std::min(rect->right, work.right) -
                                           std::max(rect->left, work.left));
    const LONG height = std::max<LONG>(0, std::min(rect->bottom, work.bottom) -
                                            std::max(rect->top, work.top));
    if (width * height > best_area) { best_area = width * height; best = i; }
  }
  return reinterpret_cast<HMONITOR>(best + 1);
}
static HMONITOR TestMonitorFromPoint(POINT point, DWORD flags) {
  RECT rect{point.x, point.y, point.x + 1, point.y + 1};
  return TestMonitorFromRect(&rect, flags);
}
static BOOL TestGetMonitorInfoW(HMONITOR monitor, MONITORINFO* info) {
  if (!monitor) return FALSE;
  info->rcMonitor = test_monitors.at(TestMonitorIndex(monitor)).work;
  info->rcWork = info->rcMonitor;
  return TRUE;
}
static BOOL TestGetCursorPos(POINT* point) { *point = test_cursor; return TRUE; }
static LSTATUS TestRegOpenKeyExW(HKEY, LPCWSTR, DWORD, REGSAM, PHKEY key) {
  if (!test_has_registry) return ERROR_FILE_NOT_FOUND;
  *key = reinterpret_cast<HKEY>(1);
  return ERROR_SUCCESS;
}
static LSTATUS TestRegQueryValueExW(HKEY, LPCWSTR name, LPDWORD,
                                    LPDWORD type, LPBYTE data, LPDWORD size) {
  const auto value = test_values.find(name);
  if (value == test_values.end()) return ERROR_FILE_NOT_FOUND;
  *type = REG_DWORD;
  *size = sizeof(DWORD);
  *reinterpret_cast<DWORD*>(data) = value->second;
  return ERROR_SUCCESS;
}
static LSTATUS TestRegCloseKey(HKEY) { return ERROR_SUCCESS; }
static LSTATUS TestRegCreateKeyExW(HKEY, LPCWSTR, DWORD, LPWSTR, DWORD,
                                     REGSAM, LPSECURITY_ATTRIBUTES, PHKEY key,
                                     LPDWORD) {
  test_has_registry = true;
  *key = reinterpret_cast<HKEY>(1);
  return ERROR_SUCCESS;
}
static LSTATUS TestRegSetValueExW(HKEY, LPCWSTR name, DWORD, DWORD,
                                   const BYTE* data, DWORD) {
  test_values[name] = *reinterpret_cast<const DWORD*>(data);
  return ERROR_SUCCESS;
}

#define MonitorFromRect TestMonitorFromRect
#define MonitorFromPoint TestMonitorFromPoint
#define GetMonitorInfoW TestGetMonitorInfoW
#define GetCursorPos TestGetCursorPos
#define RegOpenKeyExW TestRegOpenKeyExW
#define RegQueryValueExW TestRegQueryValueExW
#define RegCloseKey TestRegCloseKey
#define RegCreateKeyExW TestRegCreateKeyExW
#define RegSetValueExW TestRegSetValueExW
#include "../../windows/runner/window_placement.cpp"

static void TestCheck(bool condition, const char* name) {
  ++test_checks;
  if (!condition) { std::printf("FAIL %s\n", name); std::exit(1); }
  std::printf("PASS %s\n", name);
}
static void TestReset(LONG width = 1920, LONG height = 1040, UINT dpi = 96) {
  test_monitors = {{{0, 0, width, height}, dpi}};
  test_cursor = {100, 100};
  test_values.clear();
  test_has_registry = false;
}
static void TestStore(RECT bounds, bool maximized = false) {
  window_placement::SavePlacement(bounds, maximized);
}
static auto TestResolve() {
  return window_placement::ResolveInitialPlacement(1080, 720, 400, 600);
}
int main() {
  TestReset();
  auto p = TestResolve();
  TestCheck(p.bounds.right-p.bounds.left == 1344 &&
             p.bounds.bottom-p.bounds.top == 728 && p.bounds.left == 288 &&
             !p.maximized, "first-launch-1080p");
  TestReset(3840, 2080);
  p = TestResolve();
  TestCheck(p.bounds.right-p.bounds.left == 1920 &&
             p.bounds.bottom-p.bounds.top == 1200, "4k-default-cap");
  TestReset(3840, 2080, 192);
  p = TestResolve();
  TestCheck(p.bounds.right-p.bounds.left == 2688 &&
             p.bounds.bottom-p.bounds.top == 1456, "4k-200-percent-dpi");
  TestReset(1366, 728);
  p = TestResolve();
  TestCheck(p.bounds.right-p.bounds.left == 960 &&
             p.bounds.bottom-p.bounds.top == 640 && p.bounds.left == 203 &&
             p.bounds.top == 44, "laptop-1366-adaptive-floor");
  TestReset();
  TestStore({200, 100, 1200, 800}, true);
  p = TestResolve();
  TestCheck(p.bounds.left == 200 && p.bounds.top == 100 && p.maximized,
             "stored-maximized-state");
  TestReset();
  TestStore({5000, 4000, 6000, 4700});
  p = TestResolve();
  TestCheck(p.bounds.left == 288, "disconnected-monitor-fallback");
  TestReset();
  TestStore({1840, 100, 2840, 800});
  p = TestResolve();
  TestCheck(p.bounds.left == 920 && p.bounds.right == 1920,
             "80-pixel-overlap-clamped");
  TestReset();
  TestStore({1841, 100, 2841, 800});
  p = TestResolve();
  TestCheck(p.bounds.left == 288, "79-pixel-overlap-fallback");
  TestReset();
  TestStore({100, 100, 300, 300});
  p = TestResolve();
  TestCheck(p.bounds.right-p.bounds.left == 400 &&
             p.bounds.bottom-p.bounds.top == 600, "minimum-saved-size");
  TestReset(320, 400);
  TestStore({0, 0, 400, 600});
  p = TestResolve();
  TestCheck(p.bounds.right == 320 && p.bounds.bottom == 400,
             "small-monitor-clamp");
  TestReset();
  test_monitors.push_back({{-1920, 0, 0, 1040}, 96});
  TestStore({-1500, 100, -500, 800});
  p = TestResolve();
  TestCheck(p.bounds.left == -1500 && p.bounds.right == -500,
             "negative-monitor-coordinates-roundtrip");
  TestReset();
  TestStore({100, 100, 1100, 800});
  test_values.erase(L"Height");
  p = TestResolve();
  TestCheck(p.bounds.left == 288, "incomplete-storage-fallback");
  TestReset();
  TestStore({100, 100, 1100, 800});
  test_values[L"Width"] = 32769;
  p = TestResolve();
  TestCheck(p.bounds.left == 288, "corrupt-width-fallback");
  TestReset();
  TestStore({100, 100, 100, 800});
  TestCheck(!test_has_registry, "empty-bounds-not-written");
  std::printf("PASS total=%d\n", test_checks);
  return 0;
}
