cmake_minimum_required(VERSION 3.22.1)
project(socialsave_video LANGUAGES CXX)
add_library(socialsave_video SHARED video.cpp)
target_compile_features(socialsave_video PRIVATE cxx_std_17)
target_compile_options(socialsave_video PRIVATE -Wall -Wextra -Werror -fvisibility=hidden)
target_link_libraries(socialsave_video PRIVATE GLESv2)

target_sources(socialsave_video PRIVATE cadence_test.cpp)
