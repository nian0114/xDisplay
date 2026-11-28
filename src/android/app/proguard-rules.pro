# kotlinx.serialization 生成的序列化器依赖反射式查找，保留协议数据类。
-keepattributes *Annotation*, InnerClasses
-dontnote kotlinx.serialization.**
-keep,includedescriptorclasses class com.xdisplay.protocol.**$$serializer { *; }
-keepclassmembers class com.xdisplay.protocol.** { *** Companion; }
-keepclasseswithmembers class com.xdisplay.protocol.** { kotlinx.serialization.KSerializer serializer(...); }
# BouncyCastle 仅使用轻量级 API，不依赖 Provider 机制。
-dontwarn org.bouncycastle.**
-dontwarn okhttp3.internal.platform.**
-dontwarn org.conscrypt.**
-dontwarn org.openjsse.**
