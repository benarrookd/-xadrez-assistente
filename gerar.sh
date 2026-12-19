#!/bin/bash
# Gera o projeto Android "Xadrez Assistente" inteiro. Rodado pelo GitHub Actions.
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
        maven { url = uri("https://jitpack.io") }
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
        minSdk = 26
        targetSdk = 34
        versionCode = 1
        versionName = "1.0"
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
    packaging { jniLibs { useLegacyPackaging = true } }
}

dependencies {
    implementation("com.github.bhlangonijr:chesslib:1.3.7")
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

cat > $P/MainActivity.kt <<'FIM'
package com.xadrez.assistente

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.media.projection.MediaProjectionManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.view.Gravity
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast

class MainActivity : Activity() {
    private val reqCapture = 42
    private val reqOverlay = 43

    override fun onCreate(b: Bundle?) {
        super.onCreate(b)
        val box = LinearLayout(this)
        box.orientation = LinearLayout.VERTICAL
        box.gravity = Gravity.CENTER
        box.setPadding(48, 48, 48, 48)

        val t = TextView(this)
        t.text = "Xadrez Assistente\n\n" +
            "1. No Chess.com, comece uma partida NOVA contra bot (aparelho em pé, tabuleiro inteiro na tela).\n" +
            "2. Toque em Iniciar aqui e aceite o que o Android pedir.\n" +
            "3. Volte pro Chess.com: a bolinha ♟ fica flutuando.\n" +
            "4. Toque na bolinha ANTES da primeira jogada e depois a cada vez que for a sua vez.\n" +
            "5. Ela mostra e fala a melhor jogada.\n\n" +
            "Use só contra bot ou para treino."
        t.textSize = 17f

        val go = Button(this)
        go.text = "Iniciar"
        go.setOnClickListener { start() }

        val stop = Button(this)
        stop.text = "Parar"
        stop.setOnClickListener { stopService(Intent(this, OverlayService::class.java)) }

        box.addView(t)
        box.addView(go)
        box.addView(stop)
        setContentView(box)

        if (Build.VERSION.SDK_INT >= 33) {
            requestPermissions(arrayOf("android.permission.POST_NOTIFICATIONS"), 1)
        }
    }

    private fun start() {
        if (!Settings.canDrawOverlays(this)) {
            Toast.makeText(this, "Permita 'aparecer sobre outros apps' e volte.", Toast.LENGTH_LONG).show()
            startActivityForResult(
                Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:$packageName")),
                reqOverlay
            )
            return
        }
        val mpm = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        startActivityForResult(mpm.createScreenCaptureIntent(), reqCapture)
    }

    override fun onActivityResult(req: Int, res: Int, data: Intent?) {
        super.onActivityResult(req, res, data)
        if (req == reqOverlay) {
            if (Settings.canDrawOverlays(this)) start()
            return
        }
        if (req == reqCapture && res == RESULT_OK && data != null) {
            val i = Intent(this, OverlayService::class.java)
            i.putExtra("code", res)
            i.putExtra("data", data)
            startForegroundService(i)
            Toast.makeText(this, "Pronto! Abra o Chess.com.", Toast.LENGTH_LONG).show()
            moveTaskToBack(true)
        }
    }
}
FIM

cat > $P/BoardReader.kt <<'FIM'
package com.xadrez.assistente

import android.graphics.Bitmap

/** Lê o tabuleiro de um print: acha o tabuleiro, diz quais casas têm peça e o brilho do corpo da peça. */
object BoardReader {
    class Obs(val occ: BooleanArray, val lum: IntArray)

    private fun lum(p: Int): Int {
        val r = (p shr 16) and 255
        val g = (p shr 8) and 255
        val b = p and 255
        return (r * 299 + g * 587 + b * 114) / 1000
    }

    private fun lumAt(px: IntArray, w: Int, x: Double, y: Double): Int {
        val xi = x.toInt().coerceIn(0, w - 1)
        val yi = y.toInt()
        return lum(px[yi * w + xi])
    }

    /** Quanto o padrão xadrez (casa clara / casa escura) se encaixa nessa posição. */
    private fun score(px: IntArray, w: Int, left: Int, top: Int, q: Double): Double {
        var s = 0.0
        for (r in 0..7) for (c in 0..7) {
            val x0 = left + c * q
            val y0 = top + r * q
            val l = (lumAt(px, w, x0 + 0.06 * q, y0 + 0.5 * q) +
                lumAt(px, w, x0 + 0.94 * q, y0 + 0.5 * q) +
                lumAt(px, w, x0 + 0.5 * q, y0 + 0.05 * q) +
                lumAt(px, w, x0 + 0.5 * q, y0 + 0.95 * q)) / 4.0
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
        for (m in intArrayOf(0, 6, 12, 20, 30, 45)) {
            val side = w - 2 * m
            if (side < 100 || side > h) continue
            val q = side / 8.0
            var top = 0
            while (top <= h - side) {
                val s = score(px, w, m, top, q)
                if (s > bestScore) {
                    bestScore = s
                    bestLeft = m
                    bestTop = top
                    bestSide = side
                }
                top += 3
            }
        }
        val q0 = bestSide / 8.0
        var t = maxOf(0, bestTop - 3)
        val tEnd = minOf(h - bestSide, bestTop + 3)
        while (t <= tEnd) {
            val s = score(px, w, bestLeft, t, q0)
            if (s > bestScore) {
                bestScore = s
                bestTop = t
            }
            t++
        }
        if (bestScore < 15) return null

        val q = bestSide / 8.0
        val occ = BooleanArray(64)
        val lm = IntArray(64)
        val buf = IntArray(4000)
        for (r in 0..7) for (c in 0..7) {
            val x0 = bestLeft + c * q
            val y0 = bestTop + r * q

            // Casa ocupada? Região central com muito contraste = peça.
            val xa = (x0 + 0.22 * q).toInt()
            val xb = (x0 + 0.78 * q).toInt()
            val ya = (y0 + 0.22 * q).toInt()
            val yb = (y0 + 0.78 * q).toInt()
            var n = 0
            var sum = 0L
            var sq = 0L
            var y = ya
            while (y < yb) {
                var x = xa
                while (x < xb) {
                    val l = lum(px[y * w + x])
                    sum += l
                    sq += (l * l).toLong()
                    n++
                    x += 2
                }
                y += 2
            }
            val mean = sum.toDouble() / n
            val std = Math.sqrt(Math.max(sq.toDouble() / n - mean * mean, 0.0))
            occ[r * 8 + c] = std > 27.0

            // Cor da peça: brilho mediano do miolo da casa.
            val xc = (x0 + 0.40 * q).toInt()
            val xd = (x0 + 0.60 * q).toInt()
            val yc = (y0 + 0.40 * q).toInt()
            val yd = (y0 + 0.60 * q).toInt()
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
        return Obs(occ, lm)
    }
}
FIM

cat > $P/Tracker.kt <<'FIM'
package com.xadrez.assistente

import com.github.bhlangonijr.chesslib.Board
import com.github.bhlangonijr.chesslib.Piece
import com.github.bhlangonijr.chesslib.Side
import com.github.bhlangonijr.chesslib.Square
import com.github.bhlangonijr.chesslib.move.Move

class Outcome(val msg: String?, val fen: String?)

/**
 * Acompanha a partida desde a posição inicial. A cada toque, compara quais casas têm
 * peça branca/preta e descobre quais jogadas legais aconteceram (até 2 lances).
 */
class Tracker {
    private var board = Board()
    private var ready = false
    private var whiteBottom = true
    private var threshold = 128

    private fun sq(r: Int, c: Int): Square {
        val file = if (whiteBottom) c else 7 - c
        val rank = if (whiteBottom) 8 - r else r + 1
        return Square.valueOf("" + ('A' + file) + rank)
    }

    private fun internalMap(b: Board): IntArray {
        val m = IntArray(64)
        for (r in 0..7) for (c in 0..7) {
            val p = b.getPiece(sq(r, c))
            m[r * 8 + c] = if (p == Piece.NONE) 0 else if (p.getPieceSide() == Side.WHITE) 1 else 2
        }
        return m
    }

    private fun isStart(o: BoardReader.Obs): Boolean {
        for (r in 0..7) for (c in 0..7) {
            val full = r <= 1 || r >= 6
            if (o.occ[r * 8 + c] != full) return false
        }
        return true
    }

    private fun search(b: Board, target: IntArray, depth: Int): List<Move>? {
        if (depth == 0) return if (internalMap(b).contentEquals(target)) emptyList() else null
        for (m in b.legalMoves()) {
            b.doMove(m)
            val r = search(b, target, depth - 1)
            b.undoMove()
            if (r != null) return listOf(m) + r
        }
        return null
    }

    private fun decide(): Outcome {
        val user = if (whiteBottom) Side.WHITE else Side.BLACK
        if (board.isMated()) return Outcome("Xeque-mate. A partida acabou.", null)
        if (board.isDraw()) return Outcome("A partida terminou empatada.", null)
        if (board.getSideToMove() != user) {
            return Outcome("Ainda é a vez do adversário. Toque de novo depois que ele jogar.", null)
        }
        return Outcome(null, board.getFen())
    }

    fun update(o: BoardReader.Obs): Outcome {
        if (isStart(o)) {
            var top = 0
            var bottom = 0
            for (c in 0..7) {
                top += o.lum[c] + o.lum[8 + c]
                bottom += o.lum[48 + c] + o.lum[56 + c]
            }
            top /= 16
            bottom /= 16
            if (Math.abs(top - bottom) < 40) {
                return Outcome(
                    "Não consegui separar as peças brancas das pretas. No Chess.com, troque o tema das peças para o clássico.",
                    null
                )
            }
            whiteBottom = bottom > top
            threshold = (top + bottom) / 2
            board = Board()
            ready = true
            return decide()
        }
        if (!ready) {
            return Outcome(
                "Comece numa partida nova: toque na bolinha antes da primeira jogada, com as peças na posição inicial.",
                null
            )
        }
        val target = IntArray(64) { i -> if (!o.occ[i]) 0 else if (o.lum[i] > threshold) 1 else 2 }
        if (internalMap(board).contentEquals(target)) return decide()
        for (d in 1..2) {
            val seq = search(board, target, d)
            if (seq != null) {
                for (m in seq) board.doMove(m)
                return decide()
            }
        }
        return Outcome(
            "Perdi o fio das jogadas. Toque na bolinha a cada jogada. Se continuar, comece uma partida nova.",
            null
        )
    }
}
FIM

cat > $P/Engine.kt <<'FIM'
package com.xadrez.assistente

import android.content.Context
import java.io.File

/** Fala com o Stockfish (que vai dentro do app como libstockfish.so) pelo protocolo UCI. */
object Engine {
    class Res(val best: String, val cp: Int?, val mate: Int?)

    fun run(ctx: Context, fen: String): Res {
        val exe = File(ctx.applicationInfo.nativeLibraryDir, "libstockfish.so")
        if (!exe.exists()) throw IllegalStateException("Stockfish não está dentro do app")
        val p = ProcessBuilder(exe.absolutePath).redirectErrorStream(true).start()
        val w = p.outputStream.bufferedWriter()
        val r = p.inputStream.bufferedReader()
        w.write("uci\n")
        w.write("setoption name Threads value 2\n")
        w.write("setoption name Hash value 32\n")
        w.write("isready\n")
        w.write("position fen $fen\n")
        w.write("go movetime 1500\n")
        w.flush()

        var best = ""
        var cp: Int? = null
        var mate: Int? = null
        while (true) {
            val line = r.readLine() ?: break
            if (line.startsWith("info") && line.contains(" score ") && !line.contains("bound")) {
                val parts = line.split(" ")
                val i = parts.indexOf("score")
                if (i >= 0 && i + 2 < parts.size) {
                    val v = parts[i + 2].toIntOrNull()
                    if (parts[i + 1] == "cp") {
                        cp = v
                        mate = null
                    }
                    if (parts[i + 1] == "mate") {
                        mate = v
                        cp = null
                    }
                }
            }
            if (line.startsWith("bestmove")) {
                best = line.split(" ").getOrElse(1) { "" }
                break
            }
        }
        try {
            w.write("quit\n")
            w.flush()
        } catch (e: Exception) {
        }
        p.destroy()
        if (best.length < 4) throw IllegalStateException("Stockfish não respondeu")
        return Res(best, cp, mate)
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
    private var pop: TextView? = null
    private var tts: TextToSpeech? = null
    private val main = Handler(Looper.getMainLooper())
    private val tracker = Tracker()
    private var busy = false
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
        nm.createNotificationChannel(NotificationChannel(ch, "Xadrez Assistente", NotificationManager.IMPORTANCE_LOW))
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
            intent.getParcelableExtra<Intent>("data")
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
        w.defaultDisplay.getRealMetrics(dm)
        sw = dm.widthPixels
        sh = dm.heightPixels
        val rd = ImageReader.newInstance(sw, sh, PixelFormat.RGBA_8888, 2)
        reader = rd
        vd = proj.createVirtualDisplay(
            "xadrez", sw, sh, dm.densityDpi,
            DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR, rd.surface, null, null
        )
        tts = TextToSpeech(this) { st ->
            if (st == TextToSpeech.SUCCESS) tts?.language = Locale("pt", "BR")
        }
        addViews()
        return START_NOT_STICKY
    }

    private fun addViews() {
        val w = wm ?: return
        val type = WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        val density = resources.displayMetrics.density

        // Bolinha flutuante
        val bt = TextView(this)
        bt.text = "♟"
        bt.textSize = 28f
        bt.setTextColor(Color.WHITE)
        bt.gravity = Gravity.CENTER
        val bg = GradientDrawable()
        bg.shape = GradientDrawable.OVAL
        bg.setColor(Color.parseColor("#E61B5E20"))
        bg.setStroke(4, Color.WHITE)
        bt.background = bg
        val size = (64 * density).toInt()
        val lp = WindowManager.LayoutParams(
            size, size, type,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSLUCENT
        )
        lp.gravity = Gravity.TOP or Gravity.START
        lp.x = 20
        lp.y = 300
        var sx = 0
        var sy = 0
        var tx = 0f
        var ty = 0f
        var moved = false
        bt.setOnTouchListener { _, e ->
            when (e.action) {
                MotionEvent.ACTION_DOWN -> {
                    sx = lp.x
                    sy = lp.y
                    tx = e.rawX
                    ty = e.rawY
                    moved = false
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = e.rawX - tx
                    val dy = e.rawY - ty
                    if (Math.abs(dx) > 12 || Math.abs(dy) > 12) moved = true
                    if (moved) {
                        lp.x = sx + dx.toInt()
                        lp.y = sy + dy.toInt()
                        w.updateViewLayout(bt, lp)
                    }
                }
                MotionEvent.ACTION_UP -> {
                    if (!moved) onTap()
                }
            }
            true
        }
        w.addView(bt, lp)
        btn = bt

        // Pop-up com a jogada (não bloqueia toques)
        val pt = TextView(this)
        pt.setTextColor(Color.WHITE)
        pt.textSize = 20f
        pt.setPadding(32, 24, 32, 24)
        pt.gravity = Gravity.CENTER
        val pbg = GradientDrawable()
        pbg.setColor(Color.parseColor("#F2000000"))
        pbg.cornerRadius = 24f
        pt.background = pbg
        pt.visibility = View.GONE
        val pl = WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.WRAP_CONTENT, type,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE,
            PixelFormat.TRANSLUCENT
        )
        pl.gravity = Gravity.BOTTOM
        pl.y = 150
        w.addView(pt, pl)
        pop = pt
    }

    private fun onTap() {
        if (busy) return
        busy = true
        pop?.visibility = View.GONE
        btn?.visibility = View.INVISIBLE
        main.postDelayed({ Thread { work() }.start() }, 400)
    }

    private fun work() {
        val msg = try {
            val bmp = grab()
            if (bmp == null) "Não consegui capturar a tela. Toque de novo." else analyze(bmp)
        } catch (e: Throwable) {
            "Erro: " + e.javaClass.simpleName + " " + (e.message ?: "")
        }
        main.post {
            show(msg)
            btn?.visibility = View.VISIBLE
            busy = false
        }
    }

    private fun grab(): Bitmap? {
        val r = reader ?: return null
        var img: android.media.Image? = null
        for (i in 0 until 20) {
            img = r.acquireLatestImage()
            if (img != null) break
            Thread.sleep(100)
        }
        if (img == null) return null
        val plane = img.planes[0]
        val iw = img.width
        val ih = img.height
        val rowPad = plane.rowStride - plane.pixelStride * iw
        val full = Bitmap.createBitmap(iw + rowPad / plane.pixelStride, ih, Bitmap.Config.ARGB_8888)
        full.copyPixelsFromBuffer(plane.buffer)
        img.close()
        return Bitmap.createBitmap(full, 0, 0, iw, ih)
    }

    private fun analyze(bmp: Bitmap): String {
        val obs = BoardReader.read(bmp)
            ?: return "Não achei o tabuleiro. Deixe o aparelho em pé e o tabuleiro inteiro na tela."
        val out = tracker.update(obs)
        val fen = out.fen ?: return out.msg ?: "?"
        val res = Engine.run(this, fen)
        return describe(fen, res)
    }

    private fun nome(t: PieceType): String = when (t) {
        PieceType.PAWN -> "Peão"
        PieceType.KNIGHT -> "Cavalo"
        PieceType.BISHOP -> "Bispo"
        PieceType.ROOK -> "Torre"
        PieceType.QUEEN -> "Dama"
        PieceType.KING -> "Rei"
        else -> "Peça"
    }

    private fun describe(fen: String, r: Engine.Res): String {
        val b = Board()
        b.loadFromFen(fen)
        val bm = r.best
        val from = Square.valueOf(bm.substring(0, 2).uppercase())
        val pt = b.getPiece(from).getPieceType()
        val castle = pt == PieceType.KING && Math.abs(bm[0] - bm[2]) == 2
        val mv = if (castle) {
            if (bm[2] == 'g') "Roque pequeno" else "Roque grande"
        } else {
            var s = nome(pt) + " " + bm.substring(0, 2) + " para " + bm.substring(2, 4)
            if (bm.length > 4) {
                s += when (bm[4]) {
                    'q' -> " e vira dama"
                    'r' -> " e vira torre"
                    'b' -> " e vira bispo"
                    else -> " e vira cavalo"
                }
            }
            s
        }
        val ev = if (r.mate != null) {
            val m = r.mate ?: 0
            if (m > 0) "Mate em $m" else "Você leva mate em ${-m}"
        } else {
            val c = (r.cp ?: 0) / 100.0
            "Avaliação: " + String.format(Locale.US, "%+.2f", c)
        }
        return mv + "\n" + ev
    }

    private fun show(msg: String) {
        pop?.text = msg
        pop?.visibility = View.VISIBLE
        main.removeCallbacks(hideRun)
        main.postDelayed(hideRun, 30000)
        tts?.speak(msg.lines().first(), TextToSpeech.QUEUE_FLUSH, null, "xadrez")
    }

    override fun onDestroy() {
        try {
            btn?.let { wm?.removeView(it) }
            pop?.let { wm?.removeView(it) }
        } catch (e: Exception) {
        }
        vd?.release()
        reader?.close()
        projection?.stop()
        tts?.shutdown()
        super.onDestroy()
    }
}
FIM

echo "Projeto gerado."
