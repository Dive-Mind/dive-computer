/**
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * Copyright (C) 2026 DiveMind
 *
 * Module natif « DiveComputer » : télécharger les plongées d'un ordinateur de plongée en Bluetooth,
 * avec libdivecomputer. Sous licence LGPL 2.1 (voir LICENSE et README.md).
 *
 * Absent sur le web et dans Expo Go : `DiveComputerNative` vaut alors `null`.
 */

import { NativeModule, requireOptionalNativeModule } from 'expo';

/** Un modèle connu de libdivecomputer, par exemple Suunto « EON Core ». */
export type DiveComputerModel = { vendor: string; product: string };

/** Un appareil Bluetooth vu pendant la recherche, avec les modèles qui correspondent à son nom. */
export type FoundDevice = { id: string; name: string; rssi?: number; models: DiveComputerModel[] };

export type DownloadResult = { status: 'OK' | 'CANCELLED' };

type DiveComputerEvents = {
  onDeviceFound: (device: FoundDevice) => void;
  /** L'avancement, en unités propres à l'appareil. */
  onProgress: (progress: { current: number; maximum: number }) => void;
  /** Une plongée reçue, en JSON (voir common/dc_bridge.h). */
  onDive: (dive: { json: string }) => void;
  onDeviceInfo: (info: { model: number; firmware: number; serial: number }) => void;
};

declare class DiveComputerNativeModule extends NativeModule<DiveComputerEvents> {
  /** La version de libdivecomputer. */
  libraryVersion(): string;
  /** Les modèles pris en charge en Bluetooth, en JSON. */
  supportedModels(): string;
  /** Cherche les appareils Bluetooth ; chaque ordinateur de plongée reconnu arrive par `onDeviceFound`. */
  startScan(): Promise<void>;
  stopScan(): void;
  /**
   * Se connecte à l'appareil et télécharge ses plongées, de la plus récente à celle d'empreinte
   * `fingerprint` (exclue). Les plongées arrivent par `onDive`. Rejette en cas d'échec.
   */
  download(deviceId: string, vendor: string, product: string, fingerprint: string | null): Promise<DownloadResult>;
  cancel(): void;
}

export const DiveComputerNative = requireOptionalNativeModule<DiveComputerNativeModule>('DiveComputer');
