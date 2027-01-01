cmake_minimum_required(VERSION 3.14)
project(window_placement_tests LANGUAGES CXX)

# 使用 Flutter 已准备好的 Windows 引擎，独立运行原生窗口回归检查。
get_filename_component(APP_ROOT "../.." ABSOLUTE)
set(FLUTTER_ENGINE "${APP_ROOT}/windows/flutter/ephemeral")
add_executable(window_placement_test
  window_placement_test.cpp
  "${APP_ROOT}/windows/runner/window_placement.cpp"
)
target_compile_features(window_placement_test PRIVATE cxx_std_17)
target_compile_options(window_placement_test PRIVATE /W4 /WX /utf-8 /EHsc)
target_compile_definitions(window_placement_test PRIVATE UNICODE _UNICODE NOMINMAX)
target_include_directories(window_placement_test PRIVATE
  "${APP_ROOT}/windows/runner" "${FLUTTER_ENGINE}"
)
target_link_libraries(window_placement_test PRIVATE
  "${FLUTTER_ENGINE}/flutter_windows.dll.lib" user32 advapi32
)
add_custom_command(TARGET window_placement_test POST_BUILD
  COMMAND ${CMAKE_COMMAND} -E copy_if_different
    "${FLUTTER_ENGINE}/flutter_windows.dll" "$<TARGET_FILE_DIR:window_placement_test>"
)
enable_testing()
add_test(NAME window_placement COMMAND window_placement_test)

# 显示器切换、缩放和保存恢复逻辑只使用模拟状态，不改用户的系统设置。
add_executable(window_placement_logic_test window_placement_logic_test.cpp)
target_compile_features(window_placement_logic_test PRIVATE cxx_std_17)
target_compile_options(window_placement_logic_test PRIVATE /W4 /WX /utf-8 /EHsc)
target_compile_definitions(window_placement_logic_test PRIVATE UNICODE _UNICODE NOMINMAX)
target_include_directories(window_placement_logic_test PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/stubs")
target_link_libraries(window_placement_logic_test PRIVATE user32)
add_test(NAME window_placement_logic COMMAND window_placement_logic_test)
