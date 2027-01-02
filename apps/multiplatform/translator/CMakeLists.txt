cmake_minimum_required(VERSION 3.18.1)

project(simplex_translator LANGUAGES C CXX)

set(TRANSLATE_KIT_DIR "" CACHE PATH "translate-kit sources with the engine submodules and patches")
if(TRANSLATE_KIT_DIR STREQUAL "")
    message(FATAL_ERROR "TRANSLATE_KIT_DIR is required")
endif()

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(TRANSLATEKIT_WITH_ENGINE ON CACHE BOOL "" FORCE)

add_subdirectory(${TRANSLATE_KIT_DIR}/core translate-kit)

add_executable(simplex-translator main.cpp)
target_link_libraries(simplex-translator PRIVATE translatekit_core)
