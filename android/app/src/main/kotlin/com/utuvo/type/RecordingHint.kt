package com.utuvo.type

import com.utuvo.type.SmartCleanup.Provider

/**
 * 這一次錄音會送去的每一個地方。鍵盤錄音時那一句只照這一份寫，不另外猜。
 *
 * 系統的辨識器和雲端辨識是兩份錄音、同時進行：系統走裝置端，不代表聲音沒有離開手機。
 */
internal data class RecordingRoute(
    /** 系統的語音服務這次連網辨識。 */
    val systemOnline: Boolean,
    /** 用使用者的 key 再辨識一次的那家；null＝這次沒有錄要送的那一份。 */
    val cloud: Provider?,
    /** 那一家失敗時再送的那一家。 */
    val backup: Provider?
) {
    val staysOnPhone get() = !systemOnline && cloud == null

    companion object {
        /** @param recordingFor 這次真的錄起來、要送的那一家（`cloudProvider`），不是設定裡選了誰。 */
        fun of(onDevice: Boolean, recordingFor: Provider?, backups: List<Provider>) =
            RecordingRoute(!onDevice, recordingFor, if (recordingFor == null) null else backups.firstOrNull())
    }
}

/** 錄音時鍵盤上那一句。不碰 Context，測試直接拿三種語言的字串檔驗。 */
internal class RecordingHint(
    private val say: (Int, Array<out Any>) -> String,
    /** 系統預設的語音服務叫什麼。 */
    private val systemName: () -> String
) {
    private fun s(id: Int, vararg args: Any) = say(id, args)

    fun serviceName(p: Provider): String = when (p) {
        Provider.GEMINI -> "Gemini"
        Provider.GROQ -> "Groq"
        Provider.OPENAI -> "OpenAI"
        Provider.CLAUDE -> "Claude"
        Provider.DASHSCOPE -> s(R.string.smart_service_dashscope)
        Provider.CUSTOM -> s(R.string.smart_service_custom)
    }

    /** 「Google和百鍊，百鍊失敗時再送Groq」。 */
    fun places(route: RecordingRoute): String {
        val cloud = route.cloud?.let(::serviceName) ?: return systemName()
        val first = if (route.systemOnline) s(R.string.hint_places_two, systemName(), cloud) else cloud
        return route.backup?.let { s(R.string.hint_places_backup, first, cloud, serviceName(it)) } ?: first
    }

    /** 前半句說在做什麼（翻譯、改寫），聲音會離開手機就在後面寫送去哪裡。 */
    fun with(doing: String, route: RecordingRoute): String =
        if (route.staysOnPhone) doing else s(R.string.hint_audio_to, doing, places(route))

    /**
     * 聽寫和改寫選取文字。
     * @param blocked 開了雲端辨識卻哪一家都送不了的原因（這時候 [RecordingRoute.cloud] 一定是 null）
     * @param rewriting 改寫選取文字時的前半句（用哪個引擎改）；聽寫是 null
     */
    fun dictating(route: RecordingRoute, blocked: String?, rewriting: String?): String = when {
        route.cloud != null -> s(R.string.hint_listening_sent, places(route))
        blocked != null -> if (route.systemOnline) s(R.string.hint_cloud_blocked_system, blocked, systemName())
                           else s(R.string.hint_cloud_blocked_device, blocked)
        rewriting != null -> with(rewriting, route)
        route.systemOnline -> s(R.string.hint_listening_cloud, systemName())
        else -> s(R.string.hint_listening_device)
    }
}
