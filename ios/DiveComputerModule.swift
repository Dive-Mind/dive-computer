// SPDX-License-Identifier: LGPL-2.1-or-later
// Copyright (C) 2026 DiveMind
// Module « DiveComputer » : ce que l'app JavaScript peut demander sur l'iPhone.
// Licence LGPL 2.1, comme libdivecomputer.

import ExpoModulesCore
import LibDiveComputer

public class DiveComputerModule: Module {
  /// Créé à la première recherche seulement : c'est sa création qui demande l'autorisation Bluetooth au plongeur.
  private var startedCentral: BluetoothCentral?
  private var central: BluetoothCentral {
    if let startedCentral { return startedCentral }
    let created = BluetoothCentral()
    startedCentral = created
    return created
  }

  public func definition() -> ModuleDefinition {
    Name("DiveComputer")

    Events("onDeviceFound", "onProgress", "onDive", "onDeviceInfo")

    Function("libraryVersion") {
      String(cString: dcb_version())
    }

    Function("supportedModels") { () -> String in
      guard let json = dcb_ble_models() else { return "[]" }
      defer { dcb_free(json) }
      return String(cString: json)
    }

    AsyncFunction("startScan") { (promise: Promise) in
      self.central.startScan(
        onFound: { [weak self] device in
          self?.sendEvent("onDeviceFound", device)
        },
        completion: { error in
          if let error {
            promise.reject(error.code, error.message)
          } else {
            promise.resolve(nil)
          }
        })
    }

    Function("stopScan") {
      self.startedCentral?.stopScan()
    }

    AsyncFunction("download") {
      (deviceId: String, vendor: String, product: String, fingerprint: String?, promise: Promise) in
      let events = DownloadEvents(
        onProgress: { [weak self] current, maximum in
          self?.sendEvent("onProgress", ["current": current, "maximum": maximum])
        },
        onDive: { [weak self] json in
          self?.sendEvent("onDive", ["json": json])
        },
        onDeviceInfo: { [weak self] model, firmware, serial in
          self?.sendEvent("onDeviceInfo", ["model": model, "firmware": firmware, "serial": serial])
        })
      self.central.download(
        deviceId: deviceId, vendor: vendor, product: product, fingerprint: fingerprint, events: events
      ) { result in
        switch result {
        case .success(let cancelled):
          promise.resolve(["status": cancelled ? "CANCELLED" : "OK"])
        case .failure(let error):
          promise.reject(error.code, error.message)
        }
      }
    }

    Function("cancel") {
      self.startedCentral?.cancelDownload()
    }
  }
}
