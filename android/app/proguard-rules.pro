# Strip verbose/debug logs in release APK for minimal footprint
-assumenosideeffects class android.util.Log {
    public static int v(...);
    public static int d(...);
    public static int i(...);
}
