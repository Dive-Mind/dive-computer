// SPDX-License-Identifier: LGPL-2.1-or-later
// Copyright (C) 2026 DiveMind
// Recherche des ordinateurs de plongée et connexion, avec CoreBluetooth.
// Licence LGPL 2.1, comme libdivecomputer.

import CoreBluetooth
import Foundation
#if canImport(LibDiveComputer) // l'outil d'essai sur Mac inclut le pont autrement
import LibDiveComputer
#endif

/// Un échec, avec le code que l'app JavaScript sait expliquer au plongeur.
struct DiveComputerError: Error {
  let code: String
  let message: String

  static func bluetoothOff() -> DiveComputerError {
    DiveComputerError(code: "BLUETOOTH_OFF", message: "Le Bluetooth est éteint")
  }
  static func permissionDenied() -> DiveComputerError {
    DiveComputerError(code: "PERMISSION_DENIED", message: "Bluetooth non autorisé")
  }
  static func connectionFailed(_ message: String) -> DiveComputerError {
    DiveComputerError(code: "CONNECTION_FAILED", message: message)
  }
}

/// Ce que le téléchargement signale à l'app.
struct DownloadEvents {
  let onProgress: (UInt32, UInt32) -> Void
  let onDive: (String) -> Void
  let onDeviceInfo: (UInt32, UInt32, UInt32) -> Void
}

/// Les modèles libdivecomputer qui correspondent à un nom Bluetooth.
private func models(forName name: String) -> [[String: String]] {
  guard let json = dcb_match_ble_name(name) else { return [] }
  defer { dcb_free(json) }
  let data = Data(String(cString: json).utf8)
  return (try? JSONSerialization.jsonObject(with: data) as? [[String: String]]) ?? []
}

final class BluetoothCentral: NSObject, CBCentralManagerDelegate {
  /// Tout CoreBluetooth passe par cette file ; le téléchargement, lui, tourne à part.
  private let queue = DispatchQueue(label: "divemind.dive-computer.bluetooth")
  private var manager: CBCentralManager!
  private var peripherals: [UUID: CBPeripheral] = [:]
  private var whenReady: [(DiveComputerError?) -> Void] = []
  private var onFound: (([String: Any]) -> Void)?
  private var link: BleLink?
  /// Pour un diagnostic : chaque appareil nommé vu pendant la recherche, reconnu ou non.
  var onAnyDevice: ((String, Int) -> Void)?

  override init() {
    super.init()
    manager = CBCentralManager(delegate: self, queue: queue)
  }

  // MARK: État du Bluetooth

  /// Attend que le Bluetooth soit prêt, ou dit pourquoi il ne l'est pas.
  private func ready(_ action: @escaping (DiveComputerError?) -> Void) {
    switch manager.state {
    case .poweredOn: action(nil)
    case .poweredOff, .unsupported: action(.bluetoothOff())
    case .unauthorized: action(.permissionDenied())
    default: whenReady.append(action)  // .unknown, .resetting : la réponse arrive dans centralManagerDidUpdateState
    }
  }

  func centralManagerDidUpdateState(_ central: CBCentralManager) {
    guard central.state != .unknown, central.state != .resetting else { return }
    let waiting = whenReady
    whenReady = []
    waiting.forEach { action in ready(action) }
    if central.state != .poweredOn {
      link?.fail(.bluetoothOff())
    }
  }

  // MARK: Recherche

  func startScan(onFound: @escaping ([String: Any]) -> Void, completion: @escaping (DiveComputerError?) -> Void) {
    queue.async {
      self.ready { error in
        if let error {
          completion(error)
          return
        }
        self.onFound = onFound
        // Un ordinateur déjà relié au téléphone (appairé avec l'app de sa marque) ne s'annonce plus :
        // la recherche ne le verrait pas, l'iPhone sait nous le donner.
        self.manager.retrieveConnectedPeripherals(withServices: knownServices).forEach {
          self.found($0, name: $0.name ?? "", rssi: nil)
        }
        self.manager.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        completion(nil)
      }
    }
  }

  func stopScan() {
    queue.async {
      self.onFound = nil
      if self.manager.isScanning {
        self.manager.stopScan()
      }
    }
  }

  func centralManager(
    _ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
    advertisementData: [String: Any], rssi RSSI: NSNumber
  ) {
    let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
    found(peripheral, name: name, rssi: RSSI.intValue)
  }

  /// Signale l'appareil à l'app si son nom est celui d'un ordinateur de plongée.
  private func found(_ peripheral: CBPeripheral, name: String, rssi: Int?) {
    guard !name.isEmpty else { return }
    onAnyDevice?(name, rssi ?? 0)
    let matching = models(forName: name)
    guard !matching.isEmpty else { return }
    peripherals[peripheral.identifier] = peripheral
    var device: [String: Any] = ["id": peripheral.identifier.uuidString, "name": name, "models": matching]
    if let rssi { device["rssi"] = rssi }
    onFound?(device)
  }

  // MARK: Téléchargement

  func download(
    deviceId: String, vendor: String, product: String, fingerprint: String?, events: DownloadEvents,
    completion: @escaping (Result<Bool, DiveComputerError>) -> Void
  ) {
    queue.async {
      self.ready { error in
        if let error {
          completion(.failure(error))
          return
        }
        if self.manager.isScanning {
          self.manager.stopScan()
        }
        guard let uuid = UUID(uuidString: deviceId),
          let peripheral = self.peripherals[uuid] ?? self.manager.retrievePeripherals(withIdentifiers: [uuid]).first
        else {
          completion(.failure(.connectionFailed("Appareil introuvable")))
          return
        }
        let link = BleLink(peripheral: peripheral, manager: self.manager, queue: self.queue)
        self.link = link
        link.open { opened in
          if case .failure(let error) = opened {
            self.link = nil
            completion(link.isCancelled ? .success(true) : .failure(error))
            return
          }
          // libdivecomputer attend les réponses de l'appareil : on ne bloque pas la file Bluetooth.
          DispatchQueue.global(qos: .userInitiated).async {
            let outcome = link.download(vendor: vendor, product: product, fingerprint: fingerprint, events: events)
            self.queue.async {
              link.close()
              self.link = nil
              completion(outcome)
            }
          }
        }
      }
    }
  }

  func cancelDownload() {
    queue.async { self.link?.cancel() }
  }

  // MARK: Connexion (transmise au lien en cours)

  func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
    link?.didConnect()
  }

  func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
    BleLink.log?("connexion refusée : \(error?.localizedDescription ?? "sans détail")")
    link?.fail(.connectionFailed(error?.localizedDescription ?? "Connexion impossible"))
  }

  func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
    BleLink.log?("déconnecté : \(error?.localizedDescription ?? "normalement")")
    link?.didDisconnect()
  }
}
