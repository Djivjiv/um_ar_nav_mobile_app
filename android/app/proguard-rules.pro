# Unity calls UnityBridge.onUnityMessage(String) by name (AndroidJavaClass
# .CallStatic), so release shrinking must keep it.
-keep class com.example.um_ar_mobile_app.UnityBridge {
    public static void onUnityMessage(java.lang.String);
}
