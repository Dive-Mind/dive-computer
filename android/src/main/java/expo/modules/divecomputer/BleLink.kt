// SPDX-License-Identifier: LGPL-2.1-or-later
// Copyright (C) 2026 DiveMind
// Le lien Bluetooth avec un ordinateur de plongée, tel que libdivecomputer l'utilise (BluetoothGatt).
// Licence LGPL 2.1, comme libdivecomputer.
package expo.modules.divecomputer

import android.annotation.SuppressLint
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothProfile
import android.bluetooth.BluetoothStatusCodes
import android.content.Context
import android.os.Build
import android.os.SystemClock
import java.util.UUID
import java.util.concurrent.LinkedBlockingDeque
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.Semaphore
import java.util.concurrent.TimeUnit

/** Les services Bluetooth « port série » connus des ordinateurs de plongée, essayés en premier. */
private val KNOWN_SERVICES = listOf(
  "98ae7120-e62e-11e3-badd-0002a5d5c51b", // Suunto EON Steel, EON Core, D5
  "fe25c237-0ece-443c-b0aa-e02033e7029d", // Shearwater
  "0000fefb-0000-1000-8000-00805f9b34fb", // Heinrichs Weikamp (Telit / Stollmann)
  "2456e1b9-26e2-8f83-e744-f34f01e9d701", // Heinrichs Weikamp (u-blox)
  "6e400001-b5a3-f393-e0a9-e50e24dcca9e", // Nordic UART (plusieurs marques)
).map(UUID::fromString)

/** Les services standard du Bluetooth, qui ne portent jamais les plongées. */
private val STANDARD_SERVICES = listOf("1800", "1801", "180a", "180f")
  .map { UUID.fromString("0000$it-0000-1000-8000-00805f9b34fb") }.toSet()

private val CLIENT_CONFIGURATION: UUID = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")
private const val OPERATION_TIMEOUT_MS = 10_000L

/** Comme sur l'iPhone : assez pour lire le code d'appairage sur l'ordinateur et le taper sur le téléphone. */
private const val OPEN_TIMEOUT_MS = 60_000L

/** Android perd souvent la première connexion (erreur 133) : on la retente avant de renoncer. */
private const val MAX_CONNECTIONS = 4

/** L'appareil refuse l'abonnement tant qu'il n'est pas appairé : codes Bluetooth, et GATT_AUTH_FAIL d'Android. */
private val PAIRING_NEEDED = setOf(
  BluetoothGatt.GATT_INSUFFICIENT_AUTHENTICATION, 8, BluetoothGatt.GATT_INSUFFICIENT_ENCRYPTION, 137,
)

/** Une valeur Bluetooth ne dépasse jamais 512 octets, même quand la connexion accepte des paquets plus grands. */
private const val MAX_VALUE = 512

@SuppressLint("MissingPermission")
class BleLink(private val context: Context, private val device: BluetoothDevice, val name: String) : BluetoothGattCallback() {
  /** Ce que la connexion signale au fil qui l'attend. */
  private enum class Step { READY, LOST, PAIR, UNUSABLE }

  /** Un paquet vide et unique : il réveille une lecture quand le lien se ferme. */
  private val closedMarker = ByteArray(0)
  private val packets = LinkedBlockingDeque<ByteArray>()
  private val steps = LinkedBlockingQueue<Step>()
  private val operation = Semaphore(0)

  @Volatile private var gatt: BluetoothGatt? = null
  @Volatile private var receive: BluetoothGattCharacteristic? = null
  @Volatile private var send: BluetoothGattCharacteristic? = null
  @Volatile private var mtu = 23
  @Volatile private var discovering = false
  @Volatile private var ready = false

  @Volatile private var operationOk = false
  @Volatile private var lastValue: ByteArray? = null
  @Volatile var cancelled = false
    private set

  /** Se connecte et s'abonne aux paquets de l'appareil. Renvoie un code d'erreur, ou null si tout va bien. */
  fun open(): String? {
    val deadline = SystemClock.elapsedRealtime() + OPEN_TIMEOUT_MS
    var connections = 1
    var pairings = 0
    connect()
    while (!cancelled) {
      val step = steps.poll(deadline - SystemClock.elapsedRealtime(), TimeUnit.MILLISECONDS) ?: break
      if (cancelled) break
      when (step) {
        Step.READY -> return null
        Step.UNUSABLE -> break
        Step.LOST -> {
          // Perdue avant l'abonnement, ou coupée par l'appareil juste après l'appairage. Un appairage refusé, lui,
          // ne se redemande pas.
          val again = receive == null || device.bondState == BluetoothDevice.BOND_BONDED
          if (!again || connections >= MAX_CONNECTIONS) break
          connections += 1
          release()
          Thread.sleep(600)
          connect()
        }
        Step.PAIR -> {
          pairings += 1
          if (pairings > 2 || !awaitPairing(deadline)) break
          val gatt = gatt
          val receive = receive
          if (gatt != null && receive != null) subscribe(gatt, receive)
        }
      }
    }
    close()
    return "CONNECTION_FAILED"
  }

  private fun connect() {
    steps.clear()
    packets.clear()
    receive = null
    send = null
    mtu = 23
    discovering = false
    gatt = device.connectGatt(context, false, this, BluetoothDevice.TRANSPORT_LE)
    if (gatt == null) steps.offer(Step.LOST)
  }

  /** Attend que le plongeur ait tapé le code. Faux s'il refuse, ou si le temps est écoulé. */
  private fun awaitPairing(deadline: Long): Boolean {
    var started = device.bondState == BluetoothDevice.BOND_BONDING
    if (device.bondState == BluetoothDevice.BOND_NONE && !device.createBond()) return false
    while (!cancelled && SystemClock.elapsedRealtime() < deadline) {
      when (device.bondState) {
        BluetoothDevice.BOND_BONDED -> return true
        BluetoothDevice.BOND_BONDING -> started = true
        else -> if (started) return false
      }
      Thread.sleep(200)
    }
    return false
  }

  override fun onConnectionStateChange(gatt: BluetoothGatt, status: Int, newState: Int) {
    when (newState) {
      // Des paquets plus grands accélèrent le téléchargement ; l'appareil accepte ce qu'il peut.
      BluetoothProfile.STATE_CONNECTED -> if (!gatt.requestMtu(247)) discover(gatt)
      BluetoothProfile.STATE_DISCONNECTED -> {
        if (ready) packets.offer(closedMarker) else steps.offer(Step.LOST)
        // Une écriture en attente échoue tout de suite, sans attendre son délai.
        operationOk = false
        operation.release()
      }
    }
  }

  override fun onMtuChanged(gatt: BluetoothGatt, mtu: Int, status: Int) {
    if (status == BluetoothGatt.GATT_SUCCESS) this.mtu = mtu
    discover(gatt)
  }

  /** Une seule fois : l'appareil peut changer la taille des paquets plus tard, en plein téléchargement. */
  private fun discover(gatt: BluetoothGatt) {
    if (discovering) return
    discovering = true
    if (!gatt.discoverServices()) steps.offer(Step.LOST)
  }

  override fun onServicesDiscovered(gatt: BluetoothGatt, status: Int) {
    if (status != BluetoothGatt.GATT_SUCCESS) {
      steps.offer(Step.LOST)
      return
    }
    val services = gatt.services.filter { it.uuid !in STANDARD_SERVICES }
      .sortedBy { KNOWN_SERVICES.indexOf(it.uuid).let { rank -> if (rank < 0) KNOWN_SERVICES.size else rank } }
    for (service in services) {
      val characteristics = service.characteristics
      val notify = characteristics.firstOrNull {
        it.properties and (BluetoothGattCharacteristic.PROPERTY_NOTIFY or BluetoothGattCharacteristic.PROPERTY_INDICATE) != 0
      }
      val write = characteristics.firstOrNull {
        it.properties and (BluetoothGattCharacteristic.PROPERTY_WRITE or BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE) != 0
      }
      if (notify != null && write != null) {
        receive = notify
        send = write
        subscribe(gatt, notify)
        return
      }
    }
    steps.offer(Step.UNUSABLE)
  }

  /** L'abonnement déclenche, si besoin, la demande d'appairage du téléphone. */
  private fun subscribe(gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic) {
    gatt.setCharacteristicNotification(characteristic, true)
    val descriptor = characteristic.getDescriptor(CLIENT_CONFIGURATION)
    if (descriptor == null) {
      succeed()
      return
    }
    val value =
      if (characteristic.properties and BluetoothGattCharacteristic.PROPERTY_NOTIFY != 0) BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
      else BluetoothGattDescriptor.ENABLE_INDICATION_VALUE
    val started = if (Build.VERSION.SDK_INT >= 33) {
      gatt.writeDescriptor(descriptor, value) == BluetoothStatusCodes.SUCCESS
    } else {
      @Suppress("DEPRECATION")
      descriptor.value = value
      @Suppress("DEPRECATION")
      gatt.writeDescriptor(descriptor)
    }
    if (!started) steps.offer(Step.UNUSABLE)
  }

  private fun succeed() {
    ready = true
    steps.offer(Step.READY)
  }

  override fun onDescriptorWrite(gatt: BluetoothGatt, descriptor: BluetoothGattDescriptor, status: Int) {
    when (status) {
      BluetoothGatt.GATT_SUCCESS -> succeed()
      in PAIRING_NEEDED -> steps.offer(Step.PAIR)
      else -> steps.offer(Step.UNUSABLE)
    }
  }

  // Android 13 et plus : la valeur arrive avec l'appel.
  override fun onCharacteristicChanged(gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic, value: ByteArray) {
    received(characteristic, value)
  }

  @Deprecated("Avant Android 13")
  override fun onCharacteristicChanged(gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic) {
    if (Build.VERSION.SDK_INT < 33) {
      @Suppress("DEPRECATION")
      received(characteristic, characteristic.value ?: return)
    }
  }

  private fun received(characteristic: BluetoothGattCharacteristic, value: ByteArray) {
    if (characteristic.uuid == receive?.uuid && value.isNotEmpty()) packets.offer(value.copyOf())
  }

  override fun onCharacteristicWrite(gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic, status: Int) {
    operationOk = status == BluetoothGatt.GATT_SUCCESS
    operation.release()
  }

  override fun onCharacteristicRead(gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic, value: ByteArray, status: Int) {
    lastValue = if (status == BluetoothGatt.GATT_SUCCESS) value.copyOf() else null
    operation.release()
  }

  @Deprecated("Avant Android 13")
  override fun onCharacteristicRead(gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic, status: Int) {
    if (Build.VERSION.SDK_INT < 33) {
      @Suppress("DEPRECATION")
      lastValue = if (status == BluetoothGatt.GATT_SUCCESS) characteristic.value?.copyOf() else null
      operation.release()
    }
  }

  // ---------- Ce que libdivecomputer appelle (jni_bridge.c), sur le fil du téléchargement ----------

  /** Attend un paquet. Renvoie le nombre d'octets copiés, -1 si le délai est dépassé, -2 si le lien est fermé. */
  fun read(buffer: ByteArray, timeout: Int): Int {
    val packet = when {
      timeout < 0 -> packets.take()
      else -> packets.poll(timeout.toLong(), TimeUnit.MILLISECONDS) ?: return -1
    }
    if (packet === closedMarker) {
      packets.offerFirst(closedMarker)
      return -2
    }
    val count = minOf(buffer.size, packet.size)
    packet.copyInto(buffer, 0, 0, count)
    // Un paquet plus grand que la demande : le reste sera lu la fois suivante.
    if (count < packet.size) packets.offerFirst(packet.copyOfRange(count, packet.size))
    return count
  }

  fun write(data: ByteArray): Boolean {
    val gatt = gatt ?: return false
    val characteristic = send ?: return false
    val type =
      if (characteristic.properties and BluetoothGattCharacteristic.PROPERTY_WRITE != 0) BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
      else BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE
    val chunkSize = (mtu - 3).coerceIn(20, MAX_VALUE)
    var offset = 0
    while (offset < data.size) {
      val chunk = data.copyOfRange(offset, minOf(offset + chunkSize, data.size))
      offset += chunk.size
      if (!writeValue(gatt, characteristic, chunk, type)) return false
    }
    return true
  }

  /** Une écriture, puis l'attente de sa confirmation (Android confirme aussi les écritures sans réponse). */
  private fun writeValue(gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic, value: ByteArray, type: Int): Boolean {
    operation.drainPermits()
    val started = if (Build.VERSION.SDK_INT >= 33) {
      gatt.writeCharacteristic(characteristic, value, type) == BluetoothStatusCodes.SUCCESS
    } else {
      @Suppress("DEPRECATION")
      characteristic.value = value
      characteristic.writeType = type
      @Suppress("DEPRECATION")
      gatt.writeCharacteristic(characteristic)
    }
    return started && operation.tryAcquire(OPERATION_TIMEOUT_MS, TimeUnit.MILLISECONDS) && operationOk
  }

  fun purge() {
    packets.removeAll { it !== closedMarker }
  }

  private fun characteristic(uuid: String): BluetoothGattCharacteristic? {
    val wanted = UUID.fromString(uuid)
    return gatt?.services?.firstNotNullOfOrNull { service -> service.characteristics.firstOrNull { it.uuid == wanted } }
  }

  fun readCharacteristic(uuid: String, size: Int): ByteArray? {
    val gatt = gatt ?: return null
    val target = characteristic(uuid) ?: return null
    operation.drainPermits()
    lastValue = null
    if (!gatt.readCharacteristic(target)) return null
    if (!operation.tryAcquire(OPERATION_TIMEOUT_MS, TimeUnit.MILLISECONDS)) return null
    return lastValue?.let { it.copyOf(minOf(size, it.size)) }
  }

  fun writeCharacteristic(uuid: String, data: ByteArray): Boolean {
    val gatt = gatt ?: return false
    val target = characteristic(uuid) ?: return false
    return writeValue(gatt, target, data, BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT)
  }

  // ---------- Fin ----------

  fun cancel() {
    cancelled = true
    steps.offer(Step.LOST) // réveille l'ouverture
    packets.offer(closedMarker)
  }

  fun close() {
    packets.offer(closedMarker)
    release()
  }

  private fun release() {
    gatt?.disconnect()
    gatt?.close()
    gatt = null
  }
}
