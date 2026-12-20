cmake_minimum_required(VERSION 3.22.1)
project(jotfinch_arch LANGUAGES C)

if(NOT ANDROID OR NOT ANDROID_ABI STREQUAL "arm64-v8a")
    message(FATAL_ERROR "Jotfinch only supports Android arm64-v8a")
endif()

add_library(jotfinch_arch SHARED architecture.c)
target_compile_features(jotfinch_arch PRIVATE c_std_11)
target_compile_options(jotfinch_arch PRIVATE -Wall -Wextra -Werror -fvisibility=hidden)
target_link_options(jotfinch_arch PRIVATE "-Wl,-z,max-page-size=16384" "-Wl,-z,common-page-size=16384")
