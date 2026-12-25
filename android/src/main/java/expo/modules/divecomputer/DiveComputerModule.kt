// SPDX-License-Identifier: LGPL-2.1-or-later
// Copyright (C) 2026 DiveMind
// Module « DiveComputer » : ce que l'app JavaScript peut demander sur Android.
// Licence LGPL 2.1, comme libdivecomputer.
package expo.modules.divecomputer

import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothManager
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanResult
import android.content.Context
import expo.modules.kotlin.Promise
import expo.modules.kotlin.exception.Exceptions
import expo.modules.kotlin.modules.Module
import expo.modules.kotlin.modules.ModuleDefinition
import org.json.JSONArray

@SuppressLint("MissingPermission")
class DiveComputerModule : Module() {
  private val context: Context
    get() = appContext.reactContext ?: throw Exceptions.ReactContextLost()

  private val adapter: BluetoothAdapter?
    get() = (context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager)?.adapter

  private var scanCallback: ScanCallback? = null
  @Volatile private var link: BleLink? = null

  /** Les modèles libdivecomputer qui correspondent à un nom Bluetooth. */
  private fun modelsFor(name: String): List<Map<String, String>> {
    val array = JSONArray(NativeBridge.matchBleName(name))
    return (0 until array.length()).map { index ->
      val model = array.getJSONObject(index)
      mapOf("vendor" to model.getString("vendor"), "product" to model.getString("product"))
    }
  }

  override fun definition() = ModuleDefinition {
    Name("DiveComputer")

    Events("onDeviceFound", "onProgress", "onDive", "onDeviceInfo")

    Function("libraryVersion") { NativeBridge.version() }

    Function("supportedModels") { NativeBridge.bleModels() }

    AsyncFunction("startScan") { promise: Promise ->
      val adapter = adapter
      if (adapter == null || !adapter.isEnabled) {
        promise.reject("BLUETOOTH_OFF", "Le Bluetooth est éteint", null)
        return@AsyncFunction
      }
      val callback = object : ScanCallback() {
        override fun onScanResult(callbackType: Int, result: ScanResult) {
          val name = result.scanRecord?.deviceName ?: result.device.name ?: return
          val models = modelsFor(name)
          if (models.isEmpty()) return
          sendEvent(
            "onDeviceFound",
            mapOf("id" to result.device.address, "name" to name, "rssi" to result.rssi, "models" to models),
          )
        }
      }
      try {
        scanCallback?.let { adapter.bluetoothLeScanner?.stopScan(it) }
        adapter.bluetoothLeScanner?.startScan(callback) ?: throw IllegalStateException("Recherche impossible")
        scanCallback = callback
        promise.resolve(null)
      } catch (error: SecurityException) {
        promise.reject("PERMISSION_DENIED", "Bluetooth non autorisé", error)
      }
    }

    Function("stopScan") {
      stopScan()
    }

    AsyncFunction("download") { deviceId: String, vendor: String, product: String, fingerprint: String?, promise: Promise ->
      val adapter = adapter
      if (adapter == null || !adapter.isEnabled) {
        promise.reject("BLUETOOTH_OFF", "Le Bluetooth est éteint", null)
        return@AsyncFunction
      }
      stopScan()
      // libdivecomputer attend les réponses de l'appareil : le téléchargement a son propre fil.
      Thread {
        // Une erreur sur ce fil fermerait l'app : elle devient un échec du téléchargement.
        try {
          download(adapter, deviceId, vendor, product, fingerprint, promise)
        } catch (error: SecurityException) {
          promise.reject("PERMISSION_DENIED", "Bluetooth non autorisé", error)
        } catch (error: IllegalArgumentException) {
          promise.reject("CONNECTION_FAILED", "Appareil introuvable", error)
        } catch (error: Throwable) {
          promise.reject("DOWNLOAD_FAILED", error.message, error)
        } finally {
          link?.close()
          link = null
        }
      }.start()
    }

    Function("cancel") {
      link?.cancel()
    }

    OnDestroy {
      stopScan()
      link?.cancel()
    }
  }

  /** Bloque jusqu'à la fin du téléchargement, sur son propre fil. */
  private fun download(
    adapter: BluetoothAdapter, deviceId: String, vendor: String, product: String, fingerprint: String?, promise: Promise,
  ) {
    val device = adapter.getRemoteDevice(deviceId)
    val current = BleLink(context, device, device.name ?: "")
    link = current
    val openError = current.open()
    if (openError != null) {
      promise.reject(openError, "Connexion impossible", null)
      return
    }
    var errorMessage = ""
    val listener = object : DownloadListener {
      override fun onProgress(current: Long, maximum: Long) {
        sendEvent("onProgress", mapOf("current" to current, "maximum" to maximum))
      }
      override fun onDeviceInfo(model: Long, firmware: Long, serial: Long) {
        sendEvent("onDeviceInfo", mapOf("model" to model, "firmware" to firmware, "serial" to serial))
      }
      override fun onDive(json: String): Boolean {
        sendEvent("onDive", mapOf("json" to json))
        return !current.cancelled
      }
      override fun isCancelled(): Boolean = current.cancelled
      override fun onError(message: String) {
        errorMessage = message
      }
    }
    when (NativeBridge.download(vendor, product, current, fingerprint, listener)) {
      NativeBridge.OK -> promise.resolve(mapOf("status" to "OK"))
      NativeBridge.CANCELLED -> promise.resolve(mapOf("status" to "CANCELLED"))
      NativeBridge.UNSUPPORTED_MODEL -> promise.reject("UNSUPPORTED_MODEL", errorMessage, null)
      NativeBridge.CONNECTION_FAILED -> promise.reject("CONNECTION_FAILED", errorMessage, null)
      else -> promise.reject("DOWNLOAD_FAILED", errorMessage, null)
    }
  }

  private fun stopScan() {
    val callback = scanCallback ?: return
    scanCallback = null
    try {
      adapter?.bluetoothLeScanner?.stopScan(callback)
    } catch (_: SecurityException) {
      // Sans autorisation, il n'y avait pas de recherche en cours.
    }
  }
}
