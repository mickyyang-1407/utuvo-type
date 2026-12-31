package com.utuvo.type

import android.text.InputType

/** 一個輸入框看得出來的特徵。[id]是欄位編號（EditorInfo.fieldId）。 */
internal data class FieldKey(val app: String, val id: Int, val inputType: Int, val name: String? = null, val hint: String? = null) {
    /**
     * 重新連線之後，憑這些認不認得出是同一欄。只有App資源檔編的號碼才算數：
     * 沒編號（0、-1）或執行時才給的號碼認不出來。網頁整頁共用一個號碼，換一格也看不出來，
     * 所以網頁會用到的類型（網頁文字、網址、數字、電話）都不算。
     */
    val recognizable: Boolean get() = id != -1 && id ushr 24 != 0 &&
        inputType and InputType.TYPE_MASK_CLASS == InputType.TYPE_CLASS_TEXT &&
        inputType and InputType.TYPE_MASK_VARIATION !in setOf(InputType.TYPE_TEXT_VARIATION_WEB_EDIT_TEXT,
            InputType.TYPE_TEXT_VARIATION_WEB_EMAIL_ADDRESS, InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD, InputType.TYPE_TEXT_VARIATION_URI)
}

/**
 * 現在這一欄，是不是當初講話的那一欄。純邏輯，JVM測得到。
 *
 * 講話時記下 [here]，之後拿來跟現在的 [here] 比（===）：一樣就是同一欄，中間換過欄或換過App就不一樣。
 * 系統每次連上輸入框只說「開始」，沒說是不是同一欄，所以這樣判斷：
 * - 中間沒有重新連線（收鍵盤再打開）：同一欄。
 * - 同一個畫面元件重新連線（restarting）：認得出編號、又有提示文字才算。網頁、Compose是一個元件裡裝很多格，
 *   換一格也是這樣報，連編號都一樣；它們不會報提示文字，一般輸入框才會。
 * - 轉向、改字級、關螢幕會讓App的畫面重建，看起來像換了一欄：剛重建完、特徵都一樣、中間沒去過別的地方才算。
 * 分不出來一律當成換了。
 */
internal class FieldTracker {
    /** [secret]＝密碼、驗證碼這類欄位。 */
    class Field(val key: FieldKey?, val secret: Boolean)

    // 欄位身分只供找回預覽。即便是同一欄，重連也不能沿用舊的按鍵與寫入動作。
    var inputSession = Any()
        private set

    var here = Field(null, false)
        private set
    /** 畫面重建之前的那一欄，回來時要認。 */
    private var before: Field? = null
    /** 到這個時間為止，回到特徵一樣的欄位算同一欄；關著螢幕時不限時間。 */
    private var until = 0L

    /** App的畫面要重建了（轉向、改字級、換深淺色）。 */
    fun rebuilding(now: Long) = expect(now + REBUILD_MS)

    /** 螢幕關了或鎖著：回來之前過多久都算。 */
    fun screenOff() = expect(Long.MAX_VALUE)

    private fun expect(limit: Long) {
        if (before == null) before = here.takeIf { it.key != null }
        until = limit
    }

    /**
     * 連上一個輸入框。[key]＝null是沒有輸入框的畫面，[app]是哪個App的畫面。
     * [passing]＝鎖定畫面這類系統畫面，路過不算離開。
     */
    fun start(app: String, key: FieldKey?, restarting: Boolean, secret: Boolean, now: Long, passing: Boolean = false) {
        inputSession = Any()
        val old = here
        if (!passing && until == Long.MAX_VALUE) until = now + REBUILD_MS   // 解鎖了，畫面正在回來
        if (now > until) before = null
        val back = before?.takeIf { it.key == key && key?.recognizable == true }
        here = when {
            key == null -> Field(null, false)
            restarting && key == old.key && key.recognizable && key.hint != null -> old
            back != null -> back
            else -> Field(key, secret)
        }
        if (passing || restarting && here === old) return
        // 回到原本那一欄、換到另一欄，或去了別的App：重建已經結束，之後再換就是真的換了。
        if (key != null || app != before?.key?.app) { before = null; until = 0 }
    }

    /** 這一欄還有沒有可能回來；密碼欄離開就算了。 */
    fun mayReturn(field: Field?): Boolean = field === here || field != null && field === before && !field.secret

    private companion object { const val REBUILD_MS = 3_000L }
}
