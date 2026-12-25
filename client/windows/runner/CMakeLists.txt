cmake_minimum_required(VERSION 3.14)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME} WIN32
  "device_services.cpp"
  "tray.cpp"
  "flutter_window.cpp"
  "main.cpp"
  "utils.cpp"
  "win32_window.cpp"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
  "Runner.rc"
  "runner.exe.manifest"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})
set_source_files_properties("tray.cpp" PROPERTIES COMPILE_OPTIONS "/utf-8")
target_link_libraries(${BINARY_NAME} PRIVATE shell32)

# Add preprocessor definitions for the build version.
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION=\"${FLUTTER_VERSION}\"")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MAJOR=${FLUTTER_VERSION_MAJOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MINOR=${FLUTTER_VERSION_MINOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_PATCH=${FLUTTER_VERSION_PATCH}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_BUILD=${FLUTTER_VERSION_BUILD}")

# Disable Windows macros that collide with C++ standard library functions.
target_compile_definitions(${BINARY_NAME} PRIVATE "NOMINMAX")

# Add dependency libraries and include directories. Add any application-specific
# dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter flutter_wrapper_app)
target_link_libraries(${BINARY_NAME} PRIVATE "dwmapi.lib")
include(FetchContent)
FetchContent_Declare(webview2
  URL https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/1.0.2903.40/microsoft.web.webview2.1.0.2903.40.nupkg
  URL_HASH SHA256=ef128016dd1e51c59178c827ed5b8aa3322c57afa8675d930f8109505542ad74
)
FetchContent_MakeAvailable(webview2)
set(webview_native "${webview2_SOURCE_DIR}/build/native")
target_include_directories(${BINARY_NAME} SYSTEM PRIVATE "${webview_native}/include")
target_link_libraries(${BINARY_NAME} PRIVATE
  "${webview_native}/x64/WebView2LoaderStatic.lib" bcrypt advapi32 ole32 oleaut32 shlwapi version)
target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)

# A separate process can replace the running Flutter executable and its DLLs
# once the window has closed. Use the framework compiler shipped with Windows.
file(TO_NATIVE_PATH "${CMAKE_CURRENT_SOURCE_DIR}/../updater/Apply.cs" update_source)
file(TO_NATIVE_PATH "${CMAKE_CURRENT_SOURCE_DIR}/runner.exe.manifest" update_manifest)
add_custom_target(kitchentable_updater ALL
  COMMAND "$ENV{SystemRoot}/Microsoft.NET/Framework64/v4.0.30319/csc.exe"
    /nologo /target:winexe /platform:x64 /optimize+ /codepage:65001
    /reference:System.IO.Compression.dll
    "/win32manifest:${update_manifest}"
    "/out:KitchenTable.Apply.exe" "${update_source}"
  WORKING_DIRECTORY "$<TARGET_FILE_DIR:${BINARY_NAME}>"
  VERBATIM)
add_dependencies(kitchentable_updater ${BINARY_NAME})
