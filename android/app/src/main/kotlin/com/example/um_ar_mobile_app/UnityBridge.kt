package com.example.um_ar_mobile_app

import android.Manifest
import android.app.Activity
import android.app.ActivityManager
import android.app.Application
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.lang.ref.WeakReference

/**
 * Bridges Flutter to a Unity AR player exported as an Android Library
 * (.aar) and launched as its own Activity — no flutter_unity_widget
 * (that package's bundled build.gradle calls the defunct jcenter()
 * repository and cannot build under this project's Android Gradle Plugin;
 * see the `unity-ar-blocked` note on the Flutter side).
 *
 * The Unity classes are only ever referenced by fully-qualified string name
 * via reflection (never imported directly), so this file compiles and runs
 * without the export in android/unityLibrary; every call then answers
 * "Unity not available" instead of crashing.
 *
 * Flutter → Unity: [sendToUnity], i.e.
 * `UnityPlayer.UnitySendMessage("FlutterBridge", "OnFlutterMessage", json)`.
 * Unity → Flutter: Unity calls the static [onUnityMessage] (keep rule in
 * proguard-rules.pro), which forwards to the event channel.
 *
 * The Unity player is never finished from here: Unity's Exit button
 * (`exit`), `stopNavigation` and `hideUnity` all *hide* it by bringing
 * Flutter's task back to the front ([hideUnity]). Unity keeps its state;
 * `startIndoorNavigation` shows it again (singleTask → onNewIntent, so no
 * new `ready`).
 */
object UnityBridge : MethodChannel.MethodCallHandler, EventChannel.StreamHandler {
    private const val METHOD_CHANNEL = "com.um.arnav/unity"
    private const val EVENT_CHANNEL = "com.um.arnav/unity_events"
    private const val UNITY_ACTIVITY_CLASS = "com.unity3d.player.UnityPlayerGameActivity"
    private const val UNITY_PLAYER_CLASS = "com.unity3d.player.UnityPlayer"
    private const val UNITY_GAME_OBJECT = "FlutterBridge"
    private const val UNITY_METHOD = "OnFlutterMessage"
    private const val UNITY_NOT_AVAILABLE = "Unity not available"
    private const val CLEAR_MESSAGE = """{"type":"clear"}"""
    private const val EXIT_EVENT = "exit"
    private const val TAG = "UnityBridge"

    private const val CAMERA_REQUEST_CODE = 7301

    private var activity: Activity? = null
    private var eventSink: EventChannel.EventSink? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    /** The Unity player while it exists, shown or hidden ([isUnityRunning]). */
    private var unityActivity: WeakReference<Activity>? = null

    /**
     * MainActivity's task, recorded in [attach]. MainActivity has
     * `taskAffinity=""` and Unity is singleTask in the package's task, so they
     * are two tasks; [hideUnity] brings this one to the front.
     */
    private var flutterTaskId: Int = -1
    private var tracking = false

    /** The Flutter call waiting for the camera permission dialog. */
    private var pendingCameraResult: MethodChannel.Result? = null

    /** Call from MainActivity.configureFlutterEngine(). */
    fun attach(activity: Activity, engine: FlutterEngine) {
        this.activity = activity
        flutterTaskId = activity.taskId
        if (!tracking) {
            activity.application.registerActivityLifecycleCallbacks(UnityActivityTracker)
            tracking = true
        }
        MethodChannel(engine.dartExecutor.binaryMessenger, METHOD_CHANNEL)
            .setMethodCallHandler(this)
        EventChannel(engine.dartExecutor.binaryMessenger, EVENT_CHANNEL)
            .setStreamHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isUnityAvailable" -> result.success(isUnityPlayerPresent())
            "startOutdoorNavigation" -> launchUnity("start_outdoor", call.arguments, result)
            "startIndoorNavigation" -> launchUnity("start_indoor", call.arguments, result)
            "stopNavigation" -> stopUnity(result)
            "hideUnity" -> {
                hideUnity()
                result.success(true)
            }
            "isUnityRunning" -> result.success(isUnityRunning())
            "sendToUnity" -> {
                val json = call.arguments as? String
                if (json == null) {
                    result.error("BAD_ARGUMENT", "sendToUnity expects a JSON string", null)
                    return
                }
                val error = sendToUnity(json)
                if (error == null) result.success(true)
                else result.error("UNITY_NOT_AVAILABLE", error, null)
            }
            "cameraPermission" -> result.success(cameraStatus(afterRequest = false))
            "requestCameraPermission" -> requestCamera(result)
            else -> result.notImplemented()
        }
    }

    // ── Camera permission, checked before Unity opens ──────────────────
    // Framework APIs only (API 23+); below that it is granted at install.
    // "granted", "denied", or "permanentlyDenied" — Android only tells the
    // last one after a request: refused and no rationale to show.

    private fun cameraStatus(afterRequest: Boolean): String {
        val act = activity ?: return "denied"
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return "granted"
        if (act.checkSelfPermission(Manifest.permission.CAMERA) ==
            PackageManager.PERMISSION_GRANTED
        ) return "granted"
        return if (afterRequest &&
            !act.shouldShowRequestPermissionRationale(Manifest.permission.CAMERA)
        ) "permanentlyDenied" else "denied"
    }

    private fun requestCamera(result: MethodChannel.Result) {
        val act = activity
        if (act == null || Build.VERSION.SDK_INT < Build.VERSION_CODES.M ||
            cameraStatus(afterRequest = false) == "granted"
        ) {
            result.success(cameraStatus(afterRequest = false))
            return
        }
        // A second request while the dialog is up answers the first.
        pendingCameraResult?.success(cameraStatus(afterRequest = false))
        pendingCameraResult = result
        act.requestPermissions(arrayOf(Manifest.permission.CAMERA), CAMERA_REQUEST_CODE)
    }

    /** Call from MainActivity.onRequestPermissionsResult(). */
    fun onRequestPermissionsResult(requestCode: Int) {
        if (requestCode != CAMERA_REQUEST_CODE) return
        val result = pendingCameraResult ?: return
        pendingCameraResult = null
        result.success(cameraStatus(afterRequest = true))
    }

    private fun isUnityPlayerPresent(): Boolean {
        return try {
            Class.forName(UNITY_ACTIVITY_CLASS)
            true
        } catch (e: ClassNotFoundException) {
            false
        }
    }

    private fun launchUnity(kind: String, arguments: Any?, result: MethodChannel.Result) {
        val act = activity
        if (act == null) {
            result.error("NO_ACTIVITY", "MainActivity not attached", null)
            return
        }
        try {
            val unityClass = Class.forName(UNITY_ACTIVITY_CLASS)
            val json = JSONObject((arguments as? Map<*, *>) ?: emptyMap<Any, Any>())
            val intent = Intent(act, unityClass)
            intent.putExtra("kind", kind)
            intent.putExtra("routeData", json.toString())
            act.startActivity(intent)
            result.success(true)
        } catch (e: ClassNotFoundException) {
            emitEvent(
                mapOf(
                    "event" to "error",
                    "message" to ("Unity library not found. Export Unity as an " +
                        "Android Library (.aar), add it under android/unityLibrary, " +
                        "wire it into android/app/build.gradle, and rebuild."),
                ),
            )
            result.success(false)
        } catch (e: Exception) {
            emitEvent(mapOf("event" to "error", "message" to (e.message ?: "Unity launch failed")))
            result.success(false)
        }
    }

    /**
     * `UnityPlayer.UnitySendMessage("FlutterBridge", "OnFlutterMessage", json)`
     * by reflection. Null when sent; otherwise why not — the class is missing,
     * or Unity's native side isn't loaded (a LinkageError, hence Throwable).
     */
    fun sendToUnity(json: String): String? {
        val method = try {
            Class.forName(UNITY_PLAYER_CLASS).getMethod(
                "UnitySendMessage",
                String::class.java,
                String::class.java,
                String::class.java,
            )
        } catch (e: Throwable) {
            return UNITY_NOT_AVAILABLE
        }
        return try {
            method.invoke(null, UNITY_GAME_OBJECT, UNITY_METHOD, json)
            null
        } catch (e: Throwable) {
            "$UNITY_NOT_AVAILABLE: ${(e.cause ?: e).message ?: e.javaClass.simpleName}"
        }
    }

    /** Sends `clear`, then hides the Unity player. It is never finished. */
    private fun stopUnity(result: MethodChannel.Result) {
        sendToUnity(CLEAR_MESSAGE)
        hideUnity()
        result.success(true)
    }

    /** The Unity player's activity exists (shown, or hidden behind Flutter). */
    private fun isUnityRunning(): Boolean {
        val unity = unityActivity?.get() ?: return false
        return !unity.isFinishing && !unity.isDestroyed
    }

    /**
     * Brings Flutter's task (recorded in [attach]) to the front with
     * `ActivityManager.appTasks` + `moveToFront()`. Unity's task stays alive
     * behind it. MainActivity is never started from Unity's task. Main
     * thread only.
     */
    fun hideUnity() {
        val act = activity
        if (act == null) {
            Log.d(TAG, "hideUnity: no MainActivity attached")
            return
        }
        val taskId = if (act.taskId != -1) act.taskId else flutterTaskId
        try {
            val am = act.getSystemService(ActivityManager::class.java)
            val task = am?.appTasks?.firstOrNull { it.taskInfo.taskId == taskId }
            if (task == null) {
                Log.d(TAG, "hideUnity: Flutter task $taskId not found in appTasks")
                return
            }
            task.moveToFront()
            Log.d(TAG, "hideUnity: moved Flutter task $taskId to front")
        } catch (e: Exception) {
            Log.d(TAG, "hideUnity failed: ${e.message}")
        }
    }

    /**
     * Unity → Flutter. Unity calls this from its own thread, e.g.
     * `new AndroidJavaClass("com.example.um_ar_mobile_app.UnityBridge")
     * .CallStatic("onUnityMessage", json)`. The JSON's `type` becomes the
     * event name; malformed JSON becomes an `error` event. Unity's `exit`
     * (its Exit button or Back key) also hides Unity here, so the app comes
     * to the front even if Flutter is slow to answer.
     */
    @JvmStatic
    fun onUnityMessage(json: String) {
        val payload: Map<String, Any?> = try {
            val map = jsonObjectToMap(JSONObject(json))
            if (map.containsKey("event")) map else map + ("event" to map["type"])
        } catch (e: Exception) {
            mapOf("event" to "error", "message" to "Malformed Unity message: $json")
        }
        if (payload["event"] == EXIT_EVENT) mainHandler.post { hideUnity() }
        mainHandler.post { emitEvent(payload) }
    }

    private fun jsonObjectToMap(obj: JSONObject): Map<String, Any?> {
        val map = LinkedHashMap<String, Any?>()
        for (key in obj.keys()) map[key] = jsonValue(obj.get(key))
        return map
    }

    private fun jsonValue(value: Any?): Any? = when (value) {
        JSONObject.NULL, null -> null
        is JSONObject -> jsonObjectToMap(value)
        is JSONArray -> List(value.length()) { jsonValue(value.get(it)) }
        else -> value
    }

    /** Forwards an event to Flutter. Main thread only. */
    fun emitEvent(payload: Map<String, Any?>) {
        eventSink?.success(payload)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    /** Remembers the Unity player's activity while it is open. */
    private object UnityActivityTracker : Application.ActivityLifecycleCallbacks {
        private fun isUnity(activity: Activity): Boolean = try {
            Class.forName(UNITY_ACTIVITY_CLASS).isInstance(activity)
        } catch (e: Throwable) {
            false
        }

        override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) {
            if (isUnity(activity)) unityActivity = WeakReference(activity)
        }

        override fun onActivityDestroyed(activity: Activity) {
            if (unityActivity?.get() === activity) unityActivity = null
        }

        override fun onActivityStarted(activity: Activity) {}
        override fun onActivityResumed(activity: Activity) {}
        override fun onActivityPaused(activity: Activity) {}
        override fun onActivityStopped(activity: Activity) {}
        override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) {}
    }
}
