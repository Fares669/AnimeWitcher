# Keep the locked Flutter plugin cache untouched. Build a patched local copy of
# this one plugin while keeping the generated registry and all other plugins.
function(animewitcher_stage_media_kit_video output)
  find_package(Git REQUIRED)
  set(plugin_root "${CMAKE_CURRENT_SOURCE_DIR}/flutter/ephemeral/.plugin_symlinks/media_kit_video")
  file(STRINGS "${plugin_root}/pubspec.yaml" version REGEX "^version:")
  if(NOT version MATCHES "^version:[ ]*2[.]0[.]1[ ]*$")
    message(FATAL_ERROR "The Windows resize patch requires media_kit_video 2.0.1")
  endif()
  set(patch "${CMAKE_CURRENT_SOURCE_DIR}/media_kit/resize_continuity.patch")
  set(stage "${CMAKE_CURRENT_BINARY_DIR}/animewitcher_media_kit_video")
  set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${patch}")
  file(COPY "${plugin_root}/windows/" DESTINATION "${stage}")
  foreach(source angle_surface_manager.cc angle_surface_manager.h video_output.cc video_output.h)
    # Reset these files even if the build was configured and patched earlier.
    file(READ "${plugin_root}/windows/${source}" content)
    file(WRITE "${stage}/${source}" "${content}")
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
                 "${plugin_root}/windows/${source}")
  endforeach()
  execute_process(
    COMMAND "${CMAKE_COMMAND}" -E env "GIT_CEILING_DIRECTORIES=${CMAKE_CURRENT_BINARY_DIR}"
            "${GIT_EXECUTABLE}" apply --whitespace=nowarn "${patch}"
    WORKING_DIRECTORY "${stage}"
    RESULT_VARIABLE status ERROR_VARIABLE error)
  if(NOT status EQUAL 0)
    message(FATAL_ERROR "Windows MediaKit resize patch failed: ${error}")
  endif()

  file(READ "${stage}/video_output.cc" patched_output)
  if(NOT patched_output MATCHES "VideoOutput::RegisterTexture")
    message(FATAL_ERROR "Windows MediaKit resize patch was not applied")
  endif()

  # Flutter still generates/registers the original plugin name.
  set(generated "${CMAKE_CURRENT_SOURCE_DIR}/flutter/generated_plugins.cmake")
  set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${generated}")
  file(READ "${generated}" rules)
  set(original [=[add_subdirectory(flutter/ephemeral/.plugin_symlinks/${plugin}/windows plugins/${plugin})]=])
  string(FIND "${rules}" "${original}" found)
  if(found EQUAL -1)
    message(FATAL_ERROR "Flutter plugin build rules changed; review MediaKit staging")
  endif()
  set(replacement "if(plugin STREQUAL \"media_kit_video\")\n    add_subdirectory(\"${stage}\" plugins/media_kit_video)\n  else()\n    ${original}\n  endif()")
  string(REPLACE "${original}" "${replacement}" rules "${rules}")
  set(staged_rules "${CMAKE_CURRENT_BINARY_DIR}/animewitcher_flutter_plugins.cmake")
  file(WRITE "${staged_rules}" "${rules}")
  set("${output}" "${staged_rules}" PARENT_SCOPE)
endfunction()
