#ifndef RUNNER_WINDOW_PLACEMENT_H_
#define RUNNER_WINDOW_PLACEMENT_H_

#include <windows.h>

// 主窗口首次启动时按显示器可用区域居中，之后恢复保存的大小、位置和最大化状态。
// 保存位置所在的显示器已移除时，重新选择当前显示器上的合适位置。
namespace window_placement {

struct InitialPlacement {
  // 屏幕物理坐标，直接用于 CreateWindowEx。
  RECT bounds;
  bool maximized;
};

// 只记录普通窗口，跳过最小化、最大化和全屏切换过程。
bool CanTrackNormalBounds(HWND hwnd);

// 默认逻辑尺寸为 1080×720，最小逻辑尺寸与 SetMinimumSize 的 400×600 一致。
InitialPlacement ResolveInitialPlacement(int default_logical_width,
                                         int default_logical_height,
                                         int min_logical_width,
                                         int min_logical_height);

// 保存普通窗口的位置和最大化标记；窗口区域为空时跳过。
void SavePlacement(const RECT& normal_bounds, bool maximized);

}  // namespace window_placement

#endif  // RUNNER_WINDOW_PLACEMENT_H_
