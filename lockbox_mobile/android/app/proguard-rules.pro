# Keep Flutter embedding, app activity & plugin registrant
-keep class com.example.lockbox_mobile.** { *; }
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }

# Keep Google Tink & AndroidX Security Crypto (used by flutter_secure_storage)
-keep class com.google.crypto.tink.** { *; }
-keep class androidx.security.crypto.** { *; }
-dontwarn com.google.crypto.tink.**
-dontwarn androidx.security.crypto.**

# Keep SQLite3 FFI / native bindings
-keep class com.tekartik.sqflite.** { *; }
-keep class eu.simonbinder.sqlite3_flutter_libs.** { *; }
-dontwarn java.lang.invoke.**

# Suppress optional Play Core deferred component references in Flutter embedding
-dontwarn com.google.android.play.core.splitcompat.**
-dontwarn com.google.android.play.core.splitinstall.**
-dontwarn com.google.android.play.core.tasks.**
