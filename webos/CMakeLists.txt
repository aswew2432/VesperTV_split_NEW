# VesperTV's LG TV (webOS) runner.
#
# The flutter-webOS SDK generates everything else under flutter/ephemeral
# (engine, runner_base, plugins, install rules); this file only includes the
# generated build graph. The project name is the executable's name and must
# match "main" in meta/appinfo.json.
cmake_minimum_required(VERSION 3.15)
project(nox_iptv LANGUAGES CXX)

include(${CMAKE_CURRENT_SOURCE_DIR}/flutter/ephemeral/webos_build.cmake)
