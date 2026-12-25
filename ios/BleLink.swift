// SPDX-License-Identifier: LGPL-2.1-or-later
// Copyright (C) 2026 DiveMind
// Le lien Bluetooth avec un ordinateur de plongée, tel que libdivecomputer l'utilise :
// envoyer des octets, recevoir des paquets, lire ou écrire une caractéristique précise.
// Licence LGPL 2.1, comme libdivecomputer.

import CoreBluetooth
import Foundation
#if canImport(LibDiveComputer) // l'outil d'essai sur Mac inclut le pont autrement
import LibDiveComputer
#endif

/// Les services Bluetooth « port série » connus des ordinateurs de plongée, essayés en premier.
/// À défaut, on prend le premier service qui sait recevoir et envoyer.
let knownServices: [CBUUID] = [
  "98AE7120-E62E-11E3-BADD-0002A5D5C51B",  // Suunto EON Steel, EON Core, D5
  "FE25C237-0ECE-443C-B0AA-E02033E7029D",  // Shearwater
  "0000FEFB-0000-1000-8000-00805F9B34FB",  // Heinrichs Weikamp (Telit / Stollmann)
  "2456E1B9-26E2-8F83-E744-F34F01E9D701",  // Heinrichs Weikamp (u-blox)
  "6E400001-B5A3-F393-E0A9-E50E24DCCA9E",  // Nordic UART (plusieurs marques)
].map { CBUUID(string: $0) }

/// Les services standard du Bluetooth, qui ne portent jamais les plongées.
private let standardServices: Set<CBUUID> = ["1800", "1801", "180A", "180F"].reduce(into: []) {
  $0.insert(CBUUID(string: $1))
}

// Assez pour lire le code d'appairage sur l'ordinateur de plongée et le taper sur le téléphone.
private let connectTimeout: TimeInterval = 60
private let operationTimeout: TimeInterval = 10

final class BleLink: NSObject, CBPeripheralDelegate {
  /// Pour un diagnostic : chaque étape de la connexion.
  static var log: ((String) -> Void)?

  private let peripheral: CBPeripheral
  private let manager: CBCentralManager
  private let queue: DispatchQueue

  private var opening: ((Result<Void, DiveComputerError>) -> Void)?
  private var pendingServices = 0
  private var receive: CBCharacteristic?
  private var send: CBCharacteristic?

  /// Les paquets reçus, que libdivecomputer lit un par un.
  private let inbox = NSCondition()
  private var packets: [Data] = []
  private var closed = false

  private let written = DispatchSemaphore(value: 0)
  private let canSend = DispatchSemaphore(value: 0)
  private var writeError: Error?
  private var characteristicValue: (uuid: CBUUID, semaphore: DispatchSemaphore)?

  private var cancelRequested = false
  private var events: DownloadEvents?

  init(peripheral: CBPeripheral, manager: CBCentralManager, queue: DispatchQueue) {
    self.peripheral = peripheral
    self.manager = manager
    self.queue = queue
  }

  // MARK: Ouverture (sur la file Bluetooth)

  func open(_ completion: @escaping (Result<Void, DiveComputerError>) -> Void) {
    opening = completion
    peripheral.delegate = self
    manager.connect(peripheral)
    queue.asyncAfter(deadline: .now() + connectTimeout) { [weak self] in
      // Seulement si la connexion n'a pas abouti : un téléchargement en cours ne doit pas être coupé.
      guard let self, self.opening != nil else { return }
      self.fail(.connectionFailed("Pas de réponse de l'appareil"))
    }
  }

  func didConnect() {
    BleLink.log?("connecté, recherche des services")
    peripheral.discoverServices(nil)
  }

  func fail(_ error: DiveComputerError) {
    guard let opening else {
      markClosed()
      return
    }
    self.opening = nil
    manager.cancelPeripheralConnection(peripheral)
    opening(.failure(error))
  }

  private func succeed() {
    guard let opening else { return }
    self.opening = nil
    opening(.success(()))
  }

  func didDisconnect() {
    if opening != nil {
      fail(.connectionFailed("Déconnecté"))
    } else {
      markClosed()
    }
  }

  func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
    let services = (peripheral.services ?? []).filter { !standardServices.contains($0.uuid) }
    BleLink.log?("services : \((peripheral.services ?? []).map(\.uuid.uuidString).joined(separator: ", "))\(error.map { " — erreur : \($0.localizedDescription)" } ?? "")")
    guard error == nil, !services.isEmpty else {
      fail(.connectionFailed(error?.localizedDescription ?? "Aucun service de données"))
      return
    }
    pendingServices = services.count
    services.forEach { peripheral.discoverCharacteristics(nil, for: $0) }
  }

  func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
    pendingServices -= 1
    BleLink.log?("service \(service.uuid.uuidString) : \((service.characteristics ?? []).map { "\($0.uuid.uuidString) (\($0.properties.rawValue))" }.joined(separator: ", "))\(error.map { " — erreur : \($0.localizedDescription)" } ?? "")")
    guard pendingServices == 0 else { return }
    guard let (receive, send) = chooseCharacteristics() else {
      fail(.connectionFailed("Aucune voie de communication trouvée"))
      return
    }
    self.receive = receive
    self.send = send
    BleLink.log?("réception par \(receive.uuid.uuidString), envoi par \(send.uuid.uuidString) : abonnement…")
    // L'abonnement déclenche, si besoin, la demande d'appairage du téléphone.
    peripheral.setNotifyValue(true, for: receive)
  }

  /// La voie de réception (notifications) et la voie d'envoi, dans un service connu de préférence.
  private func chooseCharacteristics() -> (CBCharacteristic, CBCharacteristic)? {
    let services = (peripheral.services ?? []).filter { !standardServices.contains($0.uuid) }
    let ordered = services.sorted { a, b in
      let rankA = knownServices.firstIndex(of: a.uuid) ?? knownServices.count
      let rankB = knownServices.firstIndex(of: b.uuid) ?? knownServices.count
      return rankA < rankB
    }
    for service in ordered {
      let characteristics = service.characteristics ?? []
      let receive = characteristics.first { $0.properties.contains(.notify) || $0.properties.contains(.indicate) }
      let send = characteristics.first {
        $0.properties.contains(.write) || $0.properties.contains(.writeWithoutResponse)
      }
      if let receive, let send {
        return (receive, send)
      }
    }
    return nil
  }

  func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
    guard characteristic.uuid == receive?.uuid else { return }
    BleLink.log?("abonnement : \(error.map { "erreur — \($0.localizedDescription)" } ?? "accepté")")
    if let error {
      fail(.connectionFailed(error.localizedDescription))
    } else {
      succeed()
    }
  }

  // MARK: Réception et envoi (appelés par CoreBluetooth, sur la file Bluetooth)

  func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
    if let pending = characteristicValue, pending.uuid == characteristic.uuid {
      // La valeur d'abord, le signal ensuite : celui qui attend la trouve prête.
      characteristicValue = nil
      lastValue = error == nil ? characteristic.value : nil
      pending.semaphore.signal()
      return
    }
    guard characteristic.uuid == receive?.uuid, let value = characteristic.value, !value.isEmpty else { return }
    inbox.lock()
    packets.append(value)
    inbox.signal()
    inbox.unlock()
  }

  /// La valeur d'une caractéristique lue à la demande de libdivecomputer.
  private var lastValue: Data?

  func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
    writeError = error
    written.signal()
  }

  func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
    canSend.signal()
  }

  private func markClosed() {
    inbox.lock()
    closed = true
    inbox.broadcast()
    inbox.unlock()
  }

  // MARK: Ce que libdivecomputer appelle (sur le fil du téléchargement)

  /// Attend un paquet, au plus `timeout` millisecondes (négatif : sans limite).
  func read(into buffer: UnsafeMutableRawPointer?, size: Int, actual: UnsafeMutablePointer<Int>?, timeout: Int) -> Int32 {
    inbox.lock()
    defer { inbox.unlock() }
    let deadline = Date().addingTimeInterval(Double(max(timeout, 0)) / 1000)
    while packets.isEmpty && !closed {
      if timeout < 0 {
        inbox.wait()
      } else if timeout == 0 || !inbox.wait(until: deadline) {
        actual?.pointee = 0
        return Int32(DCB_READ_TIMEOUT)
      }
    }
    guard !packets.isEmpty, let buffer else {
      actual?.pointee = 0
      return Int32(DCB_READ_ERROR)
    }
    var packet = packets.removeFirst()
    let count = min(size, packet.count)
    packet.copyBytes(to: buffer.assumingMemoryBound(to: UInt8.self), count: count)
    if count < packet.count {
      // Un paquet plus grand que la demande : le reste sera lu la fois suivante.
      packet.removeFirst(count)
      packets.insert(packet, at: 0)
    }
    actual?.pointee = count
    return Int32(DCB_READ_OK)
  }

  func write(_ data: UnsafeRawPointer?, size: Int) -> Int32 {
    guard let data, let send else { return -1 }
    let bytes = Data(bytes: data, count: size)
    let withResponse = send.properties.contains(.write)
    let type: CBCharacteristicWriteType = withResponse ? .withResponse : .withoutResponse
    let chunkSize = max(20, peripheral.maximumWriteValueLength(for: type))
    var offset = 0
    while offset < bytes.count {
      let chunk = bytes.subdata(in: offset..<min(offset + chunkSize, bytes.count))
      offset += chunk.count
      if withResponse {
        queue.async { self.peripheral.writeValue(chunk, for: send, type: .withResponse) }
        if written.wait(timeout: .now() + operationTimeout) == .timedOut || writeError != nil {
          return -1
        }
      } else {
        let ready = queue.sync { peripheral.canSendWriteWithoutResponse }
        if !ready, canSend.wait(timeout: .now() + operationTimeout) == .timedOut {
          return -1
        }
        queue.async { self.peripheral.writeValue(chunk, for: send, type: .withoutResponse) }
      }
    }
    return 0
  }

  func purge() {
    inbox.lock()
    packets.removeAll()
    inbox.unlock()
  }

  private func characteristic(_ uuid: String) -> CBCharacteristic? {
    let wanted = CBUUID(string: uuid)
    return peripheral.services?.lazy.compactMap { $0.characteristics?.first { $0.uuid == wanted } }.first
  }

  func readCharacteristic(_ uuid: String, into buffer: UnsafeMutableRawPointer?, size: Int) -> Int32 {
    guard let buffer, let target = characteristic(uuid) else { return -1 }
    let semaphore = DispatchSemaphore(value: 0)
    queue.async {
      self.lastValue = nil
      self.characteristicValue = (target.uuid, semaphore)
      self.peripheral.readValue(for: target)
    }
    guard semaphore.wait(timeout: .now() + operationTimeout) == .success else { return -1 }
    let value = queue.sync { lastValue } ?? Data()
    let count = min(size, value.count)
    value.copyBytes(to: buffer.assumingMemoryBound(to: UInt8.self), count: count)
    return Int32(count)
  }

  func writeCharacteristic(_ uuid: String, data: UnsafeRawPointer?, size: Int) -> Int32 {
    guard let data, let target = characteristic(uuid) else { return -1 }
    let bytes = Data(bytes: data, count: size)
    queue.async { self.peripheral.writeValue(bytes, for: target, type: .withResponse) }
    if written.wait(timeout: .now() + operationTimeout) == .timedOut || writeError != nil {
      return -1
    }
    return 0
  }

  // MARK: Téléchargement

  /// Sur la file Bluetooth. Pendant la connexion, on n'attend pas qu'elle aboutisse.
  func cancel() {
    cancelRequested = true
    if opening != nil {
      fail(.connectionFailed("Annulé"))
    } else {
      markClosed()
    }
  }

  var isCancelled: Bool { cancelRequested }
  var downloadEvents: DownloadEvents? { events }

  /// Lance libdivecomputer sur ce lien. Bloque jusqu'à la fin : à appeler hors de la file Bluetooth.
  func download(vendor: String, product: String, fingerprint: String?, events: DownloadEvents) -> Result<Bool, DiveComputerError> {
    self.events = events
    let me = Unmanaged.passUnretained(self).toOpaque()
    let name = strdup(peripheral.name ?? "")
    defer { free(name) }

    var transport = dcb_transport_t(
      userdata: me,
      name: UnsafePointer(name),
      read: { userdata, data, size, actual, timeout in
        BleLink.from(userdata).read(into: data, size: size, actual: actual, timeout: Int(timeout))
      },
      write: { userdata, data, size in
        BleLink.from(userdata).write(data, size: size)
      },
      purge: { userdata in
        BleLink.from(userdata).purge()
      },
      characteristic_read: { userdata, uuid, data, size in
        guard let uuid else { return -1 }
        return BleLink.from(userdata).readCharacteristic(String(cString: uuid), into: data, size: size)
      },
      characteristic_write: { userdata, uuid, data, size in
        guard let uuid else { return -1 }
        return BleLink.from(userdata).writeCharacteristic(String(cString: uuid), data: data, size: size)
      })

    var callbacks = dcb_callbacks_t(
      userdata: me,
      on_progress: { userdata, current, maximum in
        BleLink.from(userdata).downloadEvents?.onProgress(current, maximum)
      },
      on_devinfo: { userdata, model, firmware, serial in
        BleLink.from(userdata).downloadEvents?.onDeviceInfo(model, firmware, serial)
      },
      on_dive: { userdata, json in
        let link = BleLink.from(userdata)
        if let json {
          link.downloadEvents?.onDive(String(cString: json))
        }
        return link.isCancelled ? 0 : 1
      },
      cancelled: { userdata in
        BleLink.from(userdata).isCancelled ? 1 : 0
      })

    var error = [CChar](repeating: 0, count: 300)
    let result: Int32
    if let fingerprint {
      result = fingerprint.withCString { dcb_download(vendor, product, &transport, $0, &callbacks, &error, error.count) }
    } else {
      result = dcb_download(vendor, product, &transport, nil, &callbacks, &error, error.count)
    }
    let message = String(cString: error)

    switch result {
    case Int32(DCB_OK): return .success(false)
    case Int32(DCB_CANCELLED): return .success(true)
    case Int32(DCB_UNSUPPORTED_MODEL): return .failure(DiveComputerError(code: "UNSUPPORTED_MODEL", message: message))
    case Int32(DCB_CONNECTION_FAILED): return .failure(.connectionFailed(message))
    default: return .failure(DiveComputerError(code: "DOWNLOAD_FAILED", message: message))
    }
  }

  func close() {
    markClosed()
    if let receive, peripheral.state == .connected {
      peripheral.setNotifyValue(false, for: receive)
    }
    manager.cancelPeripheralConnection(peripheral)
  }

  fileprivate static func from(_ userdata: UnsafeMutableRawPointer?) -> BleLink {
    Unmanaged<BleLink>.fromOpaque(userdata!).takeUnretainedValue()
  }
}
