# SPDX-License-Identifier: AGPL-3.0-only
# QuatriqEngine.framework: OrcaSlicer's libslic3r (the OrcaCore package) and our bridge, exporting only quatriq_*.
# tools/build-engine.sh drives it.
cmake_minimum_required(VERSION 3.24)
project(QuatriqEngine LANGUAGES C CXX)
set(QUATRIQ_ORCA_VERSION "2.5.4")
find_package(OrcaCore CONFIG REQUIRED)

function(quatriq_setup target)
    target_compile_definitions(${target} PRIVATE QUATRIQ_ORCA_VERSION="${QUATRIQ_ORCA_VERSION}")
    target_include_directories(${target} PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
    target_link_libraries(${target} PRIVATE OrcaCore::libslic3r)
    set_target_properties(${target} PROPERTIES CXX_STANDARD 17 CXX_VISIBILITY_PRESET hidden VISIBILITY_INLINES_HIDDEN ON)
    target_link_options(${target} PRIVATE "LINKER:-dead_strip" "LINKER:-dead_strip_dylibs" "LINKER:-no_warn_duplicate_libraries")
endfunction()

add_library(QuatriqEngine SHARED quatriq_engine.cpp quatriq_engine.h)
quatriq_setup(QuatriqEngine)
target_link_options(QuatriqEngine PRIVATE "LINKER:-exported_symbol,_quatriq_slice" "LINKER:-exported_symbol,_quatriq_engine_version" "LINKER:-exported_symbol,_quatriq_settings" "LINKER:-exported_symbol,_quatriq_free" "LINKER:-exported_symbol,_quatriq_orient")
set_target_properties(QuatriqEngine PROPERTIES FRAMEWORK ON PUBLIC_HEADER quatriq_engine.h
    MACOSX_FRAMEWORK_IDENTIFIER com.brianmayes.quatriq.engine MACOSX_FRAMEWORK_SHORT_VERSION_STRING "${QUATRIQ_ORCA_VERSION}"
    MACOSX_FRAMEWORK_BUNDLE_VERSION 1 INSTALL_NAME_DIR "@rpath" BUILD_WITH_INSTALL_NAME_DIR ON)
set(_f "$<TARGET_BUNDLE_CONTENT_DIR:QuatriqEngine>")
add_custom_command(TARGET QuatriqEngine POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E make_directory "${_f}/Modules"
    COMMAND ${CMAKE_COMMAND} -E copy "${CMAKE_CURRENT_SOURCE_DIR}/module.modulemap" "${_f}/Modules/module.modulemap"
    COMMAND ${CMAKE_COMMAND} -E copy "${CMAKE_CURRENT_SOURCE_DIR}/PrivacyInfo.xcprivacy" "${_f}/PrivacyInfo.xcprivacy"
    # The App Store turns away a framework that doesn't say which iOS it needs.
    COMMAND plutil -replace MinimumOSVersion -string "${CMAKE_OSX_DEPLOYMENT_TARGET}" "${_f}/Info.plist"
    COMMAND xcrun dsymutil "$<TARGET_FILE:QuatriqEngine>" -o "${CMAKE_BINARY_DIR}/QuatriqEngine.framework.dSYM"
    COMMAND xcrun strip -x "$<TARGET_FILE:QuatriqEngine>" VERBATIM)
