# kotlinx.serialization keeps its own rules in the library. Saved files and server answers use generated serializers
# only, so nothing here needs reflection.
-dontwarn org.conscrypt.**
-dontwarn org.bouncycastle.**
-dontwarn org.openjsse.**
