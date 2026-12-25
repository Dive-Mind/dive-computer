// SPDX-License-Identifier: LGPL-2.1-or-later
// Copyright (C) 2026 DiveMind
// Livre libdivecomputer à part de l'app sur iPhone, comme framework dynamique (LGPL 2.1, voir README.md).
//
// Expo compile tous les pods dans l'app. Un framework dynamique pour tous (`useFrameworks`) toucherait chaque
// bibliothèque native : on ne change que celle-ci, dans le Podfile qu'Expo génère.
//
// En JavaScript : app.config.ts le charge par `require`, sans regroupement des imports.

const { withPodfile } = require('expo/config-plugins');

const HOOK = `  # libdivecomputer : bibliothèque séparée de l'app (modules/dive-computer/with-dynamic-library.js).
  pre_install do |installer|
    library = installer.pod_targets.select { |target| target.name == 'LibDiveComputer' }
    raise 'LibDiveComputer introuvable : la licence LGPL demande de la livrer à part' if library.empty?
    library.each do |target|
      def target.build_type
        Pod::BuildType.dynamic_framework
      end
    end
  end

`;

/** @param {string} podfile */
function addDynamicLibrary(podfile) {
  if (podfile.includes(HOOK)) return podfile;
  // CocoaPods n'accepte qu'un seul « pre_install » : mieux vaut arrêter le build que d'en perdre un.
  if (/^\s*pre_install do/m.test(podfile)) throw new Error('The Podfile already has a pre_install hook');
  const anchor = /^ {2}post_install do \|installer\|$/m;
  if (!anchor.test(podfile)) throw new Error('No post_install hook in the Podfile: LibDiveComputer would be linked into the app');
  return podfile.replace(anchor, (line) => HOOK + line);
}

/** @type {import('expo/config-plugins').ConfigPlugin} */
const withDynamicLibrary = (config) =>
  withPodfile(config, (mod) => {
    mod.modResults.contents = addDynamicLibrary(mod.modResults.contents);
    return mod;
  });

module.exports = { addDynamicLibrary, withDynamicLibrary };
