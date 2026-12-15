# Keep RUVO native Android components (MainActivity, RuvoRingEngine, RuvoRingService, RuvoFirebaseMessagingService)
-keep class com.blackdelivery.black_delivery_app.** { *; }

# Keep Flutter embedding & JNI callbacks
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }

# Preserve source file & line numbers for Firebase Crashlytics stack traces
-keepattributes SourceFile,LineNumberTable
-renamesourcefileattribute SourceFile

# Suppress harmless warnings from optional transitive annotations & Flutter Play Store deferred components
-dontwarn com.google.errorprone.annotations.**
-dontwarn javax.annotation.**
-dontwarn com.google.android.play.core.**
