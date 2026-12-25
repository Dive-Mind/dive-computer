# Le C appelle ces classes par leur nom (jni_bridge.c) : une version réduite de l'app ne doit ni les renommer ni les retirer.
-keep class expo.modules.divecomputer.BleLink { *; }
-keep class expo.modules.divecomputer.NativeBridge { *; }
-keep interface expo.modules.divecomputer.DownloadListener { *; }
-keepclassmembers class * implements expo.modules.divecomputer.DownloadListener { *; }
