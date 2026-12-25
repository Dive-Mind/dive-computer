# SPDX-License-Identifier: LGPL-2.1-or-later
# Copyright (C) 2026 DiveMind
# Module « DiveComputer » pour l'iPhone : le Bluetooth (CoreBluetooth) et le module Expo.
# libdivecomputer et le pont C sont à part, dans LibDiveComputer.podspec.
# Licence LGPL 2.1, comme libdivecomputer (voir LICENSE et README.md).

Pod::Spec.new do |s|
  s.name           = 'DiveComputer'
  s.version        = '0.1.0'
  s.summary        = "Téléchargement des plongées d'un ordinateur de plongée en Bluetooth, avec libdivecomputer."
  s.license        = { :type => 'LGPL-2.1', :file => 'LICENSE' }
  s.author         = 'DiveMind'
  s.homepage       = 'https://www.libdivecomputer.org'
  s.platforms      = { :ios => '16.4' }
  s.swift_version  = '5.9'
  s.source         = { :path => '.' }
  s.static_framework = true

  s.dependency 'ExpoModulesCore'
  s.dependency 'LibDiveComputer'
  s.frameworks = 'CoreBluetooth'

  s.source_files = 'ios/**/*.swift'

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'SWIFT_COMPILATION_MODE' => 'wholemodule',
  }
end
