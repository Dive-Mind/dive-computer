/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * Copyright (C) 2026 DiveMind
 *
 * Lien entre Kotlin (NativeBridge.kt) et le pont C commun (dc_bridge.h).
 * Le téléchargement tourne sur un fil Kotlin : chaque appel de libdivecomputer vers le lien Bluetooth
 * repasse par ce fil, avec le même JNIEnv.
 * Licence LGPL 2.1, comme libdivecomputer.
 */

#include <jni.h>
#include <stdlib.h>
#include <string.h>

#include "dc_bridge.h"

typedef struct jni_session_t {
	JNIEnv *env;
	jobject link;
	jobject listener;
	jmethodID read;
	jmethodID write;
	jmethodID purge;
	jmethodID read_characteristic;
	jmethodID write_characteristic;
	jmethodID on_progress;
	jmethodID on_device_info;
	jmethodID on_dive;
	jmethodID is_cancelled;
} jni_session_t;

/* Une exception Kotlin pendant un appel compte comme une erreur, sans interrompre libdivecomputer. */
static int
failed (JNIEnv *env)
{
	if ((*env)->ExceptionCheck (env)) {
		(*env)->ExceptionClear (env);
		return 1;
	}
	return 0;
}

static jstring
new_string (JNIEnv *env, const char *value)
{
	return (*env)->NewStringUTF (env, value ? value : "");
}

/* ---------- Le lien Bluetooth (BleLink.kt) ---------- */

static int
link_read (void *userdata, void *data, size_t size, size_t *actual, int timeout)
{
	jni_session_t *session = userdata;
	JNIEnv *env = session->env;
	*actual = 0;
	jbyteArray buffer = (*env)->NewByteArray (env, (jsize) size);
	if (buffer == NULL)
		return DCB_READ_ERROR;
	/* BleLink.read renvoie le nombre d'octets lus, -1 si le délai est dépassé, -2 en cas d'erreur. */
	jint result = (*env)->CallIntMethod (env, session->link, session->read, buffer, (jint) timeout);
	if (failed (env))
		result = -2;
	if (result >= 0) {
		(*env)->GetByteArrayRegion (env, buffer, 0, result, data);
		*actual = (size_t) result;
	}
	(*env)->DeleteLocalRef (env, buffer);
	return result >= 0 ? DCB_READ_OK : result == -1 ? DCB_READ_TIMEOUT : DCB_READ_ERROR;
}

static int
link_write (void *userdata, const void *data, size_t size)
{
	jni_session_t *session = userdata;
	JNIEnv *env = session->env;
	jbyteArray bytes = (*env)->NewByteArray (env, (jsize) size);
	if (bytes == NULL)
		return -1;
	(*env)->SetByteArrayRegion (env, bytes, 0, (jsize) size, data);
	jboolean ok = (*env)->CallBooleanMethod (env, session->link, session->write, bytes);
	int error = failed (env);
	(*env)->DeleteLocalRef (env, bytes);
	return ok && !error ? 0 : -1;
}

static void
link_purge (void *userdata)
{
	jni_session_t *session = userdata;
	(*session->env)->CallVoidMethod (session->env, session->link, session->purge);
	failed (session->env);
}

static int
link_read_characteristic (void *userdata, const char *uuid, void *data, size_t size)
{
	jni_session_t *session = userdata;
	JNIEnv *env = session->env;
	jstring text = new_string (env, uuid);
	jbyteArray value = (*env)->CallObjectMethod (env, session->link, session->read_characteristic, text, (jint) size);
	(*env)->DeleteLocalRef (env, text);
	if (failed (env) || value == NULL)
		return -1;
	jsize length = (*env)->GetArrayLength (env, value);
	if ((size_t) length > size)
		length = (jsize) size;
	(*env)->GetByteArrayRegion (env, value, 0, length, data);
	(*env)->DeleteLocalRef (env, value);
	return (int) length;
}

static int
link_write_characteristic (void *userdata, const char *uuid, const void *data, size_t size)
{
	jni_session_t *session = userdata;
	JNIEnv *env = session->env;
	jstring text = new_string (env, uuid);
	jbyteArray bytes = (*env)->NewByteArray (env, (jsize) size);
	if (bytes == NULL) {
		(*env)->DeleteLocalRef (env, text);
		return -1;
	}
	(*env)->SetByteArrayRegion (env, bytes, 0, (jsize) size, data);
	jboolean ok = (*env)->CallBooleanMethod (env, session->link, session->write_characteristic, text, bytes);
	int error = failed (env);
	(*env)->DeleteLocalRef (env, text);
	(*env)->DeleteLocalRef (env, bytes);
	return ok && !error ? 0 : -1;
}

/* ---------- Ce que le téléchargement signale (DownloadListener) ---------- */

static void
on_progress (void *userdata, unsigned int current, unsigned int maximum)
{
	jni_session_t *session = userdata;
	(*session->env)->CallVoidMethod (session->env, session->listener, session->on_progress, (jlong) current, (jlong) maximum);
	failed (session->env);
}

static void
on_device_info (void *userdata, unsigned int model, unsigned int firmware, unsigned int serial)
{
	jni_session_t *session = userdata;
	(*session->env)->CallVoidMethod (session->env, session->listener, session->on_device_info,
		(jlong) model, (jlong) firmware, (jlong) serial);
	failed (session->env);
}

static int
on_dive (void *userdata, const char *json)
{
	jni_session_t *session = userdata;
	JNIEnv *env = session->env;
	jstring text = new_string (env, json);
	jboolean keep_going = (*env)->CallBooleanMethod (env, session->listener, session->on_dive, text);
	int error = failed (env);
	(*env)->DeleteLocalRef (env, text);
	return keep_going && !error;
}

static int
is_cancelled (void *userdata)
{
	jni_session_t *session = userdata;
	jboolean cancelled = (*session->env)->CallBooleanMethod (session->env, session->listener, session->is_cancelled);
	return failed (session->env) || cancelled;
}

/* ---------- Les fonctions de NativeBridge.kt ---------- */

JNIEXPORT jstring JNICALL
Java_expo_modules_divecomputer_NativeBridge_version (JNIEnv *env, jobject self)
{
	(void) self;
	return new_string (env, dcb_version ());
}

JNIEXPORT jstring JNICALL
Java_expo_modules_divecomputer_NativeBridge_bleModels (JNIEnv *env, jobject self)
{
	(void) self;
	char *json = dcb_ble_models ();
	jstring result = new_string (env, json ? json : "[]");
	dcb_free (json);
	return result;
}

JNIEXPORT jstring JNICALL
Java_expo_modules_divecomputer_NativeBridge_matchBleName (JNIEnv *env, jobject self, jstring name)
{
	(void) self;
	const char *text = (*env)->GetStringUTFChars (env, name, NULL);
	char *json = dcb_match_ble_name (text);
	(*env)->ReleaseStringUTFChars (env, name, text);
	jstring result = new_string (env, json ? json : "[]");
	dcb_free (json);
	return result;
}

/* Renvoie le code de dcb_download ; le message d'erreur va à listener.onError. */
JNIEXPORT jint JNICALL
Java_expo_modules_divecomputer_NativeBridge_download (JNIEnv *env, jobject self, jstring vendor, jstring product,
	jobject link, jstring fingerprint, jobject listener)
{
	(void) self;
	jclass link_class = (*env)->GetObjectClass (env, link);
	jclass listener_class = (*env)->GetObjectClass (env, listener);
	jni_session_t session = {
		env, link, listener,
		(*env)->GetMethodID (env, link_class, "read", "([BI)I"),
		(*env)->GetMethodID (env, link_class, "write", "([B)Z"),
		(*env)->GetMethodID (env, link_class, "purge", "()V"),
		(*env)->GetMethodID (env, link_class, "readCharacteristic", "(Ljava/lang/String;I)[B"),
		(*env)->GetMethodID (env, link_class, "writeCharacteristic", "(Ljava/lang/String;[B)Z"),
		(*env)->GetMethodID (env, listener_class, "onProgress", "(JJ)V"),
		(*env)->GetMethodID (env, listener_class, "onDeviceInfo", "(JJJ)V"),
		(*env)->GetMethodID (env, listener_class, "onDive", "(Ljava/lang/String;)Z"),
		(*env)->GetMethodID (env, listener_class, "isCancelled", "()Z"),
	};
	jmethodID on_error = (*env)->GetMethodID (env, listener_class, "onError", "(Ljava/lang/String;)V");
	jmethodID get_name = (*env)->GetMethodID (env, link_class, "getName", "()Ljava/lang/String;");
	if (failed (env) || !session.read || !session.write || !session.purge || !session.on_dive || !on_error || !get_name)
		return DCB_DOWNLOAD_FAILED;

	jstring name_text = (*env)->CallObjectMethod (env, link, get_name);
	const char *name = name_text ? (*env)->GetStringUTFChars (env, name_text, NULL) : NULL;
	const char *vendor_text = (*env)->GetStringUTFChars (env, vendor, NULL);
	const char *product_text = (*env)->GetStringUTFChars (env, product, NULL);
	const char *fingerprint_text = fingerprint ? (*env)->GetStringUTFChars (env, fingerprint, NULL) : NULL;

	dcb_transport_t transport = {
		&session, name, link_read, link_write, link_purge,
		session.read_characteristic ? link_read_characteristic : NULL,
		session.write_characteristic ? link_write_characteristic : NULL,
	};
	dcb_callbacks_t callbacks = {&session, on_progress, on_device_info, on_dive, is_cancelled};
	char error[300] = {0};

	int result = dcb_download (vendor_text, product_text, &transport, fingerprint_text, &callbacks, error, sizeof (error));
	if (result < 0) {
		jstring message = new_string (env, error);
		(*env)->CallVoidMethod (env, listener, on_error, message);
		failed (env);
		(*env)->DeleteLocalRef (env, message);
	}

	if (fingerprint_text)
		(*env)->ReleaseStringUTFChars (env, fingerprint, fingerprint_text);
	(*env)->ReleaseStringUTFChars (env, product, product_text);
	(*env)->ReleaseStringUTFChars (env, vendor, vendor_text);
	if (name)
		(*env)->ReleaseStringUTFChars (env, name_text, name);
	return result;
}
