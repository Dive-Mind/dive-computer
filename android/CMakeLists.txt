# SPDX-License-Identifier: LGPL-2.1-or-later
# Copyright (C) 2026 DiveMind
# libdivecomputer, le pont C commun et le lien JNI, compilés en une bibliothèque séparée : libdivecomputer.so.
cmake_minimum_required(VERSION 3.18)
project(divecomputer C)

set(LIBDC ${CMAKE_CURRENT_SOURCE_DIR}/../vendor/libdivecomputer)
set(COMMON ${CMAKE_CURRENT_SOURCE_DIR}/../common)

file(GLOB LIBDC_SOURCES ${LIBDC}/src/*.c)
# Le transport série de Windows ne sert pas sur Android.
list(REMOVE_ITEM LIBDC_SOURCES ${LIBDC}/src/serial_win32.c)

add_library(divecomputer SHARED ${LIBDC_SOURCES} ${COMMON}/dc_bridge.c src/main/cpp/jni_bridge.c)
# common/include d'abord : il contient le version.h de libdivecomputer.
target_include_directories(divecomputer PRIVATE ${COMMON}/include ${LIBDC}/include ${LIBDC}/src ${COMMON})
# Les mêmes réglages que sur l'iPhone et pour l'essai sur Mac.
target_compile_definitions(divecomputer PRIVATE HAVE_PTHREAD_H=1 ENABLE_LOGGING=1)
target_compile_options(divecomputer PRIVATE -w)
target_link_libraries(divecomputer log)
