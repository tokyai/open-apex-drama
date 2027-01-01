#pragma once

#include <windows.h>

// 逻辑检查使用内存中的显示器数据，不依赖真实 Flutter 引擎。
UINT FlutterDesktopGetDpiForMonitor(HMONITOR monitor);
