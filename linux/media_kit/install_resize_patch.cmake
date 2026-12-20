# Keep the locked Flutter plugin cache untouched. Build a patched local copy of
# this one plugin while keeping the generated registry and all other plugins.
function(animewitcher_stage_media_kit_video output)
  find_package(Git REQUIRED)
  set(plugin_root "${CMAKE_CURRENT_SOURCE_DIR}/flutter/ephemeral/.plugin_symlinks/media_kit_video")
  file(STRINGS "${plugin_root}/pubspec.yaml" version REGEX "^version:")
  if(NOT version MATCHES "^version:[ ]*2[.]0[.]1[ ]*$")
    message(FATAL_ERROR "The Linux resize patch requires media_kit_video 2.0.1")
  endif()
  set(patch "${CMAKE_CURRENT_SOURCE_DIR}/media_kit/resize_continuity.patch")
  set(stage "${CMAKE_CURRENT_BINARY_DIR}/animewitcher_media_kit_video")
  set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${patch}")
  file(COPY "${plugin_root}/linux/" DESTINATION "${stage}")
  # The patch uses zero context so the nesting stays whitespace-clean.
  # Pin the complete source files too: a locally modified 2.0.1 must fail.
  set(locked_sources
    include/media_kit_video/video_output.h
    texture_gl.cc
    texture_sw.cc
    video_output.cc
    video_output_manager.cc)
  set(locked_hashes
    2129858e940db1ecd93dabd527f9caf0e544311901dfa4dab61ddd5e482bedd1
    c436fcf8d7aeff4b69a4c15875b6ab82dcf6ffe0aa3c308e268db75f2a33a59c
    d723dc52b49de263c56aef04b3c78fb467a40dfbdb69ea3d61d4594f7e22607b
    703825b5d2fa293277c3af9597bfad07cd3822c6d0e470f18c77fc018589e327
    30dc74a8b5c4ec2f4a1b25288285dc10326b300828bca7861f22cf4261d157b0)
  set(index 0)
  foreach(source IN LISTS locked_sources)
    list(GET locked_hashes "${index}" expected)
    math(EXPR index "${index} + 1")
    set(upstream "${plugin_root}/linux/${source}")
    file(SHA256 "${upstream}" actual)
    if(NOT actual STREQUAL expected)
      message(FATAL_ERROR "Unexpected Linux MediaKit source: ${source}")
    endif()
    # Reset these files even if the build was configured and patched earlier.
    file(READ "${upstream}" content)
    file(WRITE "${stage}/${source}" "${content}")
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${upstream}")
  endforeach()
  execute_process(
    COMMAND "${CMAKE_COMMAND}" -E env "GIT_CEILING_DIRECTORIES=${CMAKE_CURRENT_BINARY_DIR}"
            "${GIT_EXECUTABLE}" apply --unidiff-zero --whitespace=nowarn "${patch}"
    WORKING_DIRECTORY "${stage}"
    RESULT_VARIABLE status ERROR_VARIABLE error)
  if(NOT status EQUAL 0)
    message(FATAL_ERROR "Linux MediaKit resize patch failed: ${error}")
  endif()

  file(READ "${stage}/video_output.cc" patched_output)
  if(NOT patched_output MATCHES "video_output_render_software")
    message(FATAL_ERROR "Linux MediaKit resize patch was not applied")
  endif()

  # Flutter still generates/registers the original plugin name.
  set(generated "${CMAKE_CURRENT_SOURCE_DIR}/flutter/generated_plugins.cmake")
  set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${generated}")
  file(READ "${generated}" rules)
  set(original [=[add_subdirectory(flutter/ephemeral/.plugin_symlinks/${plugin}/linux plugins/${plugin})]=])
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
