/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * Copyright (C) 2026 DiveMind
 *
 * Pont entre libdivecomputer et l'app (voir dc_bridge.h).
 * Licence LGPL 2.1, comme libdivecomputer.
 */

#include "dc_bridge.h"

#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <time.h>

#include <libdivecomputer/ble.h>
#include <libdivecomputer/context.h>
#include <libdivecomputer/custom.h>
#include <libdivecomputer/descriptor.h>
#include <libdivecomputer/device.h>
#include <libdivecomputer/iostream.h>
#include <libdivecomputer/iterator.h>
#include <libdivecomputer/parser.h>
#include <libdivecomputer/version.h>

/* ---------- Un texte qui s'allonge, pour écrire le JSON ---------- */

typedef struct dcb_text_t {
	char *data;
	size_t length;
	size_t capacity;
	int failed;
} dcb_text_t;

static void
text_append (dcb_text_t *text, const char *format, ...)
{
	if (text->failed)
		return;
	for (;;) {
		size_t available = text->capacity - text->length;
		va_list args;
		va_start (args, format);
		int written = vsnprintf (text->data ? text->data + text->length : NULL, available, format, args);
		va_end (args);
		if (written < 0) {
			text->failed = 1;
			return;
		}
		if ((size_t) written < available) {
			text->length += (size_t) written;
			return;
		}
		size_t capacity = text->capacity ? text->capacity * 2 : 1024;
		while (capacity - text->length <= (size_t) written)
			capacity *= 2;
		char *data = realloc (text->data, capacity);
		if (data == NULL) {
			text->failed = 1;
			return;
		}
		text->data = data;
		text->capacity = capacity;
	}
}

/* Une chaîne JSON, avec ses guillemets. Les noms de modèles n'ont que des caractères simples. */
static void
text_append_string (dcb_text_t *text, const char *value)
{
	text_append (text, "\"");
	for (const char *c = value ? value : ""; *c; c++) {
		if (*c == '"' || *c == '\\')
			text_append (text, "\\%c", *c);
		else if ((unsigned char) *c < 0x20)
			text_append (text, "\\u%04x", (unsigned char) *c);
		else
			text_append (text, "%c", *c);
	}
	text_append (text, "\"");
}

/* Le texte final, à libérer avec dcb_free ; NULL si la mémoire a manqué. */
static char *
text_finish (dcb_text_t *text)
{
	if (text->failed) {
		free (text->data);
		return NULL;
	}
	return text->data ? text->data : strdup ("");
}

void
dcb_free (char *pointer)
{
	free (pointer);
}

const char *
dcb_version (void)
{
	return dc_version (NULL);
}

/* ---------- Les modèles pris en charge ---------- */

static char *
models_json (const char *name)
{
	dcb_text_t text = {0};
	dc_iterator_t *iterator = NULL;
	dc_descriptor_t *descriptor = NULL;
	int first = 1;

	text_append (&text, "[");
	if (dc_descriptor_iterator_new (&iterator, NULL) == DC_STATUS_SUCCESS) {
		while (dc_iterator_next (iterator, &descriptor) == DC_STATUS_SUCCESS) {
			int supported = (dc_descriptor_get_transports (descriptor) & DC_TRANSPORT_BLE) != 0;
			if (supported && (name == NULL || dc_descriptor_filter (descriptor, DC_TRANSPORT_BLE, name))) {
				text_append (&text, first ? "{\"vendor\":" : ",{\"vendor\":");
				text_append_string (&text, dc_descriptor_get_vendor (descriptor));
				text_append (&text, ",\"product\":");
				text_append_string (&text, dc_descriptor_get_product (descriptor));
				text_append (&text, "}");
				first = 0;
			}
			dc_descriptor_free (descriptor);
		}
		dc_iterator_free (iterator);
	}
	text_append (&text, "]");
	return text_finish (&text);
}

char *
dcb_ble_models (void)
{
	return models_json (NULL);
}

char *
dcb_match_ble_name (const char *name)
{
	return models_json (name ? name : "");
}

/* ---------- Le lien Bluetooth vu par libdivecomputer ---------- */

typedef struct dcb_session_t {
	const dcb_transport_t *transport;
	const dcb_callbacks_t *callbacks;
	int timeout;
	char log[256];
	int stopped;
} dcb_session_t;

static dc_status_t
io_set_timeout (void *userdata, int timeout)
{
	((dcb_session_t *) userdata)->timeout = timeout;
	return DC_STATUS_SUCCESS;
}

static dc_status_t
io_read (void *userdata, void *data, size_t size, size_t *actual)
{
	dcb_session_t *session = userdata;
	size_t received = 0;
	int result = session->transport->read (session->transport->userdata, data, size, &received, session->timeout);
	if (actual)
		*actual = result == DCB_READ_OK ? received : 0;
	if (result == DCB_READ_OK)
		return DC_STATUS_SUCCESS;
	return result == DCB_READ_TIMEOUT ? DC_STATUS_TIMEOUT : DC_STATUS_IO;
}

static dc_status_t
io_write (void *userdata, const void *data, size_t size, size_t *actual)
{
	dcb_session_t *session = userdata;
	int result = session->transport->write (session->transport->userdata, data, size);
	if (actual)
		*actual = result == 0 ? size : 0;
	return result == 0 ? DC_STATUS_SUCCESS : DC_STATUS_IO;
}

static dc_status_t
io_purge (void *userdata, dc_direction_t direction)
{
	dcb_session_t *session = userdata;
	if ((direction & DC_DIRECTION_INPUT) && session->transport->purge)
		session->transport->purge (session->transport->userdata);
	return DC_STATUS_SUCCESS;
}

static dc_status_t
io_sleep (void *userdata, unsigned int milliseconds)
{
	(void) userdata;
	struct timespec delay = {milliseconds / 1000, (long) (milliseconds % 1000) * 1000000L};
	nanosleep (&delay, NULL);
	return DC_STATUS_SUCCESS;
}

static dc_status_t
io_ioctl (void *userdata, unsigned int request, void *data, size_t size)
{
	dcb_session_t *session = userdata;
	const dcb_transport_t *transport = session->transport;

	if (request == DC_IOCTL_BLE_GET_NAME) {
		if (transport->name == NULL || size == 0)
			return DC_STATUS_UNSUPPORTED;
		strncpy (data, transport->name, size - 1);
		((char *) data)[size - 1] = '\0';
		return DC_STATUS_SUCCESS;
	}

	if (request == DC_IOCTL_BLE_CHARACTERISTIC_READ || request == DC_IOCTL_BLE_CHARACTERISTIC_WRITE) {
		if (size < sizeof (dc_ble_uuid_t))
			return DC_STATUS_INVALIDARGS;
		char uuid[DC_BLE_UUID_SIZE];
		dc_ble_uuid2str (data, uuid, sizeof (uuid));
		unsigned char *payload = (unsigned char *) data + sizeof (dc_ble_uuid_t);
		size_t length = size - sizeof (dc_ble_uuid_t);
		if (request == DC_IOCTL_BLE_CHARACTERISTIC_READ) {
			if (transport->characteristic_read == NULL)
				return DC_STATUS_UNSUPPORTED;
			int read = transport->characteristic_read (transport->userdata, uuid, payload, length);
			return read < 0 ? DC_STATUS_IO : DC_STATUS_SUCCESS;
		}
		if (transport->characteristic_write == NULL)
			return DC_STATUS_UNSUPPORTED;
		return transport->characteristic_write (transport->userdata, uuid, payload, length) < 0 ? DC_STATUS_IO : DC_STATUS_SUCCESS;
	}

	return DC_STATUS_UNSUPPORTED;
}

/* Le dernier message d'erreur de libdivecomputer, pour aider à comprendre un échec. */
static void
log_message (dc_context_t *context, dc_loglevel_t level, const char *file, unsigned int line,
	const char *function, const char *message, void *userdata)
{
	(void) context; (void) file; (void) line; (void) function;
	if (level <= DC_LOGLEVEL_WARNING) {
		dcb_session_t *session = userdata;
		snprintf (session->log, sizeof (session->log), "%s", message);
	}
}

/* ---------- Une plongée en JSON ---------- */

typedef struct dcb_samples_t {
	dcb_text_t *text;
	int open;
	int count;
} dcb_samples_t;

static void
sample_received (dc_sample_type_t type, const dc_sample_value_t *value, void *userdata)
{
	dcb_samples_t *samples = userdata;
	switch (type) {
	case DC_SAMPLE_TIME:
		/* Un nouveau point commence : on ferme le précédent. */
		if (samples->open)
			text_append (samples->text, "}");
		text_append (samples->text, "%s{\"t\":%u", samples->count > 0 ? "," : "", value->time / 1000);
		samples->open = 1;
		samples->count++;
		break;
	case DC_SAMPLE_DEPTH:
		if (samples->open)
			text_append (samples->text, ",\"d\":%.2f", value->depth);
		break;
	case DC_SAMPLE_TEMPERATURE:
		if (samples->open)
			text_append (samples->text, ",\"temp\":%.1f", value->temperature);
		break;
	default:
		break;
	}
}

static const char *
dive_mode_name (dc_divemode_t mode)
{
	switch (mode) {
	case DC_DIVEMODE_FREEDIVE: return "FREEDIVE";
	case DC_DIVEMODE_GAUGE: return "GAUGE";
	case DC_DIVEMODE_OC: return "OC";
	case DC_DIVEMODE_CCR: return "CCR";
	case DC_DIVEMODE_SCR: return "SCR";
	default: return NULL;
	}
}

static char *
dive_json (dc_device_t *device, const unsigned char *data, unsigned int size,
	const unsigned char *fingerprint, unsigned int fsize)
{
	dc_parser_t *parser = NULL;
	if (dc_parser_new (&parser, device, data, size) != DC_STATUS_SUCCESS)
		return NULL;

	dcb_text_t text = {0};
	text_append (&text, "{\"fingerprint\":\"");
	for (unsigned int i = 0; i < fsize; i++)
		text_append (&text, "%02x", fingerprint[i]);
	text_append (&text, "\"");

	dc_datetime_t datetime = {0};
	if (dc_parser_get_datetime (parser, &datetime) == DC_STATUS_SUCCESS) {
		/* L'heure de l'ordinateur, c'est-à-dire l'heure locale du site. */
		text_append (&text, ",\"datetime\":\"%04d-%02d-%02dT%02d:%02d:%02d\"",
			datetime.year, datetime.month, datetime.day, datetime.hour, datetime.minute, datetime.second);
	}

	unsigned int divetime = 0;
	if (dc_parser_get_field (parser, DC_FIELD_DIVETIME, 0, &divetime) == DC_STATUS_SUCCESS)
		text_append (&text, ",\"durationS\":%u", divetime);

	double maxdepth = 0;
	if (dc_parser_get_field (parser, DC_FIELD_MAXDEPTH, 0, &maxdepth) == DC_STATUS_SUCCESS)
		text_append (&text, ",\"maxDepthM\":%.2f", maxdepth);

	double temperature = 0;
	if (dc_parser_get_field (parser, DC_FIELD_TEMPERATURE_MINIMUM, 0, &temperature) == DC_STATUS_SUCCESS)
		text_append (&text, ",\"minTempC\":%.1f", temperature);

	dc_divemode_t divemode = DC_DIVEMODE_OC;
	if (dc_parser_get_field (parser, DC_FIELD_DIVEMODE, 0, &divemode) == DC_STATUS_SUCCESS && dive_mode_name (divemode))
		text_append (&text, ",\"diveMode\":\"%s\"", dive_mode_name (divemode));

	unsigned int gasmixes = 0;
	if (dc_parser_get_field (parser, DC_FIELD_GASMIX_COUNT, 0, &gasmixes) == DC_STATUS_SUCCESS && gasmixes > 0) {
		text_append (&text, ",\"gasmixes\":[");
		unsigned int written = 0;
		for (unsigned int i = 0; i < gasmixes; i++) {
			dc_gasmix_t gasmix = {0};
			if (dc_parser_get_field (parser, DC_FIELD_GASMIX, i, &gasmix) != DC_STATUS_SUCCESS)
				continue;
			text_append (&text, "%s{\"o2\":%.3f,\"he\":%.3f}", written++ > 0 ? "," : "", gasmix.oxygen, gasmix.helium);
		}
		text_append (&text, "]");
	}

	unsigned int tanks = 0;
	if (dc_parser_get_field (parser, DC_FIELD_TANK_COUNT, 0, &tanks) == DC_STATUS_SUCCESS && tanks > 0) {
		text_append (&text, ",\"tanks\":[");
		unsigned int written = 0;
		for (unsigned int i = 0; i < tanks; i++) {
			dc_tank_t tank = {0};
			if (dc_parser_get_field (parser, DC_FIELD_TANK, i, &tank) != DC_STATUS_SUCCESS)
				continue;
			text_append (&text, "%s{", written++ > 0 ? "," : "");
			if (tank.gasmix != DC_GASMIX_UNKNOWN)
				text_append (&text, "\"gasmix\":%u,", tank.gasmix);
			if (tank.type != DC_TANKVOLUME_NONE)
				text_append (&text, "\"volumeL\":%.1f,", tank.volume);
			text_append (&text, "\"beginBar\":%.0f,\"endBar\":%.0f}", tank.beginpressure, tank.endpressure);
		}
		text_append (&text, "]");
	}

	text_append (&text, ",\"samples\":[");
	dcb_samples_t samples = {&text, 0, 0};
	dc_parser_samples_foreach (parser, sample_received, &samples);
	if (samples.open)
		text_append (&text, "}");
	text_append (&text, "]}");

	dc_parser_destroy (parser);
	return text_finish (&text);
}

/* ---------- Le téléchargement ---------- */

typedef struct dcb_download_t {
	dcb_session_t *session;
	dc_device_t *device;
} dcb_download_t;

static int
dive_received (const unsigned char *data, unsigned int size, const unsigned char *fingerprint,
	unsigned int fsize, void *userdata)
{
	dcb_download_t *download = userdata;
	const dcb_callbacks_t *callbacks = download->session->callbacks;
	char *json = dive_json (download->device, data, size, fingerprint, fsize);
	int keep_going = 1;
	if (json && callbacks && callbacks->on_dive)
		keep_going = callbacks->on_dive (callbacks->userdata, json);
	dcb_free (json);
	if (!keep_going)
		download->session->stopped = 1;
	return keep_going;
}

static void
event_received (dc_device_t *device, dc_event_type_t event, const void *data, void *userdata)
{
	(void) device;
	const dcb_callbacks_t *callbacks = ((dcb_session_t *) userdata)->callbacks;
	if (callbacks == NULL)
		return;
	if (event == DC_EVENT_PROGRESS && callbacks->on_progress) {
		const dc_event_progress_t *progress = data;
		callbacks->on_progress (callbacks->userdata, progress->current, progress->maximum);
	} else if (event == DC_EVENT_DEVINFO && callbacks->on_devinfo) {
		const dc_event_devinfo_t *devinfo = data;
		callbacks->on_devinfo (callbacks->userdata, devinfo->model, devinfo->firmware, devinfo->serial);
	}
}

static int
cancel_requested (void *userdata)
{
	const dcb_callbacks_t *callbacks = ((dcb_session_t *) userdata)->callbacks;
	return callbacks && callbacks->cancelled && callbacks->cancelled (callbacks->userdata);
}

static dc_descriptor_t *
find_descriptor (const char *vendor, const char *product)
{
	dc_iterator_t *iterator = NULL;
	dc_descriptor_t *descriptor = NULL;
	if (dc_descriptor_iterator_new (&iterator, NULL) != DC_STATUS_SUCCESS)
		return NULL;
	while (dc_iterator_next (iterator, &descriptor) == DC_STATUS_SUCCESS) {
		if ((dc_descriptor_get_transports (descriptor) & DC_TRANSPORT_BLE) &&
			strcasecmp (dc_descriptor_get_vendor (descriptor), vendor) == 0 &&
			strcasecmp (dc_descriptor_get_product (descriptor), product) == 0) {
			dc_iterator_free (iterator);
			return descriptor;
		}
		dc_descriptor_free (descriptor);
	}
	dc_iterator_free (iterator);
	return NULL;
}

/* « 0a1b… » → octets. Renvoie le nombre d'octets, ou 0 si le texte n'est pas valide. */
static size_t
hex_to_bytes (const char *hex, unsigned char *bytes, size_t capacity)
{
	size_t length = hex ? strlen (hex) : 0;
	if (length == 0 || length % 2 != 0 || length / 2 > capacity)
		return 0;
	for (size_t i = 0; i < length / 2; i++) {
		unsigned int byte = 0;
		if (sscanf (hex + 2 * i, "%2x", &byte) != 1)
			return 0;
		bytes[i] = (unsigned char) byte;
	}
	return length / 2;
}

static int
fail (int code, char *error, size_t error_size, const char *message, const dcb_session_t *session)
{
	if (error && error_size > 0) {
		if (session && session->log[0])
			snprintf (error, error_size, "%s (%s)", message, session->log);
		else
			snprintf (error, error_size, "%s", message);
	}
	return code;
}

int
dcb_download (const char *vendor, const char *product, const dcb_transport_t *transport,
	const char *fingerprint_hex, const dcb_callbacks_t *callbacks, char *error, size_t error_size)
{
	if (error && error_size > 0)
		error[0] = '\0';
	if (vendor == NULL || product == NULL || transport == NULL || transport->read == NULL || transport->write == NULL)
		return fail (DCB_DOWNLOAD_FAILED, error, error_size, "Paramètres invalides", NULL);

	dc_descriptor_t *descriptor = find_descriptor (vendor, product);
	if (descriptor == NULL)
		return fail (DCB_UNSUPPORTED_MODEL, error, error_size, "Modèle non pris en charge en Bluetooth", NULL);

	dcb_session_t session = {transport, callbacks, -1, {0}, 0};
	dc_context_t *context = NULL;
	dc_iostream_t *iostream = NULL;
	dc_device_t *device = NULL;
	int result = DCB_OK;

	if (dc_context_new (&context) != DC_STATUS_SUCCESS) {
		dc_descriptor_free (descriptor);
		return fail (DCB_DOWNLOAD_FAILED, error, error_size, "Mémoire insuffisante", NULL);
	}
	dc_context_set_loglevel (context, DC_LOGLEVEL_WARNING);
	dc_context_set_logfunc (context, log_message, &session);

	dc_custom_cbs_t io = {0};
	io.set_timeout = io_set_timeout;
	io.read = io_read;
	io.write = io_write;
	io.ioctl = io_ioctl;
	io.purge = io_purge;
	io.sleep = io_sleep;

	if (dc_custom_open (&iostream, context, DC_TRANSPORT_BLE, &io, &session) != DC_STATUS_SUCCESS) {
		result = fail (DCB_CONNECTION_FAILED, error, error_size, "Lien Bluetooth impossible à ouvrir", &session);
		goto cleanup;
	}

	dc_status_t status = dc_device_open (&device, context, descriptor, iostream);
	if (status != DC_STATUS_SUCCESS) {
		/* Annuler ferme le lien : ce n'est pas une panne. */
		if (cancel_requested (&session)) {
			result = DCB_CANCELLED;
			goto cleanup;
		}
		result = fail (DCB_CONNECTION_FAILED, error, error_size, "L'ordinateur de plongée ne répond pas", &session);
		goto cleanup;
	}

	unsigned char fingerprint[64];
	size_t fingerprint_size = hex_to_bytes (fingerprint_hex, fingerprint, sizeof (fingerprint));
	if (fingerprint_size > 0)
		dc_device_set_fingerprint (device, fingerprint, (unsigned int) fingerprint_size);
	dc_device_set_events (device, DC_EVENT_PROGRESS | DC_EVENT_DEVINFO, event_received, &session);
	dc_device_set_cancel (device, cancel_requested, &session);

	dcb_download_t download = {&session, device};
	status = dc_device_foreach (device, dive_received, &download);
	if (session.stopped || status == DC_STATUS_CANCELLED || (status != DC_STATUS_SUCCESS && cancel_requested (&session)))
		result = DCB_CANCELLED;
	else if (status != DC_STATUS_SUCCESS)
		result = fail (DCB_DOWNLOAD_FAILED, error, error_size, "Le téléchargement s'est interrompu", &session);

cleanup:
	if (device)
		dc_device_close (device);
	if (iostream)
		dc_iostream_close (iostream);
	dc_context_free (context);
	dc_descriptor_free (descriptor);
	return result;
}
