package com.utuvo.type

import android.app.Activity
import android.os.Handler
import android.widget.Button
import android.widget.TextView

/** 設定頁測試只送開始錄音時顯示的服務。離開畫面或變更設定，連排隊中的請求一起取消。 */
internal class CloudTestRecording(
    private val activity: Activity,
    private val button: Button,
    private val message: TextView,
    private val transport: CloudASR.Transport = CloudASR.HttpTransport,
) {
    private val app = activity.applicationContext
    private val handler = Handler(activity.mainLooper)
    @Volatile private var current: Session? = null

    private val cloudChanged: () -> Unit = {
        // 授權已同步失效。避免在改設定的回呼內重入畫面，舊通知也不能關掉下一次錄音。
        val revoked = current?.takeUnless { it.consent.valid }
        if (revoked != null) {
            handler.post { if (current === revoked) cancel() }
        }
    }

    private inner class Session(val route: Pair<SmartCleanup.Provider, String>, val consent: CloudConsent) {
        val selected = SmartCleanup.provider(app)
        val fallback = SmartCleanup.fallbackProvider(app)
        val recorder = CloudRecorder()
        val timeout = Runnable { stop(this) }
        var worker: Thread? = null

        fun permits(target: SmartCleanup.Provider): Boolean =
            consent.valid && current === this && target == route.first && CloudASR.enabled(app) &&
                selected == SmartCleanup.provider(app) && fallback == SmartCleanup.fallbackProvider(app) &&
                route == CloudASR.route(app) && current === this && consent.valid
    }

    init {
        button.setOnClickListener {
            val active = current
            if (active != null) stop(active) else start()
        }
    }

    fun refresh() {
        val route = CloudASR.route(app)
        button.isEnabled = CloudASR.enabled(app) && route != null && current?.worker == null
        if (current == null) {
            button.setText(R.string.smart_cloud_asr_test)
            message.setTextColor(0xFF8A8A8A.toInt())
            message.text = if (route != null && button.isEnabled)
                activity.getString(R.string.smart_cloud_asr_test_route, CloudASR.serviceName(activity, route.first))
            else ""
        }
    }

    fun cancel() {
        val session = current ?: run { refresh(); return }
        current = null
        CloudConsent.remove(cloudChanged)
        handler.removeCallbacks(session.timeout)
        session.worker?.interrupt()
        session.recorder.cancel()
        message.text = ""
        refresh()
    }

    private fun start() {
        val consent = CloudConsent.capture()
        if (!CloudASR.enabled(app)) return
        val session = Session(CloudASR.route(app) ?: return, consent)
        current = session
        CloudConsent.observe(cloudChanged)
        if (!session.permits(session.route.first)) { cancel(); return }
        session.recorder.onInterrupted = {
            handler.post {
                if (current === session && session.worker == null) {
                    cancel()
                    showMicError()
                }
            }
        }
        if (!session.recorder.start()) {
            current = null
            CloudConsent.remove(cloudChanged)
            showMicError()
            return
        }
        message.text = activity.getString(R.string.smart_cloud_asr_test_route, CloudASR.serviceName(activity, session.route.first))
        button.setText(R.string.smart_cloud_asr_recording)
        handler.postDelayed(session.timeout, 30_000)
    }

    private fun showMicError() {
        message.setTextColor(0xFFD32F2F.toInt())
        message.setText(R.string.smart_cloud_asr_no_mic)
    }

    private fun stop(session: Session) {
        if (current !== session || session.worker != null) return
        handler.removeCallbacks(session.timeout)
        val (provider, key) = session.route
        if (!session.permits(provider)) { cancel(); return }
        val samples = session.recorder.stop()
        button.isEnabled = false
        button.setText(R.string.smart_cloud_asr_running)
        message.text = ""
        session.worker = Thread({
            val started = android.os.SystemClock.elapsedRealtime()
            val text = runCatching {
                CloudASR.transcribe(samples, "zh-TW", VocabularyPacks.cloudHints(app), provider, key,
                    transport = transport, log = CloudASR.defaultLog(app), allowed = session::permits,
                    guard = CloudASR.Guard { value, language, seconds ->
                        ChineseFixers.configure(app)
                        CloudASR.trimGuard(ChineseFixers.fix(value), language, seconds)
                    })
            }.getOrNull()
            val ms = android.os.SystemClock.elapsedRealtime() - started
            handler.post {
                if (current !== session) return@post
                if (!session.permits(provider)) { cancel(); return@post }
                current = null
                CloudConsent.remove(cloudChanged)
                refresh()
                message.setTextColor(if (text.isNullOrBlank()) 0xFFD32F2F.toInt() else 0xFF2E7D32.toInt())
                message.text = if (text.isNullOrBlank()) activity.getString(R.string.smart_cloud_asr_failed)
                    else activity.getString(R.string.smart_cloud_asr_ok, ms, text)
            }
        }, "cloud-test").also { it.start() }
    }
}
