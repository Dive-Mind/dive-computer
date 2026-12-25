// SPDX-License-Identifier: LGPL-2.1-or-later
// Copyright (C) 2026 DiveMind
// Outil d'essai sur Mac : cherche les ordinateurs de plongée, puis télécharge les plongées du premier trouvé.
import CoreBluetooth
import Foundation

// Les messages s'affichent au fur et à mesure, même redirigés vers un fichier.
setvbuf(stdout, nil, _IOLBF, 0)
let central = BluetoothCentral()
var found: [[String: Any]] = []
let arguments = Array(CommandLine.arguments.dropFirst())
// « --tous » : affiche aussi les appareils Bluetooth non reconnus, pour un diagnostic.
let showAll = arguments.contains("--tous")
let wantedName = arguments.first { !$0.hasPrefix("--") }
var seen = Set<String>()
BleLink.log = { message in print("  · \(message)") }
if showAll {
  central.onAnyDevice = { name, rssi in
    if seen.insert(name).inserted { print("  vu : « \(name) » (signal \(rssi))") }
  }
}

print("Recherche des ordinateurs de plongée pendant 60 secondes…")
central.startScan(onFound: { device in
  found.append(device)
  print("Trouvé : \(device["name"] ?? "?") → \(device["models"] ?? "")")
}, completion: { error in
  if let error { print("Échec : \(error.code) \(error.message)"); exit(1) }
})

DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
  central.stopScan()
  guard let device = found.first(where: { wantedName == nil || ($0["name"] as? String)?.contains(wantedName!) == true }),
        let models = device["models"] as? [[String: String]],
        // Le modèle dont le nom figure dans le nom Bluetooth (« Suunto D5 … » → D5), comme dans l'app.
        let model = models.filter({ (device["name"] as? String ?? "").localizedCaseInsensitiveContains($0["product"] ?? "") })
          .max(by: { ($0["product"] ?? "").count < ($1["product"] ?? "").count }) ?? models.first else {
    print("Aucun ordinateur de plongée trouvé."); exit(0)
  }
  print("Téléchargement depuis \(device["name"]!) (\(model["vendor"]!) \(model["product"]!))…")
  var count = 0
  let events = DownloadEvents(
    onProgress: { current, maximum in if maximum > 0 { print(String(format: "  %.0f %%", Double(current) * 100 / Double(maximum))) } },
    onDive: { json in count += 1; print("  plongée \(count) : \(json.prefix(160))…") },
    onDeviceInfo: { model, firmware, serial in print("  appareil : modèle \(model), version \(firmware), série \(serial)") })
  central.download(deviceId: device["id"] as! String, vendor: model["vendor"]!, product: model["product"]!, fingerprint: nil, events: events) { result in
    switch result {
    case .success: print("Terminé : \(count) plongées reçues.")
    case .failure(let error): print("Échec : \(error.code) \(error.message)")
    }
    exit(0)
  }
}
RunLoop.main.run()
