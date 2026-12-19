#!/bin/bash
# Gera o projeto Android "Xadrez Assistente" (Android 9+ / API 28, tabuleiro + OCR da tela).
set -e
P=app/src/main/java/com/xadrez/assistente
mkdir -p "$P" app/src/main

cat > settings.gradle.kts <<'FIM'
pluginManagement {
    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}
dependencyResolutionManagement {
    repositories {
        google()
        mavenCentral()
    }
}
rootProject.name = "XadrezAssistente"
include(":app")
FIM

cat > build.gradle.kts <<'FIM'
plugins {
    id("com.android.application") version "8.5.2" apply false
    id("org.jetbrains.kotlin.android") version "1.9.24" apply false
}
FIM

cat > gradle.properties <<'FIM'
org.gradle.jvmargs=-Xmx3g
kotlin.code.style=official
FIM

cat > app/build.gradle.kts <<'FIM'
plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "com.xadrez.assistente"
    compileSdk = 34
    defaultConfig {
        applicationId = "com.xadrez.assistente"
        minSdk = 28
        targetSdk = 34
        versionCode = 3
        versionName = "1.2"
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
    packaging { jniLibs { useLegacyPackaging = true } }
}

dependencies {
    implementation("com.github.bhlangonijr:chesslib:1.3.3")
    implementation("com.google.android.gms:play-services-mlkit-text-recognition:19.0.1")
}
FIM

cat > app/src/main/AndroidManifest.xml <<'FIM'
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <uses-permission android:name="android.permission.SYSTEM_ALERT_WINDOW" />
    <uses-permission android:name="android.permission.FOREGROUND_SERVICE" />
    <uses-permission android:name="android.permission.FOREGROUND_SERVICE_MEDIA_PROJECTION" />
    <uses-permission android:name="android.permission.POST_NOTIFICATIONS" />

    <application
        android:label="Xadrez Assistente"
        android:theme="@android:style/Theme.Material.Light.NoActionBar">
        <activity
            android:name=".MainActivity"
            android:exported="true">
            <intent-filter>
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.LAUNCHER" />
            </intent-filter>
        </activity>
        <service
            android:name=".OverlayService"
            android:foregroundServiceType="mediaProjection"
            android:exported="false" />
    </application>
</manifest>
FIM

cat > $P/BoardReader.kt <<'FIM'
package com.xadrez.assistente

import android.graphics.Bitmap
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

/** Lê o tabuleiro de um print: acha o tabuleiro, casas ocupadas e luminância mediana. */
object BoardReader {
    class Obs(val occ: BooleanArray, val lum: IntArray, val occupiedCount: Int)

    private fun lum(p: Int): Int {
        val r = (p shr 16) and 255
        val g = (p shr 8) and 255
        val b = p and 255
        return (r * 299 + g * 587 + b * 114) / 1000
    }

    private fun lumAt(px: IntArray, w: Int, h: Int, x: Double, y: Double): Int {
        val xi = x.toInt().coerceIn(0, w - 1)
        val yi = y.toInt().coerceIn(0, h - 1)
        return lum(px[yi * w + xi])
    }

    private fun score(px: IntArray, w: Int, h: Int, left: Int, top: Int, q: Double): Double {
        var s = 0.0
        for (r in 0..7) for (c in 0..7) {
            val x0 = left + c * q
            val y0 = top + r * q
            val l = (
                lumAt(px, w, h, x0 + 0.06 * q, y0 + 0.50 * q) +
                lumAt(px, w, h, x0 + 0.94 * q, y0 + 0.50 * q) +
                lumAt(px, w, h, x0 + 0.50 * q, y0 + 0.05 * q) +
                lumAt(px, w, h, x0 + 0.50 * q, y0 + 0.95 * q)
            ) / 4.0
            s += if ((r + c) % 2 == 0) l else -l
        }
        return s / 64.0
    }

    fun read(bmp: Bitmap): Obs? {
        val w = bmp.width
        val h = bmp.height
        if (w >= h) return null
        val px = IntArray(w * h)
        bmp.getPixels(px, 0, w, 0, 0, w, h)

        var bestScore = -1e9
        var bestLeft = 0
        var bestTop = 0
        var bestSide = w
        val margins = intArrayOf(0, 4, 8, 12, 18, 24, 32, 45, 60)
        for (m in margins) {
            val side = w - 2 * m
            if (side < 120 || side > h) continue
            val q = side / 8.0
            var top = 0
            while (top <= h - side) {
                val s = score(px, w, h, m, top, q)
                if (s > bestScore) {
                    bestScore = s
                    bestLeft = m
                    bestTop = top
                    bestSide = side
                }
                top += 4
            }
        }
        val q0 = bestSide / 8.0
        var t = max(0, bestTop - 4)
        val tEnd = min(h - bestSide, bestTop + 4)
        while (t <= tEnd) {
            val s = score(px, w, h, bestLeft, t, q0)
            if (s > bestScore) {
                bestScore = s
                bestTop = t
            }
            t++
        }
        if (bestScore < 12.0) return null

        val q = bestSide / 8.0
        val occ = BooleanArray(64)
        val lm = IntArray(64)
        val buf = IntArray(4096)
        var occCount = 0

        for (r in 0..7) for (c in 0..7) {
            val x0 = bestLeft + c * q
            val y0 = bestTop + r * q

            val xa = max(0, (x0 + 0.20 * q).toInt())
            val xb = min(w, (x0 + 0.80 * q).toInt())
            val ya = max(0, (y0 + 0.20 * q).toInt())
            val yb = min(h, (y0 + 0.80 * q).toInt())

            var n = 0
            var sum = 0.0
            var sq = 0.0
            var y = ya
            while (y < yb) {
                var x = xa
                while (x < xb) {
                    val l = lum(px[y * w + x]).toDouble()
                    sum += l
                    sq += l * l
                    n++
                    x += 2
                }
                y += 2
            }
            val mean = if (n > 0) sum / n else 0.0
            val std = if (n > 0) sqrt(max(sq / n - mean * mean, 0.0)) else 0.0
            val isOcc = std > 24.0
            occ[r * 8 + c] = isOcc
            if (isOcc) occCount++

            val xc = max(0, (x0 + 0.38 * q).toInt())
            val xd = min(w, (x0 + 0.62 * q).toInt())
            val yc = max(0, (y0 + 0.38 * q).toInt())
            val yd = min(h, (y0 + 0.62 * q).toInt())
            var k = 0
            var yy = yc
            while (yy < yd && k < buf.size) {
                var xx = xc
                while (xx < xd && k < buf.size) {
                    buf[k] = lum(px[yy * w + xx])
                    k++
                    xx += 2
                }
                yy += 2
            }
            if (k > 0) {
                java.util.Arrays.sort(buf, 0, k)
                lm[r * 8 + c] = buf[k / 2]
            }
        }
        return Obs(occ, lm, occCount)
    }
}
FIM

cat > $P/ScreenTextReader.kt <<'FIM'
package com.xadrez.assistente

import android.graphics.Bitmap
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.latin.TextRecognizerOptions

/** Lê todo o texto visível na captura usando ML Kit (executar fora da main thread). */
object ScreenTextReader {
    fun readAllText(bmp: Bitmap): String {
        val recognizer = TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
        return try {
            val image = InputImage.fromBitmap(bmp, 0)
            val result = Tasks.await(recognizer.process(image))
            val lines = result.textBlocks
                .flatMap { it.lines }
                .map { it.text.trim() }
                .filter { it.isNotEmpty() }
            if (lines.isEmpty()) "Nenhum texto detectado na tela." else lines.joinToString(" | ")
        } finally {
            recognizer.close()
        }
    }
}
FIM

cat > $P/OverlayService.kt <<'FIM'
package com.xadrez.assistente

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.ImageReader
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.util.DisplayMetrics
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.widget.TextView
import com.github.bhlangonijr.chesslib.Board
import com.github.bhlangonijr.chesslib.PieceType
import com.github.bhlangonijr.chesslib.Square
import java.util.Locale

class OverlayService : Service() {
    private var wm: WindowManager? = null
    private var projection: MediaProjection? = null
    private var reader: ImageReader? = null
    private var vd: VirtualDisplay? = null
    private var btn: TextView? = null
    private var modeBtn: TextView? = null
    private var pop: TextView? = null
    private var tts: TextToSpeech? = null
    private val main = Handler(Looper.getMainLooper())
    private val tracker = Tracker()
    private var busy = false
    private var readFullScreen = false
    private var sw = 0
    private var sh = 0
    private val hideRun = Runnable { pop?.visibility = View.GONE }

    override fun onBind(i: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent == null) {
            stopSelf()
            return START_NOT_STICKY
        }
        val ch = "xadrez"
        val nm = getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(
            NotificationChannel(ch, "Xadrez Assistente", NotificationManager.IMPORTANCE_LOW)
        )
        val n = Notification.Builder(this, ch)
            .setContentTitle("Xadrez Assistente ativo")
            .setContentText("Toque na bolinha sobre o Chess.com")
            .setSmallIcon(android.R.drawable.ic_dialog_info)
            .build()
        if (Build.VERSION.SDK_INT >= 29) {
            startForeground(1, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)
        } else {
            startForeground(1, n)
        }
        if (projection != null) return START_NOT_STICKY

        val code = intent.getIntExtra("code", 0)
        val data: Intent? = if (Build.VERSION.SDK_INT >= 33) {
            intent.getParcelableExtra("data", Intent::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra("data")
        }
        if (data == null) {
            stopSelf()
            return START_NOT_STICKY
        }

        val w = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        wm = w
        val mpm = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        val proj = mpm.getMediaProjection(code, data)
        projection = proj
        proj.registerCallback(object : MediaProjection.Callback() {
            override fun onStop() {
                main.post { stopSelf() }
            }
        }, main)

        val dm = DisplayMetrics()
        @Suppress("DEPRECATION")
        w.defaultDisplay.getRealMetrics(dm)
        sw = dm.widthPixels
        sh = dm.heightPixels
        val rd = ImageReader.newInstance(sw, sh, PixelFormat.RGBA_8888, 2)
        reader = rd
        vd = proj.create
