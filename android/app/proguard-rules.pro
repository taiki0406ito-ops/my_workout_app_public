
# ===== Flutter =====
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }

# ===== AdMob / Google Mobile Ads =====
-keep class com.google.android.gms.ads.** { *; }
-keep class com.google.ads.** { *; }

# ===== Firebase =====
-keep class com.google.firebase.** { *; }
-keep class com.google.android.gms.** { *; }

# ===== Kotlin =====
-keep class kotlin.** { *; }
-keepattributes *Annotation*
-keepattributes Signature
-keepattributes InnerClasses
-keepattributes EnclosingMethod
