# DiveMind dive-computer module

Downloads dives from a dive computer over Bluetooth Low Energy, in the [DiveMind](https://dive-mind.com) app for iPhone
and Android, with [libdivecomputer](https://www.libdivecomputer.org).

*La version française est plus bas.*

## Licence

- **libdivecomputer** (`vendor/libdivecomputer`): Copyright © 2008-2025 Jef Driesen and other contributors, named in each
  file. GNU LGPL, version 2.1 or later.
- **The rest of this folder**: Copyright © 2026 DiveMind. GNU LGPL, version 2.1 or later.

This is free software, distributed WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS
FOR A PARTICULAR PURPOSE. The full text is in [LICENSE](LICENSE). The rest of the DiveMind app is not free software, but
its terms of use let you modify it for your own use and reverse engineer it to debug those modifications.

## What is in here

| Path | Content |
|---|---|
| `vendor/libdivecomputer` | libdivecomputer, **unmodified**: `src`, `include`, `COPYING`, `NEWS` and `README` of commit `2f47aea81f7400c4d6236fd25d5b2c1ffc92c0fc` |
| `common/include/libdivecomputer/version.h` | The file that libdivecomputer's `configure` would generate from `version.h.in` |
| `common/dc_bridge.c`, `.h` | The bridge: finds the model from its Bluetooth name, downloads the dives, turns each one into JSON |
| `ios/`, `DiveComputer.podspec` | Bluetooth on the iPhone (CoreBluetooth) and the Expo module, in Swift |
| `LibDiveComputer.podspec`, `with-dynamic-library.js` | Build libdivecomputer and the bridge as a separate library: `LibDiveComputer.framework` |
| `android/` | Bluetooth on Android, the Expo module in Kotlin, and `CMakeLists.txt`, which builds `libdivecomputer.so` |
| `tools/relink` | Build a modified library and put it into the app |
| `tools/mac` | A test tool for the Mac |

Each tag of this repository, such as `ios-1.2.0-35`, holds the exact sources of that version of the app.

## Use a modified library in the app (iPhone)

You need a Mac with Xcode and your own Apple account, which Apple requires to install an app outside the App Store.

1. **Get the compiled app**, without its signature: `DiveMind-iOS-<version>-<build>.ipa`, in the
   [releases](https://github.com/Dive-Mind/dive-computer/releases) of this repository. The copy from the App Store will
   not do: Apple encrypts it. We also send these files and the sources, free of charge, to anyone who asks at
   contact@dive-mind.com, for at least three years after each version was last distributed.
2. **Change the library**, then build it. Keep the functions of `common/dc_bridge.h`: the app calls them.

   ```sh
   sh tools/relink/build-ios.sh
   ```

3. **Get a provisioning profile.** In Xcode, create an empty iPhone app with an identifier of your own, such as
   `com.example.divemind`, and run it once on your iPhone. Xcode writes the profile to
   `~/Library/Developer/Xcode/UserData/Provisioning Profiles`.
4. **Replace the library and sign the app again.** `security find-identity -v -p codesigning` lists your identities.

   ```sh
   sh tools/relink/replace-ios.sh DiveMind-iOS-1.2.0-35.ipa \
     tools/relink/build/iphoneos/LibDiveComputer.framework DiveMind-modified.ipa \
     --identity "Apple Development: you@example.com (XXXXXXXXXX)" --profile your.mobileprovision
   ```

5. **Install it**: in Xcode, Window › Devices and Simulators, then drop the file on your iPhone.

The new app sits beside the one from the App Store, under your identifier. What Apple grants to an identifier does not
follow: notifications, and links that open the app.

## Use a modified library in the app (Android)

No version of the Android app with this library has been published yet. The library is a separate file there too:
`lib/<architecture>/libdivecomputer.so`, built by `android/CMakeLists.txt`.

---

# Module « ordinateur de plongée » de DiveMind

Télécharge en Bluetooth les plongées d'un ordinateur de plongée, dans l'app [DiveMind](https://dive-mind.com) pour
iPhone et Android, avec [libdivecomputer](https://www.libdivecomputer.org).

**Licence.** libdivecomputer : © 2008-2025 Jef Driesen et les autres contributeurs, nommés dans chaque fichier. Le reste
du dossier : © 2026 DiveMind. Tout est sous licence GNU LGPL, version 2.1 ou ultérieure, SANS AUCUNE GARANTIE (texte
complet dans [LICENSE](LICENSE)). Le reste de l'app n'est pas un logiciel libre, mais ses conditions d'utilisation
permettent de la modifier pour son propre usage et de procéder à l'ingénierie inverse nécessaire pour corriger ces
modifications.

**Contenu.** libdivecomputer est reprise **sans modification** du commit `2f47aea8` (18 décembre 2026, future version
0.10.0). Le reste relie la bibliothèque à l'app ; le tableau plus haut décrit chaque dossier. Chaque étiquette du dépôt,
par exemple `ios-1.2.0-35`, contient les sources exactes de cette version de l'app.

**Remplacer la bibliothèque sur iPhone.** Il faut un Mac avec Xcode et ton propre compte Apple.

1. Télécharge l'app compilée, sans signature, dans les
   [versions publiées](https://github.com/Dive-Mind/dive-computer/releases) de ce dépôt. La copie de l'App Store ne
   convient pas : Apple la chiffre. Nous envoyons aussi ces fichiers et les sources, gratuitement, à toute personne qui
   les demande à contact@dive-mind.com, pendant au moins trois ans après la dernière distribution de chaque version.
2. Modifie la bibliothèque en gardant les fonctions de `common/dc_bridge.h`, puis lance `sh tools/relink/build-ios.sh`.
3. Dans Xcode, crée une app vide avec un identifiant à toi et lance-la une fois sur ton iPhone : Xcode écrit le profil
   dans `~/Library/Developer/Xcode/UserData/Provisioning Profiles`.
4. Lance `tools/relink/replace-ios.sh` comme dans l'exemple plus haut : il remplace la bibliothèque et signe l'app.
5. Installe le résultat depuis Xcode : Window › Devices and Simulators.

L'app modifiée s'installe à côté de celle de l'App Store. Les notifications et les liens qui ouvrent l'app ne suivent
pas : Apple les accorde à un identifiant précis.

**Android.** Aucune version publiée de l'app Android ne contient encore cette bibliothèque.
