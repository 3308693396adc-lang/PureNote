# Firebase discovers these ML Kit registrars by their manifest class names and
# invokes their public zero-argument constructors reflectively at startup.
-keep class com.google.mlkit.** implements com.google.firebase.components.ComponentRegistrar {
    public <init>();
}
-keep class com.google.mlkit.** { *; }

# Keep native bridge entrypoints, Android services, and MethodChannel handlers.
-keep class app.recording.recording.** { *; }

# Keep JNI wrappers used by Flutter embedding and active plugins.
-keep class io.flutter.embedding.engine.FlutterJNI { *; }
-keep class io.flutter.plugins.** { *; }
-keep class com.mr.flutter.plugin.filepicker.** { *; }

# Keep Android WebView JavascriptInterface methods and crash-guard WebViewClient callbacks.
-keepclassmembers class * {
    @android.webkit.JavascriptInterface <methods>;
}
-keepclassmembers class * extends android.webkit.WebViewClient {
    public boolean onRenderProcessGone(android.webkit.WebView, android.webkit.RenderProcessGoneDetail);
}

# Keep security/crypto reflection classes if loaded by plugins or AndroidX.
-keep class androidx.security.crypto.** { *; }
-keep class com.google.crypto.tink.** { *; }

-dontwarn com.google.errorprone.annotations.**
-dontwarn javax.annotation.**
