// SPDX-License-Identifier: LGPL-2.1-or-later
// Copyright (C) 2026 DiveMind
// Les fonctions du pont C (jni_bridge.c, dc_bridge.h), dans la bibliothèque libdivecomputer.so.
// Licence LGPL 2.1, comme libdivecomputer.
package expo.modules.divecomputer

/** Ce que le téléchargement signale. Appelé depuis le C, sur le fil du téléchargement. */
interface DownloadListener {
  fun onProgress(current: Long, maximum: Long)
  fun onDeviceInfo(model: Long, firmware: Long, serial: Long)
  /** Une plongée reçue, en JSON. Renvoyer faux arrête le téléchargement. */
  fun onDive(json: String): Boolean
  fun isCancelled(): Boolean
  fun onError(message: String)
}

internal object NativeBridge {
  /** Les codes de dcb_download. */
  const val OK = 0
  const val CANCELLED = 1
  const val UNSUPPORTED_MODEL = -1
  const val CONNECTION_FAILED = -2

  init {
    System.loadLibrary("divecomputer")
  }

  external fun version(): String
  external fun bleModels(): String
  external fun matchBleName(name: String): String

  /** Bloque jusqu'à la fin du téléchargement : à appeler hors du fil principal. */
  external fun download(vendor: String, product: String, link: BleLink, fingerprint: String?, listener: DownloadListener): Int
}
