/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * Copyright (C) 2026 DiveMind
 *
 * Pont entre libdivecomputer et l'app, commun à l'iPhone et à Android.
 *
 * Le téléphone ne fournit que le lien Bluetooth brut (envoyer, recevoir, nom de l'appareil) ;
 * ce pont reconnaît le modèle d'après son nom Bluetooth, télécharge les plongées plus récentes
 * que la dernière déjà reçue, et traduit chacune en JSON pour l'app.
 *
 * Ce module, comme libdivecomputer, est sous licence LGPL 2.1 (voir LICENSE).
 */

#ifndef DC_BRIDGE_H
#define DC_BRIDGE_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Résultats de dcb_download. */
#define DCB_OK 0
#define DCB_CANCELLED 1
#define DCB_UNSUPPORTED_MODEL (-1)
#define DCB_CONNECTION_FAILED (-2)
#define DCB_DOWNLOAD_FAILED (-3)

/* Résultats d'une lecture du lien Bluetooth. */
#define DCB_READ_OK 0
#define DCB_READ_TIMEOUT 1
#define DCB_READ_ERROR (-1)

/** Le lien Bluetooth, fourni par CoreBluetooth sur l'iPhone ou BluetoothGatt sur Android. */
typedef struct dcb_transport_t {
	void *userdata;
	/* Le nom Bluetooth de l'appareil, que certains protocoles demandent. */
	const char *name;
	/*
	 * Attend un paquet reçu, au plus `timeout` millisecondes (négatif : sans limite, 0 : sans attendre),
	 * et en copie au plus `size` octets. Renvoie DCB_READ_OK, DCB_READ_TIMEOUT ou DCB_READ_ERROR.
	 */
	int (*read) (void *userdata, void *data, size_t size, size_t *actual, int timeout);
	/* Envoie les octets. Renvoie 0, ou -1 en cas d'erreur. */
	int (*write) (void *userdata, const void *data, size_t size);
	/* Oublie les paquets reçus en attente. Facultatif. */
	void (*purge) (void *userdata);
	/*
	 * Lit ou écrit une caractéristique précise, désignée par son UUID en texte. Facultatifs.
	 * La lecture renvoie le nombre d'octets lus, ou -1 ; l'écriture renvoie 0, ou -1.
	 */
	int (*characteristic_read) (void *userdata, const char *uuid, void *data, size_t size);
	int (*characteristic_write) (void *userdata, const char *uuid, const void *data, size_t size);
} dcb_transport_t;

/** Ce que le téléchargement signale à l'app. Tous facultatifs. */
typedef struct dcb_callbacks_t {
	void *userdata;
	/* L'avancement, en unités propres à chaque appareil. */
	void (*on_progress) (void *userdata, unsigned int current, unsigned int maximum);
	/* Le numéro de série de l'appareil, qui sert à retrouver la dernière plongée reçue. */
	void (*on_devinfo) (void *userdata, unsigned int model, unsigned int firmware, unsigned int serial);
	/* Une plongée reçue, en JSON (voir dcb_download). Renvoyer 0 arrête le téléchargement. */
	int (*on_dive) (void *userdata, const char *json);
	/* Vrai si le plongeur a annulé. */
	int (*cancelled) (void *userdata);
} dcb_callbacks_t;

/** La version de libdivecomputer, par exemple « 0.9.0 ». */
const char *dcb_version (void);

/**
 * Les modèles pris en charge en Bluetooth, en JSON : [{"vendor":"Suunto","product":"EON Core"}, …].
 * À libérer avec dcb_free.
 */
char *dcb_ble_models (void);

/**
 * Les modèles qui correspondent à un nom Bluetooth vu pendant la recherche, en JSON
 * (même forme ; « [] » si l'appareil n'est pas un ordinateur de plongée connu). À libérer avec dcb_free.
 */
char *dcb_match_ble_name (const char *name);

/**
 * Télécharge les plongées du modèle `vendor` / `product` par le lien `transport`, de la plus récente
 * à la plus ancienne, en s'arrêtant à la plongée d'empreinte `fingerprint_hex` (NULL : toutes).
 *
 * Chaque plongée est passée à `on_dive` en JSON :
 * {"fingerprint":"…","datetime":"2026-10-03T13:31:00","durationS":2640,"maxDepthM":16.2,
 *  "minTempC":12.5,"diveMode":"OC","gasmixes":[{"o2":0.32,"he":0}],
 *  "tanks":[{"gasmix":0,"volumeL":12,"beginBar":200,"endBar":60}],
 *  "samples":[{"t":0,"d":0,"temp":15.2},…]}
 * Les champs inconnus de l'appareil sont absents. `t` est en secondes depuis le début.
 *
 * Renvoie DCB_OK, DCB_CANCELLED ou un code d'erreur, avec un message dans `error`.
 */
int dcb_download (const char *vendor, const char *product, const dcb_transport_t *transport,
	const char *fingerprint_hex, const dcb_callbacks_t *callbacks, char *error, size_t error_size);

void dcb_free (char *pointer);

#ifdef __cplusplus
}
#endif

#endif /* DC_BRIDGE_H */
