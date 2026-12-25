# SPDX-License-Identifier: LGPL-2.1-or-later
# Copyright (C) 2026 DiveMind
# libdivecomputer et le pont C commun, pour l'iPhone. Licence LGPL 2.1 (voir LICENSE et README.md).
#
# Un pod à part, livré comme framework dynamique (LibDiveComputer.framework dans l'app), pour qu'on puisse remplacer
# la bibliothèque sans l'app : la LGPL le demande. C'est with-dynamic-library.js qui le rend dynamique.

Pod::Spec.new do |s|
  s.name           = 'LibDiveComputer'
  s.version        = '0.10.0'
  s.summary        = 'libdivecomputer, avec le pont C de DiveMind.'
  s.license        = { :type => 'LGPL-2.1', :file => 'LICENSE' }
  s.author         = 'Jef Driesen, DiveMind'
  s.homepage       = 'https://www.libdivecomputer.org'
  s.platforms      = { :ios => '16.4' }
  s.source         = { :path => '.' }

  s.source_files = [
    'common/dc_bridge.{h,c}',
    'vendor/libdivecomputer/src/*.c',
  ]
  # Le transport série de Windows ne sert pas sur l'iPhone.
  s.exclude_files = 'vendor/libdivecomputer/src/serial_win32.c'
  s.public_header_files = 'common/dc_bridge.h'
  s.preserve_paths = [
    'common/include/**/*.h',
    'vendor/libdivecomputer/include/**/*.h',
    'vendor/libdivecomputer/src/*.h',
  ]

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    # Les mêmes réglages que pour l'essai sur Mac : sans « configure », seuls ces deux-là comptent.
    'GCC_PREPROCESSOR_DEFINITIONS' => '$(inherited) HAVE_PTHREAD_H=1 ENABLE_LOGGING=1',
    # common/include d'abord : il contient le version.h de libdivecomputer.
    'HEADER_SEARCH_PATHS' => '$(inherited) "${PODS_TARGET_SRCROOT}/common/include" "${PODS_TARGET_SRCROOT}/vendor/libdivecomputer/include" "${PODS_TARGET_SRCROOT}/vendor/libdivecomputer/src"',
  }
end
