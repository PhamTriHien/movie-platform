-keep class com.movieplatform.movie_client_app.** { *; }

-keep class io.flutter.app.** { *; }
-keep class io.flutter.embedding.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.plugins.** { *; }

-keep class androidx.media3.** { *; }
-keep interface androidx.media3.** { *; }
-keepclassmembers class * extends androidx.media3.exoplayer.offline.DownloadService {
    public <init>(...);
}
-keepclassmembers class * implements androidx.media3.exoplayer.source.MediaSource$Factory {
    public <init>(...);
}
-keepclassmembers class * implements androidx.media3.exoplayer.offline.Downloader {
    public <init>(...);
}
-keep class androidx.tvprovider.** { *; }
-keep class android.media.MediaDrm** { *; }
-keep class android.media.audiofx.** { *; }

-keep class kotlin.Metadata { *; }
-keepattributes *Annotation*,Signature,InnerClasses,EnclosingMethod,RuntimeVisibleAnnotations,RuntimeVisibleParameterAnnotations
-keepclassmembers class * {
    @androidx.annotation.Keep *;
}

-keep class com.google.gson.** { *; }
-keep class * implements com.google.gson.TypeAdapter
-keep class * implements com.google.gson.TypeAdapterFactory
-keep class * implements com.google.gson.JsonSerializer
-keep class * implements com.google.gson.JsonDeserializer
-keep class com.android.billingclient.** { *; }

-dontwarn com.google.android.play.core.**
-dontwarn com.google.errorprone.annotations.**
-dontwarn javax.annotation.**
-dontwarn org.checkerframework.**
