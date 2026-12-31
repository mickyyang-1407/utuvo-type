package com.utuvo.type

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.inputmethodservice.InputMethodService
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import com.utuvo.type.core.DictationClock
import com.utuvo.type.core.DictionarySync
import com.utuvo.type.core.EmptyStopPlan
import com.utuvo.type.core.SpeechPunctuation
import com.utuvo.type.core.EditScope
import com.utuvo.type.core.VoiceMode
import com.utuvo.type.core.VoiceModes
import android.speech.RecognitionSupport
import android.speech.RecognitionSupportCallback
import android.util.Log
import android.view.KeyEvent
import android.view.View
import android.view.inputmethod.EditorInfo
import android.text.InputType

/**
 * UTUVO Type 鍵盤（Android）。行為對齊 iOS build 14：
 * - 語音：點光球開始、再點一下停止；講話中逐字稿只在字幕帶預覽，停止後整理好的文字只插一次。
 * - 打字：EN／繁（注音或拼音）／简（拼音），選字中的字用 Android 原生組字（底線）顯示。
 * 與 iOS 不同：Android 鍵盤可以自己開麥克風，不需要跳主 app 代錄。
 */
class UTUVOImeService : InputMethodService() {
    /** android-D：鍵盤的字串要跟著主 app 的介面語言（設定裡選 English，鍵盤也全英文）。 */
    override fun attachBaseContext(newBase: Context) {
        rawBase = newBase
        super.attachBaseContext(AppTheme.wrapContext(newBase))
    }

    /**
     * `attachBaseContext` 送進來、**還沒套語言**的原始 base。
     * App 內換語言後要重建鍵盤，只能從它重新包（拿已經包過的當基底會套兩層）。
     */
    private var rawBase: Context? = null
    /** 目前這份 [localeContext] 對應的語言（`*`＝跟隨系統），變了就重新包。 */
    private var localeKey: String? = null
    private var localeContext: Context? = null
    /**
     * **目前畫面上那個鍵盤**是用哪一種語言做的。
     * 不能拿 [localeKey] 代替：服務只要讀一次字串（提示、模式列）就會把 [localeKey] 更新，
     * 鍵盤畫面卻還是舊語言——畫面與快取對不上，判斷永遠認為不用重建。
     */
    private var keyboardLocale: String? = null

    /** 介面語言的識別字串；跟著系統時用 `*`。 */
    private fun localeTag(): String = AppTheme.currentInterfaceLocale(this).languageTag ?: "*"

    /**
     * 拿當下語言的 context：App 裡換語言時鍵盤不會自己重建，這裡每次都要重算，
     * 不能沿用 `attachBaseContext` 那一次包的（Service 不會因語言變化而重建）。
     */
    private fun localeContext(): Context {
        val tag = localeTag()
        val cached = localeContext
        if (cached != null && localeKey == tag) return cached
        val ctx = rawBase?.let { AppTheme.wrapContext(it) }
        if (ctx == null) return this          // attachBaseContext 還沒跑（系統讀資源的早期），別自己套自己
        localeKey = tag
        localeContext = ctx
        return ctx
    }

    /**
     * 提示、模式列等字串一律走當下的語言，別用 Service 啟動時包好的那份資源。
     * （`Context.getString` 是 final，攔不到；改由 [getResources] 換掉整份資源。）
     */
    override fun getResources(): android.content.res.Resources =
        if (rawBase == null) super.getResources() else localeContext().resources

    private companion object {
        const val TAG = "UTUVOIme"
        /** 雲端辨識目前只做這一段語音（與 iOS 的兩段指示相同）；其他語言照系統辨識。 */
        const val CLOUD_LANGUAGE = "zh-TW"
        /** 短暫提示（例：雲端退回裝置端結果）留在畫面上多久，期間不被一般的待機提示蓋掉。 */
        const val NOTICE_MILLIS = 4_000L
        /** 「不用按住，點一下」的提示留 3 秒（mobile-keyboard-2）。 */
        const val HOLD_TIP_MILLIS = 3_000L
        /**
         * SpeechRecognizer.ERROR_SERVER_DISCONNECTED（API 31 才有常數）：我們手上的辨識器連著的系統語音服務已經不在了。
         * 2026-11-13 Pixel 7：鍵盤程式開了 5 天，11-12 Play 商店自動更新「Speech Services by Google」後
         * 每點一次光球都立刻回 11、聽寫全掛，直到鍵盤程式被重開。重開語音服務（`am force-stop com.google.android.tts`）可穩定重現。
         */
        const val ERROR_RECOGNIZER_DISCONNECTED = 11
    }

    /** 徽章選的聽寫語言（存在共用 prefs，每次讀，別處改了也會跟到）。 */
    private fun dictation() = DictationLanguage.current(this)

    private var keyboard: KeyboardView? = null
    private var recognizer: SpeechRecognizer? = null
    private var onDeviceRecognizer: SpeechRecognizer? = null
    private var cloudRecognizer: SpeechRecognizer? = null
    private var listening = false
    private var lastPartial = ""
    /**
     * 上一段聽寫插入的文字＋送出前被拿掉的句尾標點：緊接著再講時決定這一段前面要不要先補空白／「，」「、」
     * （[DictationJoin]，W2-7 同 Mac；永遠不補「。」）。
     */
    private var lastDictation: DictationJoin.Previous? = null
    /** 這一次聽寫（點光球到再點一次）。辨識器每段結束交回一段，沒按停就重新開始聽（見 [ContinuousDictation]）。 */
    private var session: ContinuousDictation? = null
    /** 這次聽寫開始的時間戳；用來算說了幾秒（記使用數據用，0＝還沒開始）。 */
    private var listeningStartedAt = 0L

    /**
     * 這一次聽寫的秒數，在**停止聽寫的那一刻**算好（見 [DictationClock.freeze]）。
     * 交付常常晚好幾秒才跑完（雲端重辨識、翻譯），那時再去讀時鐘會算成 0。
     */
    private var dictationSeconds = 0
    private var activeIntent: Intent? = null
    private var restartPending = false
    private var restartRetries = 0
    private var busyErrors = 0
    private val restartRunnable = Runnable { restartRecognizer() }
    /** 重開排程掛在服務自己的主執行緒 Handler：掛在鍵盤 view 上，view 在兩段之間被重建（例：轉向）就永遠不會跑（review 抓到）。 */
    private val mainHandler = android.os.Handler(android.os.Looper.getMainLooper())
    private var activeCleanupContext = SmartCleanup.CleanupContext()
    /** 這一次錄音要翻成哪個語言（長按弧選的）；null＝一般聽寫。 */
    private var translateTarget: Translation.Target? = null
    /**
     * 這一次要錄的是什麼（同 iOS `KeyboardMode`）：有選取＝說出要怎麼改；長按滑到語言＝翻譯；其餘＝聽寫。
     * 開始錄音時定下來，宿主在我們改寫期間動了選取就整段作廢。
     */
    private var mode: KeyboardMode = KeyboardMode.Dictate

    // ── 鍵盤語音模式（聽寫／幫我寫／改寫／問問題）──

    /**
     * 使用者選的語音模式。聽寫以外的三個都走同一條引擎選擇路線
     * （使用者的整理 key → [AssistantRoutes.pick]），提示詞在 [VoiceModes]。
     */
    private var voiceMode: VoiceMode = VoiceMode.DICTATE
    /** 一次性的復原（[VoiceUndo]）：剛插入或剛改寫掉的文字。只留一次，再動一次就作廢。 */
    private var voiceUndo: VoiceUndo? = null
    private var voiceUndoSlot: FieldExit.Slot? = null
    private val fields = FieldTracker()
    private val exit = FieldExit(fields, ::sendDownUpKeyEvents) {
        currentInputConnection?.takeIf { inputStarted && lastStartedConnection === it }
    }
    private var inputStarted = false
    private var sameConnection = false
    private var inputViewStarted = false
    private class WaitingCard(var text: String, var note: String?, val field: FieldTracker.Field)
    private class DetachedAnswer(val card: WaitingCard, val consent: CloudConsent, val permit: HistoryStore.Permit?) {
        // 寫入和補結果依序在同一條工作執行緒處理。
        var saved: HistoryStore.Record? = null
    }
    // 有鍵但值為 null：還在等回覆，且沒有離開輸入框。
    private val answersInProgress = mutableMapOf<Int, DetachedAnswer?>()
    private val waitingCards = ArrayDeque<WaitingCard>()
    private var shownCard: WaitingCard? = null
    private var foldUntil = 0L
    private var foldField: FieldTracker.Field? = null
    private var awaitingFoldReconnect = false
    private class DetachedCloud(val route: TurnSnapshot, var preserved: Boolean = false)
    private val cloudDetached = mutableMapOf<Int, DetachedCloud>()
    private val heldInsertions = sortedMapOf<Int, String>()
    private val inFlightWords = mutableMapOf<Int, String>()
    private class FoldedTranslation(val route: TurnSnapshot, val original: WaitingCard, var result: String? = null)
    private val translating = mutableSetOf<Int>()
    private val foldedPreviews = mutableMapOf<Int, FoldedTranslation>()
    private fun slotOf(route: TurnSnapshot) = exit.at(route.field)
    private fun mayTell(turn: Int): Boolean = turns.isLatest(turn) || !turns.cancellable

    /** 這一次語音的身分與狀態（mobile-keyboard-1）：✕ 只作廢這一次，不動上一段還在背景跑的整理。 */
    private val turns = VoiceTurns { route ->
        val editor = route.editor ?: readTarget(route.voiceMode, route.scope, route.phoneOnly)
        route.copy(editor = editor, field = fields.here, history = HistoryStore.permit(this),
            writingBefore = if (route.voiceMode == VoiceMode.HELP_WRITE) editor?.before else null)
    }
    /** 翻譯前的智慧整理（modes-2）還在跑：哪一次語音的、怎麼取消。 */
    private var translateCleanup: Pair<Int, CleanupCancellation>? = null
    /** 游標前後各取多少字來算範圍（InputConnection 的 n 是 UTF-16 偏移）。 */
    private val cursorWindow = 100_000
    private var ime: ImeSession? = null
    private val sessions = HashMap<ImeSession.Kind, ImeSession>()
    /** 這次組字按下來的按鍵序列：空白收回時要靠它重打回去（Android 的 ImeSession 沒有 snapshot）。 */
    private val composedKeys = StringBuilder()
    /** 0c 重排用的上文：這次組字開始前游標前的 64 個字。 */
    private var composeContext: String = ""
    /** 每次排重排遞增；背景推論回來時對不上就丟掉那份結果（使用者又打字了）。 */
    private var rerankGeneration = 0
    /** 按下就送出、送出後手指滑開的那一下空白：記住按鍵序列與送出的字，收回時照原樣還原。 */
    private data class SpaceUndo(val keys: List<Char>, val inserted: String)
    private var spaceUndo: SpaceUndo? = null
    /** 按下就刪掉的那一個字；滑開＝其實是要切換鍵盤，把它補回去。 */
    private var lastDeleted: FieldExit.KeyChange? = null
    private var lastInserted: FieldExit.KeyChange? = null

    private fun forgetKey() {
        lastInserted = null
        lastDeleted = null
        spaceUndo = null
    }
    /** 自動學字典：語音貼上後，刪掉重打的同音字記進個人字典。 */
    private val learner = CorrectionLearner()
    /** 智慧整理（選配）：先貼手機結果，背景整理好再換；連講多段也對得上。 */
    private val chain = CorrectionChain()
    private var refining = 0
    private val pendingCleanupRequests = mutableMapOf<CleanupCancellation, CleanupAnchor>()

    private data class CleanupAnchor(val consent: CloudConsent, val target: VoiceTarget, val inserted: String)
    /** 撤回雲端傳送後，手機已聽到的話仍屬於使用者。這份狀態沒有網路授權。 */
    private data class OriginalOnly(val afterChange: CloudConsent, val reason: String, val missing: Boolean)
    private val originals = mutableMapOf<Int, OriginalOnly>()
    private val cloudChanged: () -> Unit = {
        val afterChange = CloudConsent.capture()
        val discard = Runnable {
            turns.pending().forEach { (turn, route) ->
                if (!route.consent.valid) keepOriginalAfterChange(turn, route, afterChange)
            }
            cancelPendingCleanups { !it.consent.valid }
        }
        if (Looper.myLooper() == Looper.getMainLooper()) discard.run() else mainHandler.post(discard)
    }
    /** 雲端語音辨識（選配）：有開關、有 key、語言支援時才錄一份給雲端；失敗照用系統結果。 */
    private val cloudRecorder = CloudRecorder()
    /** 每次離開輸入框就加一：非同步結果回來時用它判斷還是不是同一個欄位。 */
    private var inputGeneration = 0
    private var lastStartedConnection: android.view.inputmethod.InputConnection? = null
    private var lastStartedFieldId = -1
    private var lastStartedPackage: String? = null
    private var blockedEditor = true

    private fun blocksVoice(info: EditorInfo?) =
        info == null || FieldShape.isSecret(info.inputType, info.hintText)

    private fun sensitiveEditor() = blockedEditor || blocksVoice(currentInputEditorInfo)

    private fun blockSensitiveVoice(): Boolean {
        if (!sensitiveEditor()) return false
        keyboard?.setHint(getString(R.string.hint_private_field), error = false)
        return true
    }
    private val cloudWorker = java.util.concurrent.Executors.newSingleThreadExecutor { r ->
        Thread(r, "cloud-asr-worker").apply { isDaemon = true }
    }
    private var cloudSamples: FloatArray? = null
    /** Q3 邊錄邊傳：錄音中先送前面的段，講完只等最後一段（null＝沒走分段，走整段一次送）。 */
    private var liveCloud: LiveCloudASR? = null
    /** Q3：還沒講完的最後一段（stop 之後才拿得到）。 */
    private var liveCloudLastChunk: FloatArray? = null
    private var cloudKey: String? = null
    private var cloudProvider: SmartCleanup.Provider? = null
    // 分段、整段與重送都只能用開始錄音時告知的服務和金鑰。
    private var cloudBackups = emptyList<Pair<SmartCleanup.Provider, String>>()
    private var cloudAsrRunning = false
    private var cloudAsrJobs = 0
    /** 取回雲端錄音（按停）的時間：有裝置端文字可退時，雲端重辨識的總時限從這一刻算（capture-latency-v1）。 */
    private var cloudStoppedAtNanos = 0L
    /** 這一次按停的時間（量「按停到辨識完成」，見 [StopLatencyLog]）；early＝按停當下就送了雲端最後一段。 */
    private class StopMark(val turn: Int, val atNanos: Long, var early: Boolean)
    private var stopMark: StopMark? = null

    /** capture-latency-1：按停當下就開跑的雲端最後一段，連同它的紀錄與分段工作（取消時一起收掉）。 */
    private class EarlyCloud(val finish: EarlyCloudFinish, val outcomes: CloudASR.OutcomeTap, val live: LiveCloudASR?) {
        fun cancel() { finish.cancel(); live?.abandon() }
    }
    /**
     * 按停時開跑的那一份，記著是哪一次語音的：還沒被 [deliverWithCloud] 拿走的（pending）與已經在等的（running）。
     * ✕ 只中斷被取消的那一次自己的（別讓網路白跑）；上一次還在等的照常跑完、照常貼。
     */
    private val earlyJobs = TurnCloudJobs<EarlyCloud> { it.cancel() }
    /** 按停時開跑的那一份自己一條執行緒：不排在 [cloudWorker] 上一段還在等網路的工作後面。 */
    private val earlyExecutor = java.util.concurrent.Executor { r ->
        Thread(r, "cloud-asr-early").apply { isDaemon = true }.start()
    }
    /** 每次開始雲端錄音就加一：錄音執行緒 post 回來的上限通知要對得上這一次才算數。 */
    private var cloudRecordingGeneration = 0
    /** 短暫提示與它的到期時間（[showNotice]）：送出文字後宿主會回呼 onUpdateSelection，不能馬上被待機提示蓋掉。 */
    private var notice: String? = null
    private var noticeUntil = 0L
    private var noticeError = false
    private var noticeSettings = false

    // ── 候選列的預測（對齊 iOS `KeyboardViewController`）──

    private sealed interface Suggestions {
        data object None : Suggestions
        /** `context`＝剛送出的文字（接著點聯想詞會一路累加，用結尾找下一段）。 */
        data class Association(val context: String, val items: List<String>) : Suggestions
        data class English(val items: List<String>) : Suggestions
    }

    private var suggestions: Suggestions = Suggestions.None
    /** 系統拼字檢查是非同步的：回來時在這裡判斷是不是同一個字、同一個輸入框，不是就丟掉。 */
    private var englishSuggester: EnglishSuggester? = null

    private fun suggester(): EnglishSuggester = englishSuggester ?: EnglishSuggester(this) { word, items ->
        val generation = inputGeneration
        keyboard?.post {
            if (generation != inputGeneration || !allowsSuggestions()) return@post
            if (ime != null) return@post                            // 換回中文
            if (com.utuvo.type.core.EnglishSuggestions.currentWord(englishWord) != word) return@post  // 字早被改掉
            suggestions = if (items.isEmpty()) Suggestions.None else Suggestions.English(items)
            keyboard?.showSuggestions(items)
        }
    }.also { englishSuggester = it }
    /** 英文：游標前正在打的字。自己插的字母直接累加（打字熱路徑不問宿主）；刪字、外部變動時從游標前文字重算。 */
    private var englishWord = ""
    private var englishRefreshScheduled = false

    private val prefs by lazy { getSharedPreferences("keyboard", MODE_PRIVATE) }
    private var hantUsesPinyin: Boolean
        get() = HantInput.usesPinyin(this)
        set(v) { HantInput.setUsesPinyin(this, v) }

    /** 繁中修正的詞表（OpenCC 約 1 MB）要先讀；鍵盤服務一開就丟背景執行緒載，別拖到第一次貼上逐字稿。 */
    private fun preloadFixers() {
        if (ChineseFixers.ready()) return
        Thread({ runCatching { ChineseFixers.configure(this) } }, "chinese-fixers-warmup")
            .apply { isDaemon = true; start() }
    }

    override fun onCreateInputView(): View = createKeyboardView()

    /**
     * 組出鍵盤畫面。用的是**當下介面語言**的 context，
     * 語言換掉時要整個重畫（Service 不會因語言變化而重建）。
     */
    private fun createKeyboardView(): KeyboardView {
        val ctx = localeContext()
        keyboardLocale = localeTag()
        val v = KeyboardView(ctx, object : KeyboardView.Listener {
            override fun onOrbTap() {
                if (!listening) { translateTarget = null; refreshContext() }
                toggleListening()
            }
            override fun onTranslateArm() { keyboard?.showTranscript("") }
            override fun onTranslateCancel() {
                translateTarget = null
                mode = KeyboardMode.Dictate
                refreshContext()
            }
            override fun onTranslatePick(target: Translation.Target) {
                if (blockSensitiveVoice()) return
                translateTarget = target
                mode = KeyboardMode.Translate(target)
                keyboard?.setEditMode(false)
                Translation.prepare(this@UTUVOImeService, target.code)   // 講話的這幾秒先下載模型（第一次）
                startListening()
            }
            override fun onDictationLanguage(language: DictationLanguage) {
                // KeyboardView 自己寫進 prefs 了；這裡只要讓提示與雲端路徑知道現在講哪一種語言。
                keyboard?.setHint(getString(R.string.hint_language_changed, getString(language.labelRes)), error = false)
            }
            override fun onSurfaceChanged(surface: KeyboardView.Surface) = switchSurface(surface)
            override fun onCompose(key: Char) { compose(key) }
            override fun onInsert(text: String) = insert(text)
            override fun markTarget() = currentMark()
            override fun replaceMark(target: MarkTarget, symbol: String) {
                if (currentMark() != target) return
                if (exit.here().replace(1, 0, symbol, target.mark.toString())) {
                    dropInsertUndo()
                    syncAutoCapitalization()
                }
            }
            override fun onPhoneDictation() {
                if (!listening && !turns.cancellable && !blockSensitiveVoice() &&
                    voiceMode == VoiceMode.DICTATE && translateTarget == null) {
                    startListening(null, phoneOnly = true)
                }
            }
            override fun onOpenSettings() {
                cancelVisibleWork()
                startActivity(Intent(this@UTUVOImeService, MainActivity::class.java)
                    .setAction(MainActivity.SHOW_SMART_SETTINGS)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP))
            }
            override fun onDelete() = delete()
            override fun onSpace() = space()
            override fun onEnter() = enter()
            override fun onPickCandidate(index: Int) = pick(index)
            override fun onToggleCandidatePanel() = toggleCandidatePanel()
            override fun onToggleHantInput() {
                commitComposition()
                hantUsesPinyin = !hantUsesPinyin
                switchSurface(KeyboardView.Surface.HANT)
            }
            override fun onSwitchKeyboard() { switchToNextInputMethod(false) }
            override fun onVoiceModeSelected(mode: VoiceMode) { selectVoiceMode(mode) }
            override fun onEditScopePicked(scope: EditScope) { pickEditScope(scope) }
            override fun onAnswerInsert(text: String) {
                if (text.isEmpty()) undoVoiceEdit() else insertAnswerAtCursor(text)
            }
            override fun onAnswerCopy(text: String) { copyAnswer(text) }
            override fun onAnswerDismiss() { dismissAnswer() }
            override fun onVoiceCancel() { cancelVoiceTurn() }
            override fun onInsertUndo() { undoVoiceEdit() }
            override fun onHoldTip() { showNotice(getString(R.string.hint_hold_tip), HOLD_TIP_MILLIS, revert = true) }
            override fun onUndoInsert(text: String) = undoInsert(text)
            override fun onUndoCompose() = undoCompose()
            override fun onUndoDelete() = undoDelete()
            override fun onUndoSpace() = undoSpace()
            override fun onKeyReleased() = forgetKey()
        })
        keyboard = v
        return v
    }

    override fun onCreate() {
        super.onCreate()
        CloudConsent.observe(cloudChanged)
        HistoryExpiry.onOpen(this)
    }

    /** 宿主可以在重啟時替換編輯器，即使編號、文字和選取都相同也不能沿用。 */
    private fun enterEditor(info: EditorInfo?, restarting: Boolean, newInput: Boolean = false) {
        val blocked = blocksVoice(info)
        val connection = currentInputConnection
        val app = info?.packageName.orEmpty()
        val key = info?.takeIf { it.inputType != android.text.InputType.TYPE_NULL || it.fieldId > 0 }?.let {
            FieldKey(app, it.fieldId, it.inputType, it.fieldName, it.hintText?.toString())
        }
        if (newInput || !restarting || blocked || connection == null || lastStartedConnection !== connection ||
            lastStartedFieldId != info?.fieldId || lastStartedPackage != app || fields.here.key != key) {
            val now = android.os.SystemClock.elapsedRealtime()
            val previousField = fields.here
            val idleMode = voiceMode.takeIf {
                newInput && restarting && !blocked && !blockedEditor && !turns.cancellable &&
                    !listening && inputViewStarted && it != VoiceMode.DICTATE
            }
            val folding = !blocked && foldField != null && now <= foldUntil && key != null && foldField?.key == key
            leaveEditor(allowPreview = folding)
            if (newInput) {
                awaitingFoldReconnect = false
                fields.start(app, key, restarting, secret = blocked, now = now, passing = !screenInUse())
                // 只留同一欄尚未開錄的模式。leaveEditor 已經撤回舊請求，範圍也必須重選。
                if (idleMode != null && fields.here === previousField) voiceMode = idleMode
                if (!folding) {
                    foldedPreviews.clear()
                    foldField = null
                }
            }
            waitingCards.removeAll { !fields.mayReturn(it.field) || it.field.secret }
            ime?.reset()
            composedKeys.clear()
            composeContext = ""
            rerankGeneration++
        }
        blockedEditor = blocked
        lastStartedConnection = connection
        lastStartedFieldId = info?.fieldId ?: -1
        lastStartedPackage = info?.packageName
    }

    private fun screenInUse(): Boolean = getSystemService(android.os.PowerManager::class.java)?.isInteractive != false &&
        getSystemService(android.app.KeyguardManager::class.java)?.isKeyguardLocked != true

    override fun onConfigurationChanged(newConfig: android.content.res.Configuration) {
        val now = android.os.SystemClock.elapsedRealtime()
        fields.rebuilding(now)
        foldField = fields.here
        foldUntil = now + 3000
        awaitingFoldReconnect = foldField != null
        val hint = keyboard?.recordingHintText()
        val layout = keyboard?.activeSurface
        sameConnection = true
        try {
            super.onConfigurationChanged(newConfig)
        } finally {
            sameConnection = false
        }
        if (listening && turns.cancellable) restoreRecording(hint)
        else if (inputViewStarted && layout != null && layout != KeyboardView.Surface.VOICE) {
            // 只換畫面，不重打、送出或清空正在組的字。
            keyboard?.show(layout, hantUsesPinyin)
            val moving = newConfig.screenWidthDp != composingWidth && newConfig.screenWidthDp > 0
            if (moving && ime?.isEmpty == false && screenInUse() &&
                composingUntil > android.os.SystemClock.uptimeMillis()) {
                keepComposing(true, newConfig.screenWidthDp)
            } else keyboard?.holdCompositionUntil(composingUntil)
            ime?.let { keyboard?.showCandidates(it.conversion, it.candidates) }
            syncAutoCapitalization()
        } else if (inputViewStarted) showWaitingCard()
    }

    private fun restoreRecording(hint: String?) {
        keyboard?.apply {
            show(KeyboardView.Surface.VOICE, hantUsesPinyin)
            setVoiceMode(voiceMode)
            setListening(true)
            setCancelVisible(true)
            if (!hint.isNullOrBlank()) setHint(hint, error = false)
            showTranscript(session?.preview(lastPartial) ?: lastPartial)
        }
    }

    override fun onStartInput(attribute: EditorInfo?, restarting: Boolean) {
        super.onStartInput(attribute, restarting)
        if (sameConnection) return
        // restartInput 可以重用連線，甚至把它改指另一欄。新的輸入事件一律收回舊欄的傳送與寫入權。
        enterEditor(attribute, restarting, newInput = true)
        inputStarted = true
    }

    override fun onStartInputView(info: EditorInfo?, restarting: Boolean) {
        if (!sameConnection) enterEditor(info, restarting)
        inputViewStarted = true
        // App 內（或系統設定）換了介面語言：鍵盤畫面還是舊語言的，重建再用。
        if (keyboard != null && keyboardLocale != null && keyboardLocale != localeTag()) {
            val v = createKeyboardView()
            keyboard = v
            setInputView(v)
        }
        super.onStartInputView(info, restarting)
        keyboard?.closeSymbols()
        // 打字鍵盤增刪排序：每次叫出鍵盤讀一次設定；目前那個被關掉就回語音。
        keyboard?.let { kb -> if (!kb.setEnabledTyping(TypingSurfaces.enabled(this))) switchSurface(KeyboardView.Surface.VOICE) }
        preloadFixers()
        // 每次叫出鍵盤從語音開始（打字是修正用的）。錄音中不切。
        // 提示也重設：錄音被中斷（鍵盤收起又叫出）時，否則會一直卡在「整理中…」（真機實測）。
        if (!listening) {
            if (!sameConnection) switchSurface(KeyboardView.Surface.VOICE)
            keyboard?.setVoiceMode(voiceMode)
            keyboard?.setCancelVisible(turns.cancellable)
            keyboard?.showTranscript("")
            keyboard?.showModeRow(true)
            keyboard?.setHint(getString(R.string.hint_idle), error = false)
            // 別處（主 app）改過聽寫語言或翻譯語言：叫出鍵盤時同步回徽章與弧。
            keyboard?.setDictationLanguage(dictation())
            if (voiceMode == VoiceMode.SPEAK_TO_EDIT && canReadContext() && selectedText().isNullOrBlank())
                keyboard?.showScopePicker(allTextAvailable())
        }
        refreshContext()
        // 個人字典／詞庫包可能在別處改過：重新抓使用者詞，英文建議才不會用到舊的。
        if (!listening) {
            putCardAway()
            showFoldedTranslations()
            showWaitingCard()
        }
        EnglishUserTerms.reload()
        clearSuggestions()
        englishWord = ""
        keyboard?.setEnterLabel(enterLabel(info))
        keyboard?.showSwitchKey(shouldOfferSwitchingToNextInputMethod())
        syncAutoCapitalization()
    }

    /** 游標在別的地方（或換了一個輸入框）→ 重新判斷句首要不要大寫（同 iOS `textDidChange` 路徑）。 */
    override fun onUpdateSelection(oldSelStart: Int, oldSelEnd: Int, newSelStart: Int, newSelEnd: Int, candidatesStartIndex: Int, candidatesEndIndex: Int) {
        super.onUpdateSelection(oldSelStart, oldSelEnd, newSelStart, newSelEnd, candidatesStartIndex, candidatesEndIndex)
        // 連中途移開再移回也不接受。不要只在結果回來時比對最後的位置。
        turns.pending().forEach { (turn, route) ->
            if (route.editor?.at(newSelStart, newSelEnd) != true || !sameEditor(route)) targetChanged(turn)
        }
        cancelPendingCleanups { !it.target.at(newSelStart, newSelEnd) || !cleanupMatches(it) }
        syncAutoCapitalization()
        // 使用者自己選了一段字（或取消選取）→ 提示與光球顏色要立刻跟上（同 iOS `refreshContext`）。
        // 組字中不算：Android 在輸入期間會把組字區報成選取，那會讓光球一直顯示「說出要怎麼改」。
        if (!listening && ime == null) refreshContext()
        // 宿主那邊的文字或游標變了（不是我們插的）：英文模式重讀游標前的字。
        if (ime == null && allowsSuggestions()) {
            val word = com.utuvo.type.core.EnglishSuggestions.currentWord(textBeforeCursor())
            if (word != englishWord) {
                englishWord = word
                scheduleEnglishSuggestions()
            }
        }
    }

    /** 先讓所有回呼和送出前檢查失效，再釋放錄音。換欄位絕不能走「按停送出」。 */
    private fun leaveEditor(allowPreview: Boolean = false) {
        keepComposing(false)
        putCardAway()
        // 只有旋轉或摺疊時抵達的結果能交回本人確認，原本的送出權一律失效。
        for ((id, route) in turns.pending()) preserveDetached(id, route, allowPreview)
        translating.clear()
        heldInsertions.clear()
        originals.clear()
        inFlightWords.clear()
        englishSuggester?.destroy()
        englishSuggester = null
        voiceUndoSlot = null
        lastStartedConnection = null
        blockedEditor = true
        inputGeneration++
        turns.leaveEditor()
        cancelPendingCleanups()
        translateCleanup?.second?.cancel()
        translateCleanup = null
        earlyJobs.cancelAll()
        if (session != null || listening) stopCapture()
        else dropCloudRecording()
        activeCleanupContext = SmartCleanup.CleanupContext()
        lastDictation = null
        learner.dictationInserted("")
        forgetKey()
        clearSuggestions()
        englishWord = ""
        chain.clear()
        translateTarget = null
        resetVoiceModeState()
        voiceUndo = null
        dropInsertUndo()
        keyboard?.hideAnswerCard()
        keyboard?.showTranscript("")
        keyboard?.setCancelVisible(false)
        notice = null
    }

    override fun onFinishInputView(finishingInput: Boolean) {
        if (!sameConnection) {
            if (!screenInUse()) fields.screenOff()
            inputViewStarted = false
            commitComposition()
            leaveEditor()
            keyboard?.closeSymbols()
        }
        super.onFinishInputView(finishingInput)
    }

    override fun onWindowHidden() {
        if (!sameConnection) {
            inputViewStarted = false
            leaveEditor()
        }
        super.onWindowHidden()
    }

    override fun onFinishInput() {
        if (!sameConnection) {
            if (!screenInUse()) fields.screenOff()
            inputStarted = false
            leaveEditor()
        }
        super.onFinishInput()
    }

    override fun onDestroy() {
        CloudConsent.remove(cloudChanged)
        leaveEditor()
        mainHandler.removeCallbacks(restartRunnable)
        onDeviceRecognizer?.destroy()
        cloudRecognizer?.destroy()
        recognizer = null
        cloudWorker.shutdown()
        englishSuggester?.destroy()
        englishSuggester = null
        rerankGeneration++
        ZcReranker.release()
        super.onDestroy()
    }

    /** 記憶體吃緊：把 0c 的 OrtSession 關掉（下次需要時會重新從 assets 載入）。 */
    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        if (level >= TRIM_MEMORY_RUNNING_LOW) {
            rerankGeneration++
            ZcReranker.release()
        }
    }

    // ── 打字 ──

    private fun cancelVisibleWork() {
        turns.pending().forEach { (id, _) -> discardTurn(id) }
        cancelPendingCleanups()
        foldedPreviews.clear()
    }

    private fun switchSurface(surface: KeyboardView.Surface) {
        // 換去打字＝要自己改字了：剛才那段聽寫／翻譯的一鍵復原作廢（回來不會再出現過期的「復原」）。
        if (surface != KeyboardView.Surface.VOICE) {
            cancelVisibleWork()
            dropInsertUndo()
            putCardAway()
        }
        commitComposition()
        ime = when (surface) {
            KeyboardView.Surface.HANT -> session(if (hantUsesPinyin) ImeSession.Kind.PINYIN_HANT else ImeSession.Kind.ZHUYIN)
            KeyboardView.Surface.HANS -> session(ImeSession.Kind.PINYIN)
            else -> null
        }
        clearSuggestions()
        englishWord = ""
        keyboard?.show(surface, hantUsesPinyin)
        if (surface == KeyboardView.Surface.EN && allowsSuggestions()) {
            EnglishWords.preload(this)
            englishWord = com.utuvo.type.core.EnglishSuggestions.currentWord(textBeforeCursor())
            scheduleEnglishSuggestions()
        }
        refreshComposition()
    }

    private fun session(kind: ImeSession.Kind) = sessions.getOrPut(kind) { ImeSession(this, kind) }

    /** 游標前的文字（英文建議、英文選字都要以宿主當下的文字為準，不靠累加的 englishWord）。 */
    private fun textBeforeCursor(n: Int = 64): String? =
        if (sensitiveEditor()) null else currentInputConnection?.getTextBeforeCursor(n, 0)?.toString()

    // 只有按鍵或正在組字時切換螢幕寬度才續計。候選重排不續計，已經閒置或鎖定也不能喚醒。
    private var composingUntil = 0L
    private var composingWidth = 0
    private fun keepComposing(active: Boolean, width: Int = resources.configuration.screenWidthDp) {
        composingWidth = if (active) width else 0
        composingUntil = if (active) android.os.SystemClock.uptimeMillis() + 12_000L else 0L
        keyboard?.holdCompositionUntil(composingUntil)
    }

    private fun refreshComposition() {
        // 組字一變（打字、選字、刪字）整頁候選就過期了：收起來，候選列回到一般的前 20 個。
        keyboard?.hideCandidatePanel()
        val s = ime
        if (s == null || s.isEmpty) {
            keepComposing(false)
            keyboard?.showCandidates("", emptyList())
            return
        }
        exit.here().compose(s.preedit)
        if (!s.isEmpty) suggestions = Suggestions.None
        // 第 0 格＝整串送出會得到的字（注音簡拼時輸入框顯示 ㄋㄏ、第 0 格顯示 你好）。
        keyboard?.showCandidates(s.conversion, s.candidates)
        scheduleRerank()
    }

    /**
     * 0c 上下文重排（AI 選字）：整句讀音已定時，把引擎的 K-best 候選丟給模型重新排序。
     * 主執行緒只取讀音與上文（都很便宜），延遲 80 ms 後整條（K-best ＋ 推論）在推論執行緒跑。
     * 回來時 generation 沒變、讀音也沒變才套用。送出不等推論——推論沒回來就用引擎原本的字。
     */
    private fun scheduleRerank() {
        val s = ime ?: return
        if (sensitiveEditor() || !HantInput.aiRerank(this)) return
        val readings = s.rerankInput() ?: return
        val generation = ++rerankGeneration
        val contextText = composeContext
        val slot = exit.here()
        val handler = Handler(Looper.getMainLooper())
        handler.postDelayed({
            if (generation != rerankGeneration) return@postDelayed
            ZcReranker.executor().execute {
                val kbest = s.kBestForRerank(readings)
                if (kbest.isEmpty()) return@execute
                ZcReranker.rerankOnBackground(this, contextText, readings, kbest) { text ->
                    handler.post {
                        val now = ime ?: return@post
                        // 這期間使用者又打字了（讀音變了）或又排了一次序 → 這份結果丟掉
                        if (generation != rerankGeneration) return@post
                        if (text == null || now.completeReadingsForRerank() != readings) return@post
                        val before = now.conversion
                        now.applyRerank(readings, text)
                        if (now.conversion == before) return@post   // 選到的就是第 0 名，不用動畫面
                        if (!slot.compose(now.preedit)) return@post   // 已經換到別的輸入框
                        keyboard?.showCandidates(now.conversion, now.candidates)
                    }
                }
            }
        }, 80)
    }

    /** 打一個組字鍵；新的組字從頭開始記按鍵序列（空白收回時要重打回去）。 */
    private fun compose(key: Char) {
        // 新的組字從空開始：這時的游標前文字就是 0c 重排用的上文（一定要在 setComposingText 之前取，
        // 否則上文會含組字本身）。
        if (ime?.isEmpty != false) { composedKeys.clear(); composeContext = textBeforeCursor(64).orEmpty() }
        ime?.type(key)
        keepComposing(ime?.isEmpty == false)
        if (!sensitiveEditor()) composedKeys.append(key)
        refreshComposition()
    }

    /** 送出整段組字；回傳送出的文字（空白收回要知道剛剛送出去幾個字）。 */
    private fun commitComposition(bySpace: Boolean = false): String? {
        val s = ime ?: return null
        if (s.isEmpty) { composedKeys.clear(); return null }
        val preedit = if (bySpace) s.preedit else ""
        keepComposing(false)
        val text = s.commitAll()
        val slot = exit.here()
        if (bySpace && !sensitiveEditor()) lastInserted = slot.rememberKey(text, preedit)
        if (!slot.insert(text)) lastInserted = null
        learnTyped(text)
        keyboard?.showCandidates("", emptyList())
        return text
    }

    private fun currentMark(): MarkTarget? {
        if (sensitiveEditor()) return null
        val ic = currentInputConnection ?: return null
        val (start, end) = selectionOffsets(ic) ?: return null
        if (start <= 0 || start != end) return null
        val mark = ic.getTextBeforeCursor(1, 0)?.lastOrNull() ?: return null
        if (mark.category !in setOf(CharCategory.CONNECTOR_PUNCTUATION, CharCategory.DASH_PUNCTUATION,
                CharCategory.START_PUNCTUATION, CharCategory.END_PUNCTUATION, CharCategory.OTHER_PUNCTUATION,
                CharCategory.INITIAL_QUOTE_PUNCTUATION, CharCategory.FINAL_QUOTE_PUNCTUATION)) return null
        return MarkTarget(start, mark)
    }

    private fun insert(text: String) {
        forgetKey()
        chain.clear()
        dropInsertUndo()
        commitComposition()
        val slot = exit.here()
        if (!sensitiveEditor()) lastInserted = slot.rememberKey(text)
        if (!slot.insert(text)) { lastInserted = null; return }
        learnTyped(text)
        syncAutoCapitalization()
        noteEnglishInserted(text)
    }

    /** 打回的字剛好修掉一個語音同音錯字 → 記進個人字典並提示（主 app 字典列表可刪）。 */
    private fun learnTyped(text: String) {
        if (sensitiveEditor()) return
        val (wrong, right) = learner.didType(text) ?: return
        // 使用者已經在字典頁忽略過同一組修正：不要再學回來。
        if (DictionaryStore.isIgnored(this, wrong, right) || wrong in DictionaryStore.entries(this)) return
        DictionaryStore.add(this, wrong, right, DictionarySync.Source.AUTO)
        keyboard?.setHint(getString(R.string.hint_learned, wrong, right), error = false)
    }

    private fun delete() {
        forgetKey()
        val s = ime
        if (s != null && s.backspace()) {
            // 組字引擎裡退掉的那一下不在文件裡，滑開也沒有東西要補回來（同 iOS）。
            lastDeleted = null
            if (composedKeys.isNotEmpty()) composedKeys.deleteCharAt(composedKeys.length - 1)
            if (s.isEmpty) exit.here().compose("")
            refreshComposition()
            return
        }
        chain.clear()
        dropInsertUndo()
        // Keep the entire grapheme for slide-off undo, including variation selectors and ZWJ.
        val slot = exit.here()
        if (sensitiveEditor()) {
            lastDeleted = null
            slot.press(KeyEvent.KEYCODE_DEL)
            return
        }
        val before = slot.keyBefore(32).orEmpty()
        val cluster = if (before.isEmpty()) null else {
            val boundaries = android.icu.text.BreakIterator.getCharacterInstance()
            boundaries.setText(before)
            before.substring(boundaries.preceding(before.length))
        }
        lastDeleted = slot.rememberKey("", cluster.orEmpty())
        if (!slot.open) return
        learner.willDelete(cluster?.singleOrNull())
        slot.backspace(lastDeleted)
        syncAutoCapitalization()
        // 刪字可能把整個字刪掉：從游標前的文字重算（不靠累加的 englishWord）。
        if (ime == null && allowsSuggestions()) {
            englishWord = com.utuvo.type.core.EnglishSuggestions.currentWord(textBeforeCursor())
            scheduleEnglishSuggestions()
        }
    }

    private fun space() {
        forgetKey()
        val s = ime
        if (s != null && !s.isEmpty) {
            // 注音：空白＝一聲收尾（還有打到一半的音時）；space() 回 false（簡拼／沒打聲調／只有聲母）
            // 就整串送出。拼音：直接送出。
            if (s.kind == ImeSession.Kind.ZHUYIN && s.hasComposing && s.space()) {
                spaceUndo = SpaceUndo(composedKeys.toList(), "")   // 沒送出字，只要收回聲調
                refreshComposition()
                return
            }
            val inserted = commitComposition(bySpace = true).orEmpty()
            spaceUndo = SpaceUndo(composedKeys.toList(), inserted)
            // 整串送出後接著給聯想詞（你好 → 嗎）：打字時空白最常用，聯想詞要跟著出現。
            if (inserted.isNotEmpty()) showAssociations(inserted)
            return
        }
        clearSuggestions()
        englishWord = ""
        dropInsertUndo()
        spaceUndo = SpaceUndo(emptyList(), " ")
        val slot = exit.here()
        if (!sensitiveEditor()) lastInserted = slot.rememberKey(" ")
        if (!slot.insert(" ")) lastInserted = null
        syncAutoCapitalization()
    }

    // ── 收回：手指滑開（> 20dp）或觸控被取消時，把按下去時做出的東西還原 ──

    /** 收回剛插的字／符號：把游標前面那幾個字刪掉。 */
    private fun undoInsert(text: String) {
        if (text.isEmpty()) return
        deleteCharsBeforeCursor(text)
        syncAutoCapitalization()
    }

    /** 收回剛刪的字：補回去。 */
    private fun undoDelete() {
        val change = lastDeleted ?: return
        lastDeleted = null
        if (!sensitiveEditor()) exit.here().undoKey(change)
        syncAutoCapitalization()
    }

    /** 收回剛組出來的音節：引擎退一格（同 iOS `typingUndoCompose` 的引擎倒退）。 */
    private fun undoCompose() {
        val s = ime ?: return
        if (s.isEmpty) return
        s.backspace()
        if (composedKeys.isNotEmpty()) composedKeys.deleteCharAt(composedKeys.length - 1)
        // 退到空：組字區要設成空字串而不是只 unmark，否則會留 ghost 字。
        if (s.isEmpty) exit.here().compose("")
        refreshComposition()
    }

    /**
     * 收回空白：中文組字送出時可能一次插了幾個字，先刪掉，再把原本的按鍵序列重打回去
     * （Android 的 ImeSession 沒有 snapshot/restore，只能重打）。
     */
    private fun undoSpace() {
        val undo = spaceUndo ?: return
        spaceUndo = null
        if (undo.inserted.isNotEmpty() && !deleteCharsBeforeCursor(undo.inserted, undo.keys.isNotEmpty())) return
        if (undo.keys.isNotEmpty()) replayComposition(undo.keys)
        syncAutoCapitalization()
    }

    /** 把這次組字清空再照順序重打一次（引擎已經是空的就直接打）。 */
    private fun replayComposition(keys: List<Char>) {
        val s = ime ?: return
        var guard = 0
        while (!s.isEmpty && guard++ < 256) s.backspace()
        keys.forEach { s.type(it) }
        composedKeys.setLength(0)
        keys.forEach { composedKeys.append(it) }
        refreshComposition()
    }

    /** 刪掉游標前剛剛插進去的那幾個字；內容對不上就不動（不要誤刪文件裡既有的字）。 */
    private fun deleteCharsBeforeCursor(expected: String, replay: Boolean = false): Boolean {
        val change = lastInserted ?: return false
        lastInserted = null
        if (sensitiveEditor() || expected.isEmpty() || expected != change.inserted) return false
        return exit.here().undoKey(change, replay)
    }

    /** 句首自動大寫：游標前的文字變了就把英文鍵盤的 Shift 狀態更新（同 iOS `updateAutoCapitalization`）。 */
    private fun syncAutoCapitalization() {
        keyboard?.updateAutoCapitalization(textBeforeCursor())
    }

    private fun enter() {
        val s = ime
        if (s != null && !s.isEmpty) { commitComposition(); return }
        dropInsertUndo()
        clearSuggestions()
        englishWord = ""
        val info = currentInputEditorInfo
        val action = effectiveAction(info)
        if (action != EditorInfo.IME_ACTION_NONE && action != EditorInfo.IME_ACTION_UNSPECIFIED) {
            exit.here().action(action)
        } else {
            exit.here().press(KeyEvent.KEYCODE_ENTER)
        }
    }

    /** 候選列／整頁的某一格。索引對應當下顯示的那份清單（聯想詞、英文建議、候選字共用一條路徑）。 */
    private fun pick(index: Int) {
        when (val s = suggestions) {
            is Suggestions.Association ->
                if (index in s.items.indices) return pickAssociation(s.items[index], s.context)
            is Suggestions.English ->
                if (index in s.items.indices) return pickEnglishSuggestion(s.items[index])
            Suggestions.None -> Unit
        }
        pickCandidate(index)
    }

    private fun pickCandidate(index: Int) {
        val s = ime ?: return
        val text = if (index < 0) s.commitAll() else s.select(index)
        if (text.isNotEmpty()) { exit.here().insert(text); learnTyped(text) }
        // 選字送出之後、refreshComposition 重算之前，ime 若還有剩餘組字，上文已經多出剛送出的字——
        // 這時不更新，後面 0c 重排會用到過期的上文（少了選中的那一段）。
        if (ime?.isEmpty == false) composeContext = textBeforeCursor(64).orEmpty()
        // 選字後 ime 可能還剩半段（例拼音吃掉「ni」、剩「hao」），refreshComposition 會更新輸入框的組字。
        refreshComposition()
        // 整串選完：接著給聯想詞（你好 → 嗎）。
        if (s.isEmpty && text.isNotEmpty()) showAssociations(text)
    }

    /** 候選列右端「⌄／⌃」：展開或收起整頁候選字。 */
    private fun toggleCandidatePanel() {
        if (keyboard?.isCandidatePanelVisible() == true) { keyboard?.hideCandidatePanel(); refreshComposition(); return }
        val s = ime ?: return
        if (s.isEmpty) return
        val items = s.allCandidates()
        if (items.isEmpty()) return
        // 候選列也換成同一份清單的前段，兩邊的索引才對得到同一個候選。
        suggestions = Suggestions.None
        keyboard?.showCandidatePanel(s.conversion, items)
    }

    // ── 聯想詞與英文建議 ──

    private fun showAssociations(after: String) {
        val s = ime ?: return
        if (!s.isEmpty) return
        val items = s.associationsAfter(after)
        suggestions = if (items.isEmpty()) Suggestions.None else Suggestions.Association(after, items)
        keyboard?.showSuggestions(if (items.isEmpty()) emptyList() else items)
    }

    private fun pickAssociation(text: String, context: String) {
        exit.here().insert(text)
        learnTyped(text)
        showAssociations(context + text)
    }

    private fun clearSuggestions() {
        if (suggestions === Suggestions.None) return
        suggestions = Suggestions.None
        keyboard?.showSuggestions(emptyList())
    }

    /** 英文插了字之後更新目前的字：字母（與字中撇號）累加，其他字元（空白、標點、數字）結束這個字。 */
    private fun allowsSuggestions(): Boolean = !sensitiveEditor() &&
        currentInputEditorInfo?.let { info ->
            (info.inputType and InputType.TYPE_MASK_CLASS) == InputType.TYPE_CLASS_TEXT &&
                (info.inputType and InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS) == 0
        } == true

    private fun noteEnglishInserted(text: String) {
        if (ime != null || !allowsSuggestions()) return
        if (text.length == 1 && com.utuvo.type.core.EnglishSuggestions.isWordCharacter(text[0])) englishWord += text
        else englishWord = ""
        scheduleEnglishSuggestions()
    }

    /**
     * 建議列在字插進宿主之後才算（下一輪主執行緒），查字典不拖慢按鍵本身；連打時只算最後一次。
     * 系統拼字檢查自己是背景非同步的，回來時由 englishSuggester 的 callback 判斷還算不算數。
     */
    private fun scheduleEnglishSuggestions() {
        if (englishRefreshScheduled) return
        englishRefreshScheduled = true
        keyboard?.post {
            englishRefreshScheduled = false
            if (ime != null || !allowsSuggestions()) return@post
            val word = com.utuvo.type.core.EnglishSuggestions.currentWord(englishWord)
            if (word.isEmpty()) {
                if (suggestions is Suggestions.English) { suggestions = Suggestions.None }
                keyboard?.showSuggestions(emptyList())
                return@post
            }
            suggester().request(word, EnglishUserTerms.of(this))
        }
    }

    /** 點英文建議：把游標前正在打的字換成建議、後面補一個空白（跟系統鍵盤一樣）。 */
    private fun pickEnglishSuggestion(suggestion: String) {
        // 以宿主當下的游標前文字為準重算要換掉的字，不靠累加的 englishWord（避免跟宿主不同步時刪錯字）。
        val word = com.utuvo.type.core.EnglishSuggestions.currentWord(textBeforeCursor())
        clearSuggestions()
        englishWord = ""
        if (word.isEmpty()) return
        val inserted = suggestion + " "
        if (!allowsSuggestions() || !exit.here().replace(word.length, 0, inserted, word)) return
        keyboard?.updateAutoCapitalization(inserted)
    }

    private fun effectiveAction(info: EditorInfo?): Int {
        val options = info?.imeOptions ?: return EditorInfo.IME_ACTION_NONE
        return if (options and EditorInfo.IME_FLAG_NO_ENTER_ACTION != 0) EditorInfo.IME_ACTION_NONE
            else options and EditorInfo.IME_MASK_ACTION
    }

    private fun enterLabel(info: EditorInfo?): String = when (effectiveAction(info)) {
        EditorInfo.IME_ACTION_SEND -> getString(R.string.key_send)
        EditorInfo.IME_ACTION_SEARCH -> getString(R.string.key_search)
        EditorInfo.IME_ACTION_GO -> getString(R.string.key_go)
        EditorInfo.IME_ACTION_DONE -> getString(R.string.key_done)
        EditorInfo.IME_ACTION_NEXT -> getString(R.string.key_next)
        else -> getString(R.string.key_return)
    }

    // ── 語音 ──

    private fun toggleListening() = if (listening) stopListening() else startListening()

    /** 宿主目前選取中的文字（沒選取回 null）。Android 對應 iOS `textDocumentProxy.selectedText`。 */
    private fun canReadContext(): Boolean = !sensitiveEditor() &&
        currentInputEditorInfo?.let { FieldShape.allowsContext(it.inputType, it.hintText) } == true

    private fun selectedText(): String? =
        if (canReadContext()) currentInputConnection?.getSelectedText(0)?.toString() else null

    // ── 語音模式（聽寫／幫我寫／改寫／問問題）──

    /** 切換語音模式。改寫模式且沒有選取文字時，先請使用者選範圍再開始講。 */
    private fun selectVoiceMode(next: VoiceMode) {
        if (blockSensitiveVoice()) return
        if (!canReadContext() && next == VoiceMode.SPEAK_TO_EDIT) {
            resetVoiceModeState()
            keyboard?.setHint(getString(R.string.hint_private_field), error = true)
            return
        }
        notice = null
        voiceMode = next
        dropInsertUndo()
        closeCard()
        keyboard?.showModeRow(true)
        keyboard?.setVoiceMode(next)
        when (next) {
            VoiceMode.SPEAK_TO_EDIT ->
                if (selectedText()?.trim().isNullOrEmpty()) keyboard?.showScopePicker(allTextAvailable())
                else keyboard?.hideScopePicker()
            else -> keyboard?.hideScopePicker()
        }
        refreshContext()
    }

    /**
     * 使用者選了改寫範圍。還沒選之前按光球不會開始錄音——避免不知道在改哪一段就送出指示。
     * 「全部文字」拿不到完整文字就不給（UI 那邊已經藏起來，這裡再擋一次）。
     */
    private fun pickEditScope(scope: EditScope) {
        if (blockSensitiveVoice() || !canReadContext()) {
            resetVoiceModeState()
            return
        }
        if (scope == EditScope.ALL && !allTextAvailable()) {
            keyboard?.setHint(getString(R.string.assistant_all_unavailable), error = true)
            return
        }
        keyboard?.hideScopePicker()
        refreshContext()
        startListening(scope)
    }

    private fun allTextAvailable() = canReadContext() && editTarget(EditScope.ALL) != null

    /** 拿不到絕對位置時不能用可能截短的前文長度代替。 */
    private fun cursorOffset(ic: android.view.inputmethod.InputConnection): Int? = selectionOffsets(ic)?.first

    /**
     * 選取範圍的絕對位置（起點, 終點；沒有選取時兩個一樣）。算法同 [cursorOffset]（它就是這裡的起點）。
     * 復原要確認使用者沒有又選了一段（[VoiceUndoPlan.canUndo]）。
     */
    private fun selectionOffsets(ic: android.view.inputmethod.InputConnection): Pair<Int, Int>? = runCatching {
        // ExtractedText.startOffset＋selectionStart 就是絕對位置（宿主只回一段文字時也成立）。
        // 拿不到 ExtractedText 就不給復原——「前文長度」當代理在兩處長度相同時會刪錯（luna-review B r2）。
        val extracted = ic.getExtractedText(android.view.inputmethod.ExtractedTextRequest(), 0)
            ?: return@runCatching null
        val offset = extracted.startOffset
        if (offset < 0 || extracted.selectionStart !in 0..(Int.MAX_VALUE - offset) ||
            extracted.selectionEnd !in 0..(Int.MAX_VALUE - offset)) null
        else (offset + extracted.selectionStart) to (offset + extracted.selectionEnd)
    }.getOrNull()

    /** 主執行緒讀取焦點、選取原文和這次將使用的欄位內容。宿主不提供位置就停止。 */
    private fun localCursor(ic: android.view.inputmethod.InputConnection): Int? {
        if (Build.VERSION.SDK_INT < 31) return null
        val window = ic.getSurroundingText(0, 0, 0) ?: return null
        if (window.selectionStart != window.selectionEnd || window.offset < 0 ||
            window.selectionStart !in 0..(Int.MAX_VALUE - window.offset)) return null
        return window.offset + window.selectionStart
    }

    private fun readTarget(voice: VoiceMode, scope: EditScope?, phoneOnly: Boolean = false): VoiceTarget? = runCatching {
        if (sensitiveEditor()) return null
        val input = fields.inputSession
        val info = currentInputEditorInfo ?: return null
        val ic = currentInputConnection ?: return null
        val readable = canReadContext()
        if (!readable && (voice != VoiceMode.DICTATE || scope != null)) return null
        val offsets = selectionOffsets(ic)
        if (offsets == null) {
            if (!readable || voice != VoiceMode.DICTATE || scope != null || translateTarget != null ||
                (!phoneOnly && (SmartCleanup.includeAppContext(this) || CloudASR.enabled(this) || SmartCleanup.isEnabled(this)))) return null
            val at = localCursor(ic) ?: return null
            if (input !== fields.inputSession || currentInputConnection !== ic) return null
            return VoiceTarget(inputGeneration, info.packageName, info.fieldId, info.inputType, at, at, "",
                null, null, null, null, localOnly = true)
        }
        val (start, end) = offsets
        val raw = if (start == end) "" else {
            if (!readable || scope != null) return null
            ic.getSelectedText(0)?.toString() ?: return null
        }
        if (raw.length != kotlin.math.abs(start - end)) return null
        val context = readable && !phoneOnly && SmartCleanup.includeAppContext(this)
        val before = if (context || voice == VoiceMode.HELP_WRITE)
            ic.getTextBeforeCursor(VoiceModes.CONTEXT_LIMIT, 0)?.toString() ?: return null else null
        val after = if (context) ic.getTextAfterCursor(200, 0)?.toString() ?: return null else null
        val edit = if (scope != null) editTarget(scope, start) ?: return null else null
        // 欄位切換中，各個查詢可能一部分仍指向上一格。游標和字數一樣也不能當成同一份原稿。
        if (raw.isNotEmpty() || before != null || after != null || edit != null) {
            val window = FieldExit.extract(ic) ?: return null
            val low = minOf(start, end)
            val high = maxOf(start, end)
            if (window.start != start || window.end != end || !window.matches(low, raw)) return null
            if (before != null && (before.length > VoiceModes.CONTEXT_LIMIT ||
                    !window.matches(low - before.length, before))) return null
            if (after != null && (after.length > 200 || !window.matches(high, after))) return null
            if (edit != null && !window.matches(start - edit.back, edit.original)) return null
        } else if (selectionOffsets(ic) != offsets) return null
        if (input !== fields.inputSession || currentInputConnection !== ic) return null
        VoiceTarget(inputGeneration, info.packageName, info.fieldId, info.inputType, start, end, raw,
            before, after, if (context) info.hintText?.take(120)?.toString() else null, edit)
    }.getOrNull()

    private fun targetMatches(route: TurnSnapshot) = route.consent.valid && sameEditor(route)

    private fun sameEditor(route: TurnSnapshot): Boolean =
        inputStarted && route.field === fields.here && currentInputConnection === lastStartedConnection &&
            route.editor != null && (!route.editor.localOnly || route.dictating) &&
            route.editor == readTarget(route.voiceMode, route.scope, route.phoneOnly)

    /** 網路工作在寫出前要透過主執行緒核對正在編輯的位置，拿不到回覆一律拒絕。 */
    private fun checkedOnMain(check: () -> Boolean): Boolean {
        if (Looper.myLooper() == Looper.getMainLooper()) return check()
        val task = java.util.concurrent.FutureTask { check() }
        if (!mainHandler.post(task)) return false
        return try {
            task.get(1500, java.util.concurrent.TimeUnit.MILLISECONDS)
        } catch (error: Exception) {
            if (error is InterruptedException) Thread.currentThread().interrupt()
            task.cancel(false)
            false
        }
    }

    private fun turnAllowed(turn: Int): Boolean {
        if (!turns.isLive(turn) || turns.snapshot(turn)?.consent?.valid != true) return false
        val ok = checkedOnMain {
            turns.isLive(turn) && turns.snapshot(turn)?.let(::targetMatches) == true
        }
        if (!ok && turns.snapshot(turn)?.consent?.valid == true) {
            if (Looper.myLooper() == Looper.getMainLooper()) targetChanged(turn)
            else mainHandler.post { targetChanged(turn) }
        }
        return ok && turns.isLive(turn) && turns.snapshot(turn) != null
    }

    /** 先關傳送。連續修改、換欄與未顯示提示的請求都不能借用新設定。 */
    private fun keepOriginalAfterChange(id: Int, route: TurnSnapshot, revision: CloudConsent) {
        if (!revision.valid || originals.containsKey(id) || !sameEditor(route)) {
            discardTurn(id)
            return
        }
        val recording = turns.isLatest(id) && turns.phase == VoiceTurns.Phase.RECORDING
        // 備援設為自動或只開啟整理時，開錄前的缺金鑰提示可能為空。撤掉最後一把後，
        // 已啟動的手機辨識仍要能完成；原有的傳送許可已作廢，不能重新選路。
        val lostLast = route.dictating && route.hadService && !SmartCleanup.anyKeySaved(this)
        val missing = missingKeyHint(route.mode, route.voiceMode)
            ?: if (lostLast) SmartCleanup.noRouteHint(this) else null
        if (recording && (!route.audioAnnounced || missing == null)) {
            discardTurn(id)
            return
        }
        val spoken = heldInsertions[id] ?: inFlightWords[id]
        val reason = missing ?: getString(if (route.dictating) R.string.hint_cloud_changed_fallback
                                        else R.string.hint_settings_changed_unsent)
        val original = OriginalOnly(revision, reason, missing != null)
        originals[id] = original
        earlyJobs.cancelTurn(id)
        translateCleanup?.takeIf { it.first == id }?.let { it.second.cancel(); translateCleanup = null }
        if (turns.isLatest(id)) {
            // 原先的手機語音服務若正在讀取同一條收音管線，讓它讀完，關閉後續分段和整段上傳。
            if (recording && micPipeQueue != null && CloudASR.enabled(this)) {
                stopLiveCloud()
                liveCloudLastChunk = null
                cloudProvider = null
                cloudKey = null
                cloudSamples = null
                cloudBackups = emptyList()
            } else {
                dropCloudRecording()
            }
            if (recording) {
                val offline = recognizer != null && recognizer === onDeviceRecognizer
                keyboard?.setHint(recordingHint.dictating(RecordingRoute.of(offline, null, emptyList()), null, null), false)
            }
        }
        if (spoken != null) {
            // 傳送中的改寫或譯文不能再替換原文。保留本人說的話，讓本人決定是否插入。
            keepOriginal(id, route, spoken, original, mayPaste = route.dictating && missing != null)
        }
    }

    private fun keepOriginal(id: Int, route: TurnSnapshot, spoken: String, original: OriginalOnly,
                             mayPaste: Boolean = true) {
        // 雲端授權失效正是進入這條本機路徑的原因。取消、再改設定、換連線仍一律擋下。
        if (!turns.ownsOriginal(id) || !original.afterChange.valid || !sameEditor(route)) {
            discardTurn(id)
            return
        }
        val editor = requireNotNull(route.editor)
        val plain = mayPaste && (route.dictating || route.translateTarget != null)
        val paste = plain && editor.start == editor.end && editor.edit == null && spoken.isNotBlank()
        endTurn(id)
        resetVoiceModeStateFor(id)
        if (turns.isLatest(id)) {
            translateTarget = null
            keyboard?.showTranscript("")
        }
        if (spoken.isBlank()) return
        if (paste && slotOf(route).write(editor.start, editor.end, editor.start, "", spoken) {
                original.afterChange.valid && !sensitiveEditor()
            }) {
            noteDictation(spoken, spoken, id, route)
            advanceFollowing(id, route, spoken)
            if (mayTell(id)) {
                if (route.dictating && original.missing && SmartCleanup.takeNoKeyNotice(this))
                    showNotice(getString(R.string.hint_refine_skipped_no_key), revert = true, settings = true)
                else showNotice(original.reason, error = original.missing, settings = original.missing)
            }
        } else {
            if (mayTell(id)) notice = null
            writeHistory(route, spoken, spoken, turns.seconds(id) ?: 0)
            showAnswerCard(spoken, original.reason, route.field)
            if (mayTell(id)) keyboard?.setHint(original.reason, error = true)
        }
    }

    private fun deliverOriginal(id: Int, spoken: String): Boolean {
        val original = originals[id] ?: return false
        val route = turns.snapshot(id) ?: return true
        keepOriginal(id, route, spoken, original)
        return true
    }

    /** 同一欄移動了游標。只交還使用者的聲音文字，不取用新選取、不寫入、不當成成功。 */
    private fun targetChanged(turn: Int) {
        val route = turns.snapshot(turn) ?: return
        if (rebuilding(route) || (awaitingFoldReconnect && foldField === route.field)) {
            // 宿主可能已銷毀欄位，晚一點才送 onFinishInput；先保住剛剛聽到的字。
            preserveDetached(turn, route)
        } else if (inputViewStarted && inputStarted && route.field === fields.here && !route.field.secret &&
            route.consent.valid && currentInputConnection === lastStartedConnection &&
            turns.ownsOriginal(turn) && !sensitiveEditor()) {
            val spoken = spokenSoFar(turn)
            if (!spoken.isNullOrBlank()) showAnswerCard(spoken, getString(R.string.assistant_text_changed), route.field)
        }
        discardTurn(turn)
    }

    private fun discardTurn(turn: Int) {
        cloudDetached.remove(turn)
        if (turns.snapshot(turn) == null) return
        if (turns.isLatest(turn) && turns.cancellable) {
            cancelVoiceTurn(byUser = false)
            return
        }
        turns.invalidate(turn)
        endTurn(turn)
        earlyJobs.cancelTurn(turn)
        translateCleanup?.takeIf { it.first == turn }?.let { it.second.cancel(); translateCleanup = null }
    }

    /** 宿主可以只回傳一小段。兩端必須能對上換行或文件邊界，不能把缺少的半段當成空字串。 */
    private fun editTarget(scope: EditScope, position: Int? = null): EditTarget? = runCatching {
        val ic = currentInputConnection ?: return null
        val extracted = ic.getExtractedText(android.view.inputmethod.ExtractedTextRequest(), 0) ?: return null
        val text = extracted.text?.toString() ?: return null
        val cursor = extracted.selectionStart
        val offset = extracted.startOffset
        if (cursor !in 0..text.length || cursor != extracted.selectionEnd || offset !in 0..(Int.MAX_VALUE - cursor) ||
            (position != null && offset + cursor != position)) return null
        val before = ic.getTextBeforeCursor(cursorWindow, 0)?.toString() ?: return null
        val after = ic.getTextAfterCursor(cursorWindow, 0)?.toString() ?: return null
        val full = offset == 0 && (extracted.partialStartOffset < 0 ||
            (extracted.partialStartOffset == 0 && (extracted.partialEndOffset <= 0 || extracted.partialEndOffset == text.length)))
        val range = if (scope == EditScope.ALL) {
            if (!full || cursor != before.length || !VoiceModes.canUseAll(before, after, text.length)) return null
            VoiceModes.allRange(before, after)
        } else VoiceModes.paragraphAt(before, after)
        if (range.length <= 0) return null
        val back = before.length - range.start
        val forward = range.end - before.length
        val from = cursor - back
        if (from < 0 || forward > text.length - cursor) return null
        val until = cursor + forward
        if (scope == EditScope.PARAGRAPH) {
            if ((from == 0 && offset != 0) || (from > 0 && !VoiceModes.isParagraphBreak(text[from - 1]))) return null
            if ((until == text.length && !full) || (until < text.length && !VoiceModes.isParagraphBreak(text[until]))) return null
        }
        val original = range.slice(before, after)
        if (!text.regionMatches(from, original, 0, original.length)) return null
        EditTarget(back, forward, original)
    }.getOrNull()

    /**
     * 所有失敗路徑（取消錄音、辨識錯誤、網路失敗、沒有 key）共用的收尾。
     *
     * 漏掉任何一項都會留下「看起來還在錄音／還在問問題」的假狀態：
     *  - 模式切換列沒回來 → 卡片收起後按不到模式
     *  - [voiceMode] 沒回聽寫 → 使用者還停在「幫我寫」，下一句講話被當成「要寫什麼」
     */
    private fun resetVoiceModeState() {
        keyboard?.hideScopePicker()
        keyboard?.showModeRow(true)
        if (voiceMode != VoiceMode.DICTATE) {
            voiceMode = VoiceMode.DICTATE
            keyboard?.setVoiceMode(VoiceMode.DICTATE)
        }
        mode = KeyboardMode.Dictate
        keyboard?.setEditMode(false)
    }

    /**
     * 第 [turn] 次語音的交付收尾要把模式歸零時用這個：之後已經有新的一次開始了就不動——
     * 那是新的一次的模式（它自己的交付或 ✕ 會收），上一次晚到的失敗不能把它改回聽寫。
     */
    private fun resetVoiceModeStateFor(turn: Int) {
        if (turns.isLatest(turn)) resetVoiceModeState()
    }

    /**
     * 第 [turn] 次語音開始時定下來的走向（[TurnSnapshot]）。交付一律照它走，不讀「現在」的 mode／voiceMode／
     * translateTarget——那些會被下一次的開始、下一次的 ✕、中途切換模式改掉。
     * 太舊沒記到時（不會發生）才退回現在的狀態。
     */
    private fun snapshotOf(turn: Int): TurnSnapshot =
        turns.snapshot(turn) ?: TurnSnapshot(mode, voiceMode, context = activeCleanupContext)

    /**
     * 選取狀態一變，提示與光球顏色跟著變（同 iOS `refreshContext`）。
     * 有選取＝「說出要怎麼改」（光球薰衣草）；其餘＝一般聽寫。
     */
    private fun refreshContext() {
        if (listening || blockSensitiveVoice()) return
        val current = updateMode()
        // 走字串資源（簡中介面才翻得到）；文字與 KeyboardMode.idleHint／iOS KeyboardMode.idleHint 相同。
        val hint = when (current) {
            KeyboardMode.Dictate -> when (voiceMode) {
                VoiceMode.HELP_WRITE -> getString(R.string.hint_help_write_idle)
                VoiceMode.ASK_ANYTHING -> getString(R.string.hint_ask_idle)
                // 改寫沒有選取文字又還沒選範圍 → 先請他選範圍，不要直接開始錄
                VoiceMode.SPEAK_TO_EDIT ->
                    if (selectedText()?.trim().isNullOrEmpty()) getString(R.string.hint_scope_pick)
                    else getString(R.string.hint_edit_idle)
                VoiceMode.DICTATE -> getString(R.string.hint_idle)
            }
            is KeyboardMode.Edit -> getString(R.string.hint_edit_idle)
            is KeyboardMode.Translate -> getString(R.string.hint_translate_idle, getString(current.target.labelRes))
        }
        // 剛貼出文字時的短暫提示（雲端退回裝置端結果）：一般聽寫的待機提示先不要蓋掉它。
        val ongoing = activeNotice()
        keyboard?.setHint(ongoing ?: hint, error = ongoing != null && noticeError,
            offerSettings = ongoing != null && noticeSettings)
    }

    /**
     * 顯示一則短暫提示：[millis]（預設 [NOTICE_MILLIS]）內 [refreshContext] 不會把它換回待機提示。
     * [revert]：時間到自己換回待機提示（「不用按住」只顯示 3 秒）；其他提示照舊留到下一次更新。
     */
    private fun showNotice(text: String, millis: Long = NOTICE_MILLIS, revert: Boolean = false,
                           error: Boolean = false, settings: Boolean = false) {
        notice = text
        noticeError = error
        noticeSettings = settings
        noticeUntil = android.os.SystemClock.uptimeMillis() + millis
        keyboard?.setHint(text, error, offerSettings = settings)
        if (revert) mainHandler.postDelayed({
            if (notice == text && activeNotice() == null && !listening) { notice = null; refreshContext() }
        }, millis)
    }

    private fun activeNotice(): String? =
        notice?.takeIf { android.os.SystemClock.uptimeMillis() < noticeUntil }

    /**
     * 只更新模式與光球顏色，不動提示。
     * 剛顯示錯誤訊息時用這個收尾——錯誤要留在畫面上，不能被一般提示蓋掉。
     */
    private fun updateMode(): KeyboardMode {
        val current = KeyboardMode.decide(selectedText(), translateTarget, voiceMode)
        mode = current
        keyboard?.setEditMode(current.isEdit)
        return current
    }

    private fun missingKeyHint(requested: KeyboardMode, voice: VoiceMode): String? = when {
        requested is KeyboardMode.Translate -> Translation.missingKeyHint(this)
        // 幫我寫、改寫、問問題沒有雲端就做不了：備援開著、但一家都不能用也算缺，不要錄完才說。
        requested is KeyboardMode.Edit || voice != VoiceMode.DICTATE ->
            if (SmartCleanup.completionRoute(this) == null) SmartCleanup.noRouteHint(this) else null
        (CloudASR.enabled(this) && cloudAsrAvailable()) ||
            // 一把金鑰都沒有就沒有東西會送出去：照常聽寫，只是不整理。存了別家的金鑰才停下來提醒。
            (SmartCleanup.enabled(this) && !SmartCleanup.usesOnDevice(this) && SmartCleanup.anyKeySaved(this)) ->
            SmartCleanup.missingKeyHint(this)
        else -> null
    }

    /** 開麥克風之前先確認這次要用的雲端服務。講完之後只有什麼都沒辨識到才用（帶[turn]）：有字就一定要留下。 */
    private fun stopForMissingKey(requested: KeyboardMode, voice: VoiceMode, turn: Int? = null): Boolean {
        val hint = missingKeyHint(requested, voice) ?: return false
        if (turn != null) endTurn(turn)
        if (turn == null || turns.isLatest(turn)) {
            translateTarget = null
            notice = null
            resetVoiceModeState()
            keyboard?.showTranscript("")
            dropInsertUndo()
            keyboard?.setHint(hint, error = true, offerSettings = true,
                offerPhone = requested == KeyboardMode.Dictate && voice == VoiceMode.DICTATE && !turns.cancellable)
        }
        return true
    }

    private fun startListening() = startListening(null)

    /** 範圍由選單直接傳給這一次錄音。啟動失敗或沒有辨識結果時，下次點光球仍須重新選。 */
    private fun startListening(scope: EditScope?, phoneOnly: Boolean = false) {
        if (blockSensitiveVoice() || listening) return
        // 第二次開始得比系統的最後回呼快，先收起已聽到的第一段，不能覆寫 session。
        val previous = session
        if (previous?.stopRequested == true) {
            val first = previous.finish(previous.segmentText(""))
            runCatching { recognizer?.cancel() }
            finishSession(first)
        }
        if (!canReadContext() && (voiceMode != VoiceMode.DICTATE || translateTarget != null)) {
            resetVoiceModeState()
            keyboard?.setHint(getString(R.string.hint_private_field), error = true)
            return
        }
        val consent = CloudConsent.capture()
        val requested = KeyboardMode.decide(selectedText(), translateTarget, voiceMode)
        if (phoneOnly) {
            if (requested != KeyboardMode.Dictate || scope != null || voiceMode != VoiceMode.DICTATE) return
        } else if (stopForMissingKey(requested, voiceMode)) return
        // 改寫模式、沒有選取文字、又還沒選範圍：先請他選「這一段／全部文字」，不要盲錄。
        // 範圍選擇已經在畫面上時，光球是「取消」——不然模式切換列被蓋住就回不去了。
        if (voiceMode == VoiceMode.SPEAK_TO_EDIT &&
            selectedText()?.trim().isNullOrEmpty() && scope == null) {
            if (keyboard?.isScopePickerVisible() == true) {
                // 取消錄音：光球在範圍選擇畫面上是「取消」。狀態要全部歸零，
                resetVoiceModeState()
                refreshContext()
                return
            }
            keyboard?.showScopePicker(allTextAvailable())
            keyboard?.setHint(getString(R.string.hint_scope_pick), error = false)
            return
        }
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            keyboard?.setHint(getString(R.string.hint_need_mic), error = true)
            // 鍵盤不能直接跳權限視窗：打開主 app 讓使用者授權。
            startActivity(Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            return
        }
        cancelPendingCleanups()
        commitComposition()
        notice = null
        // 選取／翻譯目標在按下光球的瞬間就定下來（開始錄音前 commitComposition 會動游標，重新判斷一次）。
        // 帶上 voiceMode：使用者選了「幫我寫／問問題／改寫」時，有選取也不走「說出要怎麼改」。
        val target = readTarget(voiceMode, scope, phoneOnly)
        if (target == null || !consent.valid) {
            // 讀不到段落，仍在等使用者重新選範圍。不能把下一句改寫指示當聽寫。
            if (scope == null || voiceMode != VoiceMode.SPEAK_TO_EDIT || !canReadContext()) resetVoiceModeState()
            keyboard?.setHint(getString(R.string.hint_position_unknown), error = true)
            return
        }
        mode = KeyboardMode.decide(target.selection, translateTarget, voiceMode)
        if (phoneOnly && (target.start != target.end || mode != KeyboardMode.Dictate)) return
        if (!phoneOnly && mode != requested && stopForMissingKey(mode, voiceMode)) return
        keyboard?.setEditMode(mode.isEdit)
        activeIntent = null
        dropInsertUndo()   // 再講一段：上一段的一鍵復原作廢（只留一次）
        listening = true
        lastPartial = ""
        listeningStartedAt = System.currentTimeMillis()
        dictationSeconds = 0
        session = ContinuousDictation()
        restartRetries = 0
        busyErrors = 0
        val editor = currentInputEditorInfo
        val dictLang = dictation()
        val variant = DictationLanguage.currentVariant(this, dictLang)
        activeCleanupContext = if (!phoneOnly && editor != null) {
            val packageName = editor.packageName.orEmpty()
            val appName = runCatching {
                packageManager.getApplicationLabel(packageManager.getApplicationInfo(packageName, 0)).toString()
            }.getOrDefault("")
            val hint = editor.hintText
            val allowed = SmartCleanup.includeAppContext(this) && FieldShape.allowsContext(editor.inputType, hint)
            val before = target.before
            val after = target.after
            val appProfile = if (allowed) SmartCleanup.rememberApp(this, packageName, appName) else null
            SmartCleanup.assembleContext(
                enabled = allowed,
                inputType = editor.inputType,
                packageName = packageName,
                appName = appName,
                beforeCursor = before,
                afterCursor = after,
                hintText = hint,
                styleHint = FieldToneHint.prompt(editor),
                appStyleHint = appProfile?.styleHint,
                variant = variant
            )
        } else SmartCleanup.CleanupContext(variant = variant)
        // 新的一次：這一次的走向（模式、範圍、整理上下文）現在就記下來，結果晚到時照它走（mobile-keyboard-1）。
        val hadService = !phoneOnly && (SmartCleanup.enabled(this) || CloudASR.enabled(this)) &&
            SmartCleanup.Provider.entries.any { SecretStore.hasKey(this, it.secretField) }
        val turn = turns.start(TurnSnapshot(mode, voiceMode, scope, activeCleanupContext, consent, target,
            phoneOnly = phoneOnly, hadService = hadService))
        if (!consent.valid) { discardTurn(turn); return }
        if (!phoneOnly && translateTarget == null) SmartCleanup.warmUp(this) { turns.isLive(turn) && turns.snapshot(turn) != null }
        if (phoneOnly) dropCloudRecording() else startCloudRecording()
        keyboard?.setListening(true)
        keyboard?.setCancelVisible(true)

        val intent = if (phoneOnly) SpeechRequest.build(dictation().code, quietMode = QuietMode.isEnabled(this)) else recognizeIntent()
        if (attachDebugAudio(intent)) dropCloudRecording()   // 測試音檔取代麥克風：沒有雲端錄音可送
        else attachMicPipe(intent)
        if (!phoneOnly && translateTarget == null && cloudAsrAvailable() && SmartCleanup.cloudRecognitionPreferred(this)) {
            // Explicitly permit network recognition. The selected Android speech service still controls its route.
            intent.putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, false)
            beginCloud(intent)
            return
        }
        // 裝置端有中文語音包就用裝置端（音訊不離開手機）；沒有就請系統在背景下載，這次先走雲端並講明。
        // Pixel 7／Android 17 實測：裝置端引擎存在但 zh-TW 語言包沒下載 → 一開錄就 error 13（LANGUAGE_UNAVAILABLE）。
        // 這條路徑認的是「有沒有裝繁中包」（[isTraditionalChinese]），所以只在聽繁中時走；
        // 換成别的語言照系統辨識器送選好的 EXTRA_LANGUAGE，別讓它把語言改回繁中。
        if (dictation() == DictationLanguage.TRADITIONAL_CHINESE && Build.VERSION.SDK_INT >= 33 && SpeechRecognizer.isOnDeviceRecognitionAvailable(this)) {
            val onDevice = onDeviceRecognizer ?: SpeechRecognizer.createOnDeviceSpeechRecognizer(this).also { onDeviceRecognizer = it }
            // 查詢與下載語言包時還沒顯示去向，不可把麥克風管線、音檔或字典提示詞一併送去。
            val languageQuery = SpeechRequest.build(dictLang.code)
            onDevice.checkRecognitionSupport(languageQuery, mainExecutor, object : RecognitionSupportCallback {
                override fun onSupportResult(support: RecognitionSupport) {
                    Log.i(TAG, "on-device installed=${support.installedOnDeviceLanguages} pending=${support.pendingOnDeviceLanguages} supported=${support.supportedOnDeviceLanguages} online=${support.onlineLanguages.size}")
                    if (!listening || !turns.accepts(turn) || sensitiveEditor()) return
                    val installed = support.installedOnDeviceLanguages.firstOrNull(::isTraditionalChinese)
                    if (installed != null) {
                        // 要用引擎回報的語言代碼：已裝的包叫 cmn-Hant-TW，送 zh-TW 會找不到包（error 13，Pixel 7 實測）。
                        intent.putExtra(RecognizerIntent.EXTRA_LANGUAGE, installed)
                        begin(onDevice, intent, onDevice = true)
                    } else {
                        if (support.supportedOnDeviceLanguages.any(::isTraditionalChinese) && support.pendingOnDeviceLanguages.none(::isTraditionalChinese)) {
                            onDevice.triggerModelDownload(languageQuery)
                        }
                        beginCloud(intent)
                    }
                }
                override fun onError(error: Int) {
                    if (!turns.accepts(turn) || sensitiveEditor()) return
                    Log.w(TAG, "checkRecognitionSupport error $error")
                    // 裝置端語音服務重啟過：這個辨識器作廢，下次重建；這次先走雲端。
                    if (error == ERROR_RECOGNIZER_DISCONNECTED) dropDeadRecognizer(onDevice)
                    if (listening) beginCloud(intent)
                }
            })
        } else {
            beginCloud(intent)
        }
    }

    /**
     * 輸入框沒標成多行（搜尋列、單行聊天框）→ 分段換行接回一行：換行在單行框裡可能直接觸發送出。
     * 同 iOS ToneHint.allowsLineBreaks。
     */
    private fun fitField(text: String, tone: FieldToneHint.Kind = FieldToneHint.infer(currentInputEditorInfo),
                         inputType: Int? = currentInputEditorInfo?.inputType, mood: Boolean = true): String {
        // 句尾語氣（2026-10-02 使用者：不要每句都句號）：SpeechPunctuation／智慧整理之後才做，它們都可能補回句號。
        // 翻譯輸出不做（日文也用「。」、也有「誰」這類字）。
        val toned = FieldToneHint.apply(if (mood) com.utuvo.type.core.SentenceMood.apply(text) else text, tone)
        val type = inputType ?: return toned
        return if (FieldShape.allowsLineBreaks(type)) toned else com.utuvo.type.core.OutputShape.singleLine(toned)
    }

    private fun recognizeIntent() =
        SpeechRequest.build(dictation().code, VocabularyPacks.biasing(this, activeCleanupContext), quietMode = QuietMode.isEnabled(this))

    /**
     * 只在開發版：裝置測試把一段 16 kHz 單聲道 PCM 的路徑寫進偏好 `debugAudioFile`，鍵盤就「聽」這個檔、不開麥克風。
     * 同一個檔案描述子跨段重用（辨識器每段結束後重開，會從檔案目前的位置接著讀），用來在真機上驗「停頓不會斷」。
     */
    private var debugAudio: android.os.ParcelFileDescriptor? = null

    private fun attachDebugAudio(intent: Intent): Boolean {
        runCatching { debugAudio?.close() }
        debugAudio = null
        if (applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE == 0) return false
        val path = prefs.getString("debugAudioFile", null) ?: return false
        val file = java.io.File(path)
        if (!file.isFile) return false
        val pfd = android.os.ParcelFileDescriptor.open(file, android.os.ParcelFileDescriptor.MODE_READ_ONLY)
        debugAudio = pfd
        intent.putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE, pfd.dup())
        intent.putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_ENCODING, android.media.AudioFormat.ENCODING_PCM_16BIT)
        intent.putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_CHANNEL_COUNT, 1)
        intent.putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_SAMPLING_RATE, 16000)
        return true
    }

    private fun isTraditionalChinese(tag: String) =
        tag.equals("zh-TW", true) || tag.startsWith("cmn-Hant", true) || tag.startsWith("zh-Hant", true)

    /** 雲端 ASR 目前只做繁中（[CLOUD_LANGUAGE]）；換了聽寫語言就不是同一件事，不要走這條路。 */
    private fun cloudAsrAvailable() = dictation() == DictationLanguage.TRADITIONAL_CHINESE

    private fun beginCloud(intent: Intent) {
        if (!SpeechRecognizer.isRecognitionAvailable(this)) {
            listening = false
            resetVoiceModeState()   // 沒有辨識器＝這次不會有結果，語音模式要回到聽寫
            dropCloudRecording()   // 沒有系統辨識器就不會有雲端重辨識的機會，麥克風別留著
            keyboard?.setListening(false)
            endTurn(turns.current)
            keyboard?.setHint(getString(R.string.hint_no_recognizer), error = true)
            return
        }
        val cloud = cloudRecognizer ?: SpeechRecognizer.createSpeechRecognizer(this).also { cloudRecognizer = it }
        begin(cloud, intent, onDevice = false)
    }

    /** 連著已經不在的語音服務的辨識器丟掉（見 [ERROR_RECOGNIZER_DISCONNECTED]）；下次用到時重建。 */
    private fun dropDeadRecognizer(dead: SpeechRecognizer?) {
        dead ?: return
        runCatching { dead.destroy() }
        if (dead === onDeviceRecognizer) onDeviceRecognizer = null
        if (dead === cloudRecognizer) cloudRecognizer = null
        if (dead === recognizer) recognizer = null
    }

    /** 丟掉斷線的辨識器、換一個同種類的新的接手這次聽寫（同一個 intent、同一條麥克風 pipe）。 */
    private fun replaceDeadRecognizer(dead: SpeechRecognizer): SpeechRecognizer? {
        val onDevice = dead === onDeviceRecognizer
        dropDeadRecognizer(dead)
        val fresh = runCatching {
            if (onDevice && Build.VERSION.SDK_INT >= 33) SpeechRecognizer.createOnDeviceSpeechRecognizer(this).also { onDeviceRecognizer = it }
            else SpeechRecognizer.createSpeechRecognizer(this).also { cloudRecognizer = it }
        }.getOrNull()
        recognizer = fresh
        return fresh
    }

    private fun begin(r: SpeechRecognizer, intent: Intent, onDevice: Boolean) {
        val turn = turns.current
        if (!listening || sensitiveEditor()) return
        // 看這次真的錄了要送誰的那一份（[startCloudRecording] 已經跑過），不看設定：錄不起來就不會送。
        val sendingTo = cloudProvider
        val route = RecordingRoute.of(onDevice, sendingTo, cloudBackups.map { it.first })
        when (val current = mode) {
            is KeyboardMode.Edit ->
                keyboard?.setHint(recordingHint.dictating(route, cloudBlockedReason(), getString(R.string.hint_editing_engine, engineLabel())), error = false)
            is KeyboardMode.Translate -> {
                val target = current.target
                val name = getString(target.labelRes)
                keyboard?.setHint(recordingHint.with(getString(R.string.hint_listening_translate, name), route), error = false)
                Translation.isReady(this@UTUVOImeService, target.code) { ready ->
                    // 沒有任何雲端路徑（A3：completionRoute）時翻譯只能等裝置端模型，才提示下載中。
                    if (!ready && listening && turns.accepts(turn) && translateTarget == target && SmartCleanup.completionRoute(this@UTUVOImeService) == null)
                        keyboard?.setHint(recordingHint.with(getString(R.string.hint_translate_download, name), route), error = false)
                }
            }
            KeyboardMode.Dictate -> {
                val phoneOnly = turns.snapshot(turn)?.phoneOnly == true
                val blocked = if (phoneOnly) null else cloudBlockedReason()
                val hint = if (blocked != null && CloudASR.blocked(this) == CloudASR.Blocked.CANNOT_HEAR)
                    getString(if (onDevice) R.string.hint_asr_unsupported_device else R.string.hint_asr_unsupported_system,
                        CloudASR.chosenServiceName(this))
                else recordingHint.dictating(route, blocked, rewriting = null)
                keyboard?.setHint(hint, error = false)
            }
        }
        // 先顯示此次錄音的實際去向。沒有有效工作，不能開系統辨識或允許錄音送出。
        if (!turnAllowed(turn)) return
        recognizer = r
        activeIntent = intent
        r.setRecognitionListener(gatedListener(turn))
        val view = keyboard ?: return discardTurn(turn)
        // 畫面更新前，系統辨識器也不能拿到錄音或提示詞。只交給當次要啟動的辨識器。
        view.postOnAnimation {
            view.post {
                if (!listening || !turns.accepts(turn) || activeIntent !== intent) return@post
                if (!view.recordingControlsVisible() || keyboard !== view || !turnAllowed(turn)) {
                    discardTurn(turn)
                    return@post
                }
                val snapshot = turns.snapshot(turn) ?: return@post
                snapshot.audioAnnounced = true
                r.startListening(intent)
            }
        }
    }

    /** 系統預設的語音服務是誰（使用者可以在系統設定裡換掉 Google）。 */
    private fun systemSpeechName(): String {
        val chosen = runCatching { android.provider.Settings.Secure.getString(contentResolver, "voice_recognition_service") }.getOrNull()
            ?.let(android.content.ComponentName::unflattenFromString)?.packageName
        return when {
            chosen == null -> getString(R.string.hint_system_speech)
            chosen.startsWith("com.google.") -> "Google"
            else -> runCatching { packageManager.getApplicationLabel(packageManager.getApplicationInfo(chosen, 0)).toString() }.getOrDefault(getString(R.string.hint_system_speech))
        }
    }

    private val recordingHint = RecordingHint({ id, args -> getString(id, *args) }, ::systemSpeechName)

    /** 目前改寫／翻譯的引擎標示（iPhone badge：裝置端／雲端（你的 key）／不可用）。 */
    private fun engineLabel(): String {
        val route = SmartCleanup.completionRoute(this)
        val engine = Assistant.engine(route != null)
        val res = route?.first?.id?.let { AssistantErrors.providerNameRes(it) }
        val badge = getString(when (engine) {
            Assistant.Engine.CLOUD -> R.string.assistant_badge_cloud
            Assistant.Engine.UNAVAILABLE -> R.string.assistant_badge_none
        })
        return if (res == null) badge else "$badge・${getString(res)}"
    }

    private fun stopListening() {
        if (activeIntent == null || turns.snapshot(turns.current)?.audioAnnounced != true) {
            cancelVoiceTurn()
            return
        }
        val s = session
        s?.requestStop()
        stopMark = StopMark(turns.current, System.nanoTime(), early = false)
        turns.stopped()   // 錄音結束、等結果：✕ 還在，整理中也能取消
        if (restartPending) {
            // 正在兩段之間（辨識器剛結束、還沒重新開始）：沒有下一段會回來了，直接收尾。
            mainHandler.removeCallbacks(restartRunnable)
            restartPending = false
            finishSession(s?.finish().orEmpty())
            return
        }
        recognizer?.stopListening()
        finishCloudRecording()
        // capture-latency-1：音訊已經齊了，雲端最後一段現在就送，不等系統辨識器交回最終結果。
        stopMark?.early = startEarlyCloudFinish()
        listening = false
        keyboard?.setListening(false)
        keyboard?.setHint(getString(R.string.hint_finishing), error = false)
        // 就在使用者按停的這一刻把秒數算好：之後的雲端重辨識／翻譯延遲不再影響記錄。
        freezeSessionSeconds()
    }

    /** 這一次語音有結果了（貼出、出錯、沒聽到）：✕ 收起來。舊的那一次結束不影響現在這一次。 */
    private fun endTurn(turn: Int) {
        turns.finish(turn)
        turns.release(turn)
        heldInsertions.remove(turn)
        originals.remove(turn)
        inFlightWords.remove(turn)
        translating.remove(turn)
        if (!turns.cancellable) keyboard?.setCancelVisible(false)
        if (heldInsertions.isNotEmpty()) mainHandler.post { deliverWaiting() }
        if (waitingCards.isNotEmpty()) mainHandler.post { showWaitingCard() }
    }

    /** 僅領取一次結果。地址與原文仍留在這次回呼中，提交前不從當下游標另找一段。 */
    private fun finishForDelivery(turn: Int): TurnSnapshot? {
        if (!turnAllowed(turn)) return null
        val route = turns.snapshot(turn) ?: return null
        endTurn(turn)
        if (mayTell(turn)) keyboard?.showTranscript("")
        return route
    }

    /**
     * 每一次語音給辨識器一個自己的門口（mobile-keyboard-1）：按了 ✕ 的那一次，
     * 系統之後補送的 onResults（會把字貼出去）與 onError(ERROR_CLIENT)（會顯示「辨識出錯」）都擋在這裡。
     * 已經有新的一次開始了，舊辨識器晚到的回呼也擋（[VoiceTurns.accepts]）：[listener] 讀寫的 session／錄音
     * 是現在這一次的，舊的結果併進去或報錯收尾會把新的一次拆掉。其餘照舊交給 [listener]，行為跟以前一樣。
     */
    private fun gatedListener(turn: Int): RecognitionListener = object : RecognitionListener {
        private val owner = session
        private val engine = recognizer
        private fun active(): Boolean {
            if (owner == null || session !== owner || engine !== recognizer || !turns.isLatest(turn) || sensitiveEditor())
                return false
            if (turns.accepts(turn)) return true
            return turns.ownsOriginal(turn) && originals[turn]?.afterChange?.valid == true
        }

        override fun onPartialResults(partialResults: Bundle?) {
            if (active()) listener.onPartialResults(partialResults)
        }
        override fun onResults(results: Bundle?) {
            if (active()) listener.onResults(results) else Log.i(TAG, "results after cancel or from an earlier turn ignored")
        }
        override fun onError(error: Int) {
            if (active()) listener.onError(error) else Log.i(TAG, "recognition error $error after cancel or from an earlier turn ignored")
        }
        override fun onRmsChanged(rmsdB: Float) {
            if (active()) listener.onRmsChanged(rmsdB)
        }
        override fun onReadyForSpeech(params: Bundle?) {}
        override fun onBeginningOfSpeech() {}
        override fun onBufferReceived(buffer: ByteArray?) {}
        override fun onEndOfSpeech() {}
        override fun onEvent(eventType: Int, params: Bundle?) {}
    }

    /**
     * ✕：這一次不要了（mobile-keyboard-1，同 Mac 的 Esc）。錄音中、等結果、整理／翻譯／改寫中都能按。
     *
     * 什麼都不貼、不記歷史、不記秒數（不呼叫 noteDictation）。只作廢**這一次**（[turns]）：
     * 不動 inputGeneration，上一段還在背景跑的智慧整理照常換字。
     *
     * 上一次還在等雲端時（第 1 次按停 → 雲端還在跑 → 又按光球開始第 2 次 → 按 ✕）：只收第 2 次自己的。
     * 第 1 次的雲端那一份不中斷（[TurnCloudJobs.cancelTurn]），它交付時照它開始時的走向（[snapshotOf]），
     * 這裡把模式歸零回聽寫也不會讓它的「幫我寫」指示被當成聽寫貼出去；秒數也是它自己的（[VoiceTurns.seconds]）。
     */
    private fun cancelVoiceTurn() = cancelVoiceTurn(byUser = true)

    private fun cancelVoiceTurn(byUser: Boolean) {
        val cancelled = turns.cancel()
        if (cancelled == null) { keyboard?.setCancelVisible(false); return }
        cloudDetached.remove(cancelled)
        endTurn(cancelled)
        earlyJobs.cancelTurn(cancelled)
        translateCleanup?.let { (turn, request) -> if (turn == cancelled) { request.cancel(); translateCleanup = null } }
        stopCapture()
        refreshContext()
        // 按 ✕ 要先回應取消。若是游標移動，直接顯示同欄的口述預覽。
        if (byUser || waitingCards.none { it.field === fields.here }) {
            showNotice(getString(R.string.hint_voice_cancelled))
        } else {
            notice = null
        }
        showWaitingCard()
    }

    private fun stopCapture() {
        mainHandler.removeCallbacks(restartRunnable)
        restartPending = false
        session?.requestStop()
        session = null
        runCatching { recognizer?.cancel() }   // 之後補送的回呼由 gatedListener 擋掉
        runCatching { debugAudio?.close() }
        debugAudio = null
        activeIntent = null
        dropCloudRecording()
        listening = false
        lastPartial = ""
        listeningStartedAt = 0L
        dictationSeconds = 0
        translateTarget = null
        resetVoiceModeState()
        keyboard?.setListening(false)
        keyboard?.showTranscript("")
        keyboard?.setCancelVisible(false)
    }

    // ── 雲端語音辨識（選配；失敗一律退回系統 SpeechRecognizer 的結果）──

    /** 開關＋key＋語言都對才錄音；翻譯模式不錄（那裡要的是翻好的文字，不是逐字稿）。錄不起來就當沒這回事。 */
    private fun startCloudRecording() {
        stopLiveCloud()
        liveCloudLastChunk = null
        cloudSamples = null
        cloudKey = null
        cloudProvider = null
        cloudBackups = emptyList()
        cloudStoppedAtNanos = 0L
        if (translateTarget != null || sensitiveEditor()) return
        if (!cloudAsrAvailable()) return
        val language = CLOUD_LANGUAGE
        if (!CloudASR.isReady(this, language)) return
        val (provider, routeKey) = CloudASR.route(this) ?: return
        // 錄音上限（capture-latency-3）：錄音執行緒只 post 回主執行緒，這裡再確認還是同一次錄音。
        val generation = ++cloudRecordingGeneration
        val turn = turns.current
        cloudRecorder.onEnergy = { energy ->
            mainHandler.post {
                if (generation == cloudRecordingGeneration && turns.accepts(turn) && listening && cloudRecorder.isActive) {
                    keyboard?.setCloudLevel(energy)
                }
            }
        }
        cloudRecorder.onLimitWarning = {
            mainHandler.post { if (generation == cloudRecordingGeneration) onCloudRecordingLimitWarning() }
        }
        cloudRecorder.onLimitReached = {
            mainHandler.post { if (generation == cloudRecordingGeneration) onCloudRecordingLimit() }
        }
        cloudRecorder.onInterrupted = {
            mainHandler.post {
                if (generation != cloudRecordingGeneration || !turns.accepts(turn) || !listening) return@post
                val active = session ?: return@post
                if (!cloudRecorder.hasSamplesToClaim && micPipeQueue == null) {
                    // 第二份錄音尚未啟動就失敗，系統辨識器仍能自行收音。
                    dropCloudRecording()
                    return@post
                }
                // 系統辨識器可能不再回呼。以已辨識的文字和中斷前的聲音收尾一次。
                active.requestStop()
                val partial = active.finish(active.segmentText(""))
                finishSession(partial)
                runCatching { recognizer?.cancel() }
            }
        }
        if (!cloudRecorder.start(QuietMode.isEnabled(this))) { Log.i(TAG, "cloud ASR recording unavailable, staying on system recognizer"); return }
        cloudKey = routeKey
        cloudProvider = provider
        // Q3 邊錄邊傳：錄音中偵測到停頓就先送那一段；講完只等最後一段。
        cloudBackups = CloudASR.configuredBackups(this, provider)
        val live = LiveCloudASR(provider, routeKey, language, VocabularyPacks.cloudHints(this, context = activeCleanupContext),
            backups = cloudBackups, allowed = audioGate(turn, provider, routeKey, cloudBackups))
        liveCloud = live
        cloudRecorder.setChunkSink { chunk -> live.submit(chunk) }
    }

    /** 每一段錄音送出前那一刻都問（在背景執行緒上）：這一次沒被取消，而且照現在的設定可以送那一家。 */
    private fun audioGate(turn: Int, primary: SmartCleanup.Provider, key: String,
                          backups: List<Pair<SmartCleanup.Provider, String>>): (SmartCleanup.Provider) -> Boolean {
        val app = applicationContext
        val route = primary to key
        return { target ->
            turns.snapshot(turn)?.audioAnnounced == true && checkedOnMain { keyboard?.recordingControlsVisible() == true } &&
                turnAllowed(turn) && CloudASR.permits(app, target) && CloudASR.route(app) == route &&
                (target == primary || backups.any { it.first == target && SmartCleanup.key(app, target) == it.second }) &&
                turns.isLive(turn)
        }
    }

    /** 收掉背景分段工作（定稿、取消、換輸入框都會走到）；按停時先開跑、還沒人等的那一份一起取消。 */
    private fun stopLiveCloud() {
        cloudRecorder.setChunkSink(null)
        liveCloud?.abandon()
        liveCloud = null
        earlyJobs.dropPending()
    }

    /** 雲端回來的文字一律過這一關（簡轉繁＋去頭尾雜訊）；按停時開跑與 onResults 之後跑共用。 */
    private fun cloudGuard() = CloudASR.Guard { value, language, _ ->
        // 雲端回來的中文可能是簡體；繁中要轉回來（與 iOS TranscriptGuard.clean 同一個理由）。
        val converted = if (language.startsWith("zh-TW") || language.startsWith("zh-Hant")
            || language.startsWith("zh-HK")) toTraditional(value) else value
        CloudASR.trimGuard(converted, language, 0.0)
    }

    /**
     * capture-latency-1：按停的這一刻就把雲端最後一段丟上背景（音訊已經齊了），用按停時間起算的總時限
     * （跟以前「手上有系統文字」時同一個）。系統辨識器的最終結果晚到也不再跟雲端相加。
     * 翻譯不錄雲端、上一次雲端還在跑、沒有錄音：照舊等 onResults 再決定。
     */
    private fun startEarlyCloudFinish(): Boolean {
        val turn = turns.current
        if (earlyJobs.hasPending || cloudAsrRunning || snapshotOf(turn).translateTarget != null) return false
        val samples = cloudSamples?.takeIf { it.isNotEmpty() } ?: return false
        val key = cloudKey?.takeIf { it.isNotEmpty() } ?: return false
        val provider = cloudProvider ?: return false
        val live = liveCloud
        val liveLast = liveCloudLastChunk
        liveCloud = null              // 分段工作交給這一份，之後由它收尾或取消
        liveCloudLastChunk = null
        val stoppedAt = cloudStoppedAtNanos.takeIf { it != 0L } ?: System.nanoTime()
        val hotwords = if (live == null) VocabularyPacks.cloudHints(this, context = snapshotOf(turn).context)
                       else emptyList()
        val outcomes = CloudASR.OutcomeTap(CloudASR.defaultLog(applicationContext))
        val guard = cloudGuard()
        val backups = cloudBackups
        val finish = EarlyCloudFinish(earlyExecutor) {
            if (live != null) live.finish(last = liveLast, whole = samples, log = outcomes, guard = guard, stoppedAtNanos = stoppedAt)
            else CloudASR.transcribe(samples, CLOUD_LANGUAGE, hotwords, provider, key, log = outcomes, guard = guard,
                maxBudgetMs = CloudASR.remainingBudgetMs(stoppedAt, samples.size / 16_000.0),
                fallbackProviders = backups, allowed = audioGate(turn, provider, key, backups))
        }
        earlyJobs.begin(turn, EarlyCloud(finish, outcomes, live))
        return true
    }

    /**
     * 停聽時取回整段錄音（只取一次；錄滿上限自己停了也照樣取）。
     *
     * 可以重複呼叫：已經取過就不再動 [cloudSamples]——以前第二次呼叫會把取好的樣本清成 null。
     * 沒有樣本（沒錄、錄音失敗）時把背景分段一起收掉，不然它的執行緒一直留著。
     */
    private fun finishCloudRecording() {
        if (!cloudRecorder.hasSamplesToClaim) {
            closeMicPipe()
            if (cloudSamples?.isNotEmpty() != true) { stopLiveCloud(); liveCloudLastChunk = null }
            return
        }
        cloudSamples = cloudRecorder.stop()
        cloudStoppedAtNanos = System.nanoTime()
        closeMicPipe()
        // 除錯版：記下這次錄音的音量（10-20 Pixel 雲端錄到全 0 的問題）。正式版不記。
        if (applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE != 0) {
            cloudSamples?.let { s ->
                val peak = s.maxOfOrNull { kotlin.math.abs(it) } ?: 0f
                Log.i(TAG, "cloud recording samples=${s.size} peak=$peak quiet=${QuietMode.isEnabled(this)} chunked=${liveCloud != null}")
            }
        }
        if (cloudSamples?.isNotEmpty() != true) { stopLiveCloud(); liveCloudLastChunk = null; return }
        // Q3：還沒講完的最後一段，講完時才送（前面幾段錄音中就送完了）。
        liveCloudLastChunk = cloudRecorder.takeFinalChunk()
    }

    /** 錄音快到上限（capture-latency-3）：先講清楚會自動送出，輕震一下。 */
    private fun onCloudRecordingLimitWarning() {
        if (!listening) return
        keyboard?.setHint(getString(R.string.hint_limit_warning, CloudRecorder.WARNING_SECONDS,
            CloudRecorder.MAX_SECONDS / 60), error = false)
        keyboard?.let { view ->
            KeyFeedback.constantFor(this, KeyFeedback.Kind.SPECIAL)?.let {
                view.performHapticFeedback(it, android.view.HapticFeedbackConstants.FLAG_IGNORE_VIEW_SETTING)
            }
        }
    }

    /**
     * 錄滿上限（capture-latency-3）：照使用者按停走正常收尾——收錄音時關掉 pipe，系統辨識器讀到檔尾自己定稿，
     * 雲端用錄到的這一整段。以前這時只是安靜地停錄，鍵盤還顯示聆聽中、之後講的話全部收不到。
     */
    private fun onCloudRecordingLimit() {
        if (!listening) return
        stopListening()
        keyboard?.setHint(getString(R.string.hint_limit_reached, CloudRecorder.MAX_SECONDS / 60), error = false)
    }

    /** 使用者放棄（鍵盤收起、換模式、辨識出錯）→ 丟掉錄音。 */
    private fun dropCloudRecording() {
        cloudRecordingGeneration++
        stopLiveCloud()
        liveCloudLastChunk = null
        cloudSamples = null
        cloudKey = null
        cloudProvider = null
        cloudBackups = emptyList()
        cloudRecorder.cancel()
        closeMicPipe(discard = true)
    }

    // ── 麥克風只開一個：雲端錄音開著時，系統辨識器改聽我們經 pipe 轉給它的聲音 ──
    // 2026-10-20 Pixel 7 實測（CloudAsrLiveProbeTest.orderProbe）：系統辨識器與我們的 AudioRecord 同時錄，
    // 後開麥克風的那一方拿到聲音、先開的被系統填 0（同時開：0 佔 100%；辨識器停頓後重開：後半段 100%）。
    // 雲端收到整段靜音，Whisper 就補出「MING PAO CANADA」「字幕由 Amara.org 社群提供」。
    // EXTRA_AUDIO_SOURCE（Android 13+）裝置端與雲端辨識器都吃（pipeProbe 實測即時結果正確）。
    @Volatile private var micPipeThread: Thread? = null
    private var micPipeQueue: java.util.concurrent.LinkedBlockingQueue<ByteArray>? = null

    private fun attachMicPipe(intent: Intent) {
        closeMicPipe()
        if (!cloudRecorder.isActive || Build.VERSION.SDK_INT < 33) return
        val pipe = runCatching { android.os.ParcelFileDescriptor.createPipe() }.getOrNull() ?: return
        val out = android.os.ParcelFileDescriptor.AutoCloseOutputStream(pipe[1])
        // 舊的寫入執行緒可能還在收尾，不能讓它讀到下一次錄音。
        val queue = java.util.concurrent.LinkedBlockingQueue<ByteArray>(256)
        micPipeQueue = queue
        // 讀的那端留在我們手上（同測試音檔：每段給辨識器一份複本，[restartRecognizer] 會再 dup）。
        debugAudio = pipe[0]
        intent.putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE, pipe[0].dup())
        intent.putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_ENCODING, android.media.AudioFormat.ENCODING_PCM_16BIT)
        intent.putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_CHANNEL_COUNT, 1)
        intent.putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_SAMPLING_RATE, 16000)
        // 寫 pipe 在自己的執行緒：辨識器兩段之間沒在讀時 pipe 會滿，不能卡住錄音執行緒（滿了就丟，雲端那份不受影響）。
        micPipeThread = Thread({
            try {
                while (true) {
                    val chunk = queue.take()
                    if (chunk.isEmpty()) break
                    out.write(chunk)
                }
            } catch (_: Exception) {
            } finally { runCatching { out.close() } }
        }, "mic-pipe").apply { isDaemon = true; start() }
        cloudRecorder.pcmTap = { buffer, count ->
            val bytes = ByteArray(count * 2)
            for (i in 0 until count) {
                val v = buffer[i].toInt()
                bytes[2 * i] = (v and 0xFF).toByte(); bytes[2 * i + 1] = (v shr 8 and 0xFF).toByte()
            }
            queue.offer(bytes)
        }
    }

    /** 收掉 pipe：寫完佇列裡剩下的再關（辨識器讀到檔尾就收尾）。 */
    private fun closeMicPipe(discard: Boolean = false) {
        cloudRecorder.pcmTap = null
        val queue = micPipeQueue ?: return
        micPipeQueue = null
        micPipeThread = null
        if (discard) queue.clear()
        if (!queue.offer(ByteArray(0))) { queue.clear(); queue.offer(ByteArray(0)) }
    }

    /**
     * 系統結果到了：先取走這次的雲端錄音（只取一次，onResults 可能晚到）。
     * 有錄音就先問雲端，成功用雲端文字、失敗／逾時用系統原文；兩邊都走同一條輸出流程。
     */
    private fun deliverWithCloud(raw: String, turn: Int = turns.current, onNothing: () -> Unit = {}) {
        if (turns.isLatest(turn) && originals.containsKey(turn)) dropCloudRecording()
        if (raw.isNotBlank() && turns.ownsOriginal(turn)) inFlightWords[turn] = raw
        if (deliverOriginal(turn, raw) || !turnAllowed(turn)) return
        val nothing = { endTurn(turn); onNothing() }
        val route = snapshotOf(turn)
        // 這一次按停時開跑的那一份（別次的不拿：TurnCloudJobs.claim 會收掉）。
        val early = earlyJobs.claim(turn)
        val samples = cloudSamples
        val key = cloudKey
        val provider = cloudProvider
        val backups = cloudBackups
        val live = liveCloud
        val liveLast = liveCloudLastChunk
        liveCloud = null
        liveCloudLastChunk = null
        cloudSamples = null; cloudKey = null; cloudProvider = null
        cloudBackups = emptyList()
        if (samples == null || samples.isEmpty() || key.isNullOrEmpty() || provider == null || route.translateTarget != null) {
            early?.cancel()
            live?.abandon()   // 用不到的背景分段要收掉，不然它的執行緒一直留著
            if (raw.isNotEmpty()) deliver(raw, turn) else nothing()
            return
        }
        cloudAsrJobs++
        cloudAsrRunning = true
        if (turns.ownsOriginal(turn) && route.history != null && !route.field.secret) cloudDetached[turn] = DetachedCloud(route)
        earlyJobs.running(turn, early)
        keyboard?.setHint(getString(R.string.hint_cloud_listening), error = false)
        val hotwords = if (live == null || early != null) VocabularyPacks.cloudHints(this, context = route.context)
                       else emptyList()
        val app = applicationContext
        val generation = inputGeneration
        // capture-latency-v1：手上有裝置端文字可退時，雲端重辨識從按停起算一個總時限（最多 6 秒），時間到就貼裝置端文字。
        // 沒有（系統什麼都沒聽到，只能靠雲端救）就照舊不設總時限——不能為了快把唯一的結果也丟掉。
        val stoppedAt: Long? = if (raw.isEmpty()) null
            else cloudStoppedAtNanos.takeIf { it != 0L } ?: System.nanoTime()
        // 記下最後一筆雲端結果：退回裝置端文字時要講清楚是網路慢還是服務失敗。
        val outcomes = early?.outcomes ?: CloudASR.OutcomeTap(CloudASR.defaultLog(app))
        val cloudGuard = cloudGuard()
        cloudWorker.execute {
            val text = when {
                // capture-latency-1：按停時就開跑的那一份（通常這時已經回來了）。它在總時限內放棄、
                // 系統又什麼都沒聽到時，才整段再送一次、不設總時限（唯一的結果不能丟）。
                early != null -> early.finish.await(raw) {
                    CloudASR.transcribe(samples, CLOUD_LANGUAGE, hotwords, provider, key,
                        log = outcomes, guard = cloudGuard, maxBudgetMs = null,
                        fallbackProviders = backups, allowed = audioGate(turn, provider, key, backups))
                }
                // Q3：分段送（前面幾段錄音中就送完了）→ 只等最後一段；沒分段就整段一次送。
                live != null -> live.finish(last = liveLast, whole = samples,
                            log = outcomes, guard = cloudGuard, stoppedAtNanos = stoppedAt)
                else -> CloudASR.transcribe(samples, CLOUD_LANGUAGE, hotwords, provider, key,
                    log = outcomes, guard = cloudGuard,
                    maxBudgetMs = stoppedAt?.let { CloudASR.remainingBudgetMs(it, samples.size / 16_000.0) },
                    fallbackProviders = backups, allowed = audioGate(turn, provider, key, backups))
            }
            mainHandler.post {
                cloudAsrRunning = --cloudAsrJobs > 0
                earlyJobs.done(early)
                val detached = cloudDetached.remove(turn)
                val kept = text?.let { CloudASR.dropOutroHallucination(it, reference = raw) }?.ifEmpty { null }
                // 使用者在等雲端的期間換了輸入框、旋轉重建或收起鍵盤：不能貼到新的欄位去。
                if (generation != inputGeneration) {
                    endTurn(turn)
                    if (kept != null && detached != null && detached.route.consent.valid && !detached.route.field.secret) {
                        if (!detached.preserved) writeHistory(detached.route, kept, kept, turns.seconds(turn) ?: 0)
                        enqueueCard(WaitingCard(kept, getString(R.string.assistant_field_left), detached.route.field))
                    }
                    return@post
                }
                // 使用者按了 ✕ 或同欄游標移動：這一次什麼都不貼（mobile-keyboard-1）。
                if (!turnAllowed(turn)) return@post
                // 兩邊都沒東西就不要貼一個空字串出去（系統出錯時會走這裡）。
                // Whisper 補的「謝謝大家收看」：系統辨識沒聽到這句才去掉（說出要怎麼改時這句會被當成指示）。
                if (kept != null) {
                    if (turns.ownsOriginal(turn)) inFlightWords[turn] = kept
                    deliver(kept, turn); return@post
                }
                if (raw.isEmpty()) { nothing(); return@post }
                // 改貼裝置端文字（delivery-learning-v3）：一般聽寫要講一聲，不然使用者不知道這次是比較弱的結果。
                // 改寫／幫我寫／問問題各有自己的進度提示，不去蓋掉。
                // 照這一次開始時的走向判斷（下一次的 ✕ 會把現在的模式改回聽寫）。
                val dictating = route.dictating
                deliver(raw, turn)
                if (dictating && !listening) {
                    when (CloudFallback.notice(outcomes.last, text, raw)) {
                        CloudFallback.Notice.SLOW_NETWORK -> showNotice(getString(R.string.hint_cloud_slow_fallback))
                        CloudFallback.Notice.FAILED -> showNotice(getString(R.string.hint_cloud_failed_fallback))
                        CloudFallback.Notice.SETTINGS_CHANGED -> showNotice(getString(R.string.hint_cloud_changed_fallback))
                        CloudFallback.Notice.NONE -> Unit
                    }
                }
            }
        }
    }

    /**
     * 雲端辨識開著，但使用者選的那家不能用、也沒有備援可以接的原因。說話的時候就寫出來，
     * 後面接這次改由誰聽（[RecordingHint.dictating]）。每次都寫，直到能送為止。
     */
    private fun cloudBlockedReason(): String? {
        if (!cloudAsrAvailable() || !CloudASR.enabled(this)) return null
        return when (CloudASR.blocked(this) ?: return null) {
            CloudASR.Blocked.CANNOT_HEAR -> getString(R.string.hint_cloud_blocked_speech, CloudASR.chosenServiceName(this))
            CloudASR.Blocked.NO_KEY -> getString(R.string.hint_cloud_blocked_key, CloudASR.chosenServiceName(this))
            CloudASR.Blocked.NO_BACKUP_KEY -> getString(R.string.hint_cloud_blocked_backup)
        }
    }

    /** 裝置上的簡轉繁（Android ICU；沒有轉換器就原樣回傳，不要因此丟掉整段）。 */
    private fun toTraditional(text: String): String = runCatching {
        android.icu.text.Transliterator.getInstance("Hans-Hant").transliterate(text)
    }.getOrDefault(text)

    /** 系統辨識錯誤的提示（雲端也沒救回來時才顯示）。 */
    private fun showRecognitionError(error: Int) {
        val msg = when (error) {
            SpeechRecognizer.ERROR_NO_MATCH, SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> getString(R.string.hint_no_speech)
            SpeechRecognizer.ERROR_RECOGNIZER_BUSY -> getString(R.string.hint_speech_unavailable)
            SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> getString(R.string.hint_need_mic)
            SpeechRecognizer.ERROR_NETWORK, SpeechRecognizer.ERROR_NETWORK_TIMEOUT -> getString(R.string.hint_network)
            SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE, SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED -> getString(R.string.hint_language_pack)
            else -> getString(R.string.hint_error, error)
        }
        keyboard?.setHint(msg, error = error != SpeechRecognizer.ERROR_NO_MATCH && error != SpeechRecognizer.ERROR_SPEECH_TIMEOUT)
    }

    /**
     * 一次聽寫完成：寫歷史（**看保留期限**）＋記使用數據（**永遠記**，只有數字）。
     * 這是使用數據的唯一寫入點，App 內與鍵盤內都走這裡。
     */
    private fun writeHistory(route: TurnSnapshot, raw: String, output: String, seconds: Int = 0,
                             pending: DetachedAnswer? = null) {
        val permit = route.history ?: return
        if (route.field.secret || raw.isBlank()) return
        val app = applicationContext
        val at = HistoryTime.now(app)
        val work = Runnable {
            runCatching { HistoryStore.appendIfAllowed(app, permit, at, raw, output, seconds) }
                .onSuccess { pending?.saved = it }
                .onFailure { Log.w(TAG, "history append failed", it) }
        }
        runCatching { cloudWorker.execute(work) }.onFailure { Thread(work, "history-append").start() }
    }

    private fun noteDictation(raw: String, output: String, turn: Int, route: TurnSnapshot) {
        if (!turns.isLive(turn) || sensitiveEditor()) return
        val seconds = turns.seconds(turn) ?: if (turns.isLatest(turn)) sessionSeconds() else 0
        writeHistory(route, raw, output, seconds)
        UsageStore.record(this, output, seconds)
    }

    /**
     * 這次聽寫說了幾秒。
     *
     * 連續聽寫沒按停就再講，時間從第一次開始算（會累加）。
     * 2026-10-13 修補：停止聽寫時就用 [freezeSessionSeconds] 把秒數算好存起來——
     * 交付（雲端重辨識／翻譯）晚多久都不影響，也不會是 0。
     */
    private fun sessionSeconds(): Int =
        dictationSeconds.takeIf { it > 0 } ?: DictationClock.freeze(listeningStartedAt, System.currentTimeMillis())

    /** 停止聽寫：算好這次的秒數並歸零起始時間（重複呼叫安全）。 */
    private fun freezeSessionSeconds() {
        if (dictationSeconds <= 0) dictationSeconds = DictationClock.freeze(listeningStartedAt, System.currentTimeMillis())
        listeningStartedAt = 0L
        turns.freezeSeconds(turns.current, dictationSeconds)   // 記在這一次身上（交付晚到也是它自己的秒數）
    }

    /** 系統或雲端拿到的逐字稿走同一條輸出流程（整理 → 貼上 → 背景智慧整理）。 */
    // 翻譯（含失敗退回原話）及幫我寫也會在空游標插字。下一句不能搶先改掉它們的落點。
    private fun hasEarlierInsertion(turn: Int) = turns.pending().any { (id, older) ->
        id < turn && turns.isLive(id) && older.orderedInsertion
    }

    private fun deliverWaiting() {
        while (heldInsertions.isNotEmpty()) {
            val first = heldInsertions.firstKey()
            if (hasEarlierInsertion(first)) return
            val raw = heldInsertions.remove(first) ?: continue
            deliver(raw, first)
        }
    }

    /** 只接受緊接在本次插入後的位移，不把使用者手動移動、改選、或其他欄位當成同一次。 */
    private fun advanceFollowing(turn: Int, route: TurnSnapshot, added: String) {
        val previous = route.editor ?: return
        if (previous.start != previous.end || previous.selection.isNotEmpty()) return
        val expected = previous.start + added.length
        for ((id, next) in turns.pending()) {
            val old = next.editor ?: continue
            if (id <= turn || !next.orderedInsertion || next.field !== route.field || old.generation != previous.generation ||
                !old.at(previous.start, previous.end) || !turns.isLive(id)) continue
            val here = readTarget(next.voiceMode, next.scope, next.phoneOnly) ?: continue
            val shifted = old.copy(start = expected, end = expected,
                before = old.before?.let { (it + added).takeLast(VoiceModes.CONTEXT_LIMIT) })
            if (here == shifted) turns.advance(id, next, shifted)
        }
    }

    private fun submit(route: TurnSnapshot, text: String): Boolean {
        val target = route.editor ?: return false
        val slot = slotOf(route)
        if (text.isEmpty() || !targetMatches(route)) return false
        if (target.localOnly) return route.dictating && slot.localInsert(target.start, text)
        val from = target.edit?.let { target.start - it.back } ?: minOf(target.start, target.end)
        return slot.write(target.start, target.end, from, target.edit?.original ?: target.selection, text) {
            route.consent.valid && !sensitiveEditor()
        }
    }

    private fun deliver(raw: String, turn: Int = turns.current) {
        if (deliverOriginal(turn, raw) || !turnAllowed(turn)) return
        // 照這一次按下光球時定下來的走向（[TurnSnapshot]）：結果晚到時，下一次的開始／✕／切換模式都改不到它。
        val route = snapshotOf(turn)
        if (route.orderedInsertion && hasEarlierInsertion(turn)) {
            heldInsertions.putIfAbsent(turn, raw)
            return
        }
        inFlightWords[turn] = raw
        val routeMode = route.mode
        if (!route.phoneOnly && !route.dictating) {
            val missing = missingKeyHint(routeMode, route.voiceMode)
            if (missing != null) {
                keepOriginal(turn, route, raw, OriginalOnly(route.consent, missing, true))
                return
            }
        }
        if (routeMode is KeyboardMode.Edit) { deliverEdit(raw, turn, routeMode.selection); return }
        // 鍵盤語音模式（幫我寫／改寫／問問題）都在聽寫之外，走各自那條路。
        // 翻譯優先：長按弧選了語言時 translateTarget 有值，不能被模式蓋掉。
        if (route.translateTarget == null) {
            when (route.voiceMode) {
                VoiceMode.HELP_WRITE -> { deliverHelpWrite(raw, turn); return }
                VoiceMode.SPEAK_TO_EDIT -> { deliverSpeakToEdit(raw, turn); return }
                VoiceMode.ASK_ANYTHING -> { deliverAskAnything(raw, turn); return }
                VoiceMode.DICTATE -> Unit
            }
        }
        val tone = FieldToneHint.infer(currentInputEditorInfo)
        val inputType = currentInputEditorInfo?.inputType
        // 同一套整理：台灣用語 → 贅詞／重複／自我修正／數字／標點
        // 整理萬一出錯，送原文、記下錯誤——鍵盤閃退會讓使用者剛講的話整段不見（09-19 真機實測過一次）。
        // 接續聽寫要記 fitField（句尾語氣＋拿掉最後的句號）這次拿掉的標點：同 Mac，在拿掉之前先算（W2-7）。
        var droppedMark = ""
        val cleaned = runCatching {
            val field = when (tone) {
                FieldToneHint.Kind.DOCUMENT -> SpeechPunctuation.Field.DOCUMENT
                FieldToneHint.Kind.CHAT -> SpeechPunctuation.Field.CHAT
                FieldToneHint.Kind.SEARCH -> SpeechPunctuation.Field.SEARCH
            }
            val language = dictation()
            val restored = SpeechPunctuation.restore(
                Dictation.clean(this, raw, language, DictationLanguage.currentVariant(this, language),
                    numberedLists = FieldShape.allowsNumberedLists(inputType)), field)
            droppedMark = com.utuvo.type.core.SentenceMood.finishDroppedMark(restored)
            fitField(restored, tone, inputType)
        }
            .getOrElse { Log.e(TAG, "normalize failed, inserting raw transcript", it); droppedMark = ""; raw }
        val target = route.translateTarget
        // 這一次之後已經有新的一次開始了：現在的翻譯目標與模式是新的那一次的，不能清掉。
        if (turns.isLatest(turn)) { translateTarget = null; mode = KeyboardMode.Dictate }
        if (target == null) {
            // 緊接在上一段後面講（W2-7，同 Mac）：英數字接英數字補一個空白、上一段拿掉的「，」「、」補回；
            // 中文接中文什麼都不插，永遠不補「。」——辨識器在停頓處就交回一段，補句號會把一句話切成兩句。
            val listed = SmartCleanup.listForDelivery(cleaned, !route.phoneOnly && SmartCleanup.isEnabled(this),
                SmartCleanup.autoList(this) && FieldShape.allowsNumberedLists(inputType) && tone != FieldToneHint.Kind.SEARCH)
            val presented = if (listed == cleaned) cleaned else fitField(listed, tone, inputType)
            val ic = currentInputConnection
            val previousDictation = lastDictation
            val prefix = DictationJoin.prefix(
                ic?.getTextBeforeCursor(DictationJoin.beforeWindow(previousDictation), 0)?.toString(), previousDictation, presented)
            if (!turnAllowed(turn) || ic == null || !submit(route, prefix + presented)) {
                if (turns.snapshot(turn) != null) {
                    if (route.consent.valid && !route.field.secret && turns.ownsOriginal(turn) &&
                        (ic == null || (route.editor?.localOnly != true && FieldExit.extract(ic) == null))) {
                        writeHistory(route, presented, presented, turns.seconds(turn) ?: 0)
                    }
                    endTurn(turn)
                    rejected(route, presented)
                }
                return
            }
            stopMark?.takeIf { it.turn == turn }?.let { mark ->
                stopMark = null
                StopLatencyLog.record(this, (System.nanoTime() - mark.atNanos) / 1_000_000, mark.early)
            }
            lastDictation = DictationJoin.remember(previousDictation, presented, droppedMark)
            noteDictation(raw, presented, turn, route)
            advanceFollowing(turn, route, prefix + presented)
            learner.dictationInserted(presented)
            endTurn(turn)
            deliverWaiting()
            if (!turns.isLatest(turn)) return
            val original = route.editor ?: return
            if (original.localOnly) return
            val expectedEnd = minOf(original.start, original.end) + prefix.length + presented.length
            // 宿主可能在接收文字時自行移動游標，不能把別處的同一句認成剛插入的文字。
            if (selectionOffsets(ic) != (expectedEnd to expectedEnd)) return
            val chainId = if (route.phoneOnly) null else refine(slotOf(route), presented, raw, expectedEnd, route.consent, route.context, tone, inputType, prefix, validationSource = cleaned)
            if (!route.phoneOnly && mayTell(turn) && activeNotice() != getString(R.string.hint_refine_skipped_no_key)) {
                missingKeyHint(route.mode, route.voiceMode)?.let { showNotice(it, error = true, settings = true) }
            }
            offerInsertUndo(VoiceUndoPlan.forDictation(prefix, presented, expectedEnd, chainId, previousDictation), route)
            return
        }
        if (mayTell(turn)) {
            keyboard?.setHint(getString(R.string.hint_translating), error = false)
            keyboard?.showTranscript(cleaned)
        }
        // modes-2：有開智慧整理又有雲端 key → 先用同一套整理（改口、口頭禪）再翻；整理失敗／逾時就翻原本這份。
        TranslateSource.run(
            cleanFirst = TranslateSource.cleansFirst(SmartCleanup.isEnabled(this), SmartCleanup.usesOnDevice(this)),
            deterministic = cleaned,
            clean = { done ->
                val request = SmartCleanup.clean(this, raw, { result -> done(result?.let { fitField(it, tone, inputType) }) },
                    context = route.context, validationSource = cleaned, allowBackup = false, allowed = { turnAllowed(turn) })   // 翻譯的文字只送使用者選的那家
                if (!request.isCancelled && turns.isLive(turn)) translateCleanup = turn to request
            },
            translate = { source -> translateAndInsert(raw, source, target, tone, inputType, turn) }
        )
    }

    /**
     * 翻譯只交回原輸入框。等候時切換欄位、換了選取或收起鍵盤就作廢。
     * 按了 ✕ 的那一次什麼都不翻、不貼。插入之後留一次復原（delivery-learning-5）。
     */
    private fun translateAndInsert(raw: String, source: String, target: Translation.Target,
                                   tone: FieldToneHint.Kind, inputType: Int?, turn: Int) {
        if (translateCleanup?.first == turn) translateCleanup = null
        if (!turnAllowed(turn)) return
        keyboard?.showTranscript(source)
        Translation.translate(this, source, target, allowed = { turnAllowed(turn) },
            done = translationDelivery(raw, source, target, tone, inputType, turn))
    }

    /** 成功時貼譯文、失敗時貼原文，兩者要遵守相同的欄位與選取檢查。 */
    internal fun translationDelivery(raw: String, source: String, target: Translation.Target,
                                     tone: FieldToneHint.Kind, inputType: Int?, turn: Int): (Result<String>) -> Unit {
        val generation = inputGeneration
        if (turns.ownsOriginal(turn)) {
            translating += turn
            inFlightWords.putIfAbsent(turn, raw)
        }
        return deliver@{ result ->
            translating.remove(turn)
            val preview = foldedPreviews[turn]
            if (preview != null) {
                preview.result = result.getOrNull()?.trim()?.takeIf { it.isNotEmpty() } ?: source
                showFoldedTranslations()
                return@deliver
            }
            if (generation != inputGeneration) return@deliver
            val route = finishForDelivery(turn) ?: return@deliver
            val output = result.getOrNull()?.let { fitField(it.trim(), tone, inputType, mood = false) }
                ?.takeIf { it.isNotBlank() } ?: source
            if (!insertWithUndo(output, route)) {
                rejected(route, output)
                return@deliver
            }
            noteDictation(raw, output, turn, route)
            advanceFollowing(turn, route, output)
            deliverWaiting()
            if (!mayTell(turn)) return@deliver
            val error = result.exceptionOrNull()
            val incomplete = Translation.customIncompleteHint(this)
            when {
                incomplete != null -> showNotice(incomplete, error = true, settings = true)
                error != null -> showNotice(getString(R.string.assistant_translate_failed, AssistantErrors.detail(this, error)), error = true)
                else -> keyboard?.setHint(getString(R.string.hint_idle), error = false)
            }
        }
    }

    /** 翻譯和重新連線誰先到都可以。只換掉同一份預覽，不能恢復自動插入或送出權限。 */
    private fun showFoldedTranslations() {
        if (!inputViewStarted || !inputStarted || sensitiveEditor() || currentInputConnection == null) return
        for ((id, pending) in foldedPreviews.toMap()) {
            val output = pending.result ?: continue
            foldedPreviews.remove(id)
            val route = pending.route
            val editor = route.editor ?: continue
            if (!route.consent.valid || foldField !== route.field || fields.here.key != route.field.key ||
                editor.copy(generation = inputGeneration) != readTarget(route.voiceMode, route.scope)) continue
            if (shownCard === pending.original) closeCard() else waitingCards.remove(pending.original)
            showAnswerCard(output, getString(R.string.assistant_field_left), fields.here)
        }
    }

    /** 翻譯結果插入游標處（有選取就取代它），並留一次「復原」：刪掉插入的、放回原本選取的。 */
    private fun insertWithUndo(text: String, route: TurnSnapshot): Boolean {
        val ic = currentInputConnection ?: return false
        val replaced = route.editor?.selection ?: return false
        if (!submit(route, text)) return false
        offerInsertUndo(VoiceUndoPlan.forTranslation(text, replaced, cursorOffset(ic) ?: -1), route)
        return true
    }

    /** 一般聽寫／翻譯剛貼上：記下復原、頂列出現「復原」。 */
    private fun offerInsertUndo(record: VoiceUndo?, route: TurnSnapshot) {
        record ?: return
        rememberVoiceUndo(record, slotOf(route))
        keyboard?.showInsertUndo(true)
    }

    /** 一般聽寫／翻譯的一鍵復原作廢（幫我寫／改寫的復原卡不受影響，那是卡片自己的生命週期）。 */
    private fun dropInsertUndo() {
        if (voiceUndo?.chip == true) { voiceUndo = null; voiceUndoSlot = null }
        keyboard?.showInsertUndo(false)
    }

    /**
     * 說出要怎麼改：把選取與指示送去改寫，回來時選取還在就取代它（同 iOS `case .edit`）。
     *
     * 沒有雲端 key 時不打任何網路，直接講清楚要去哪裡加（iPhone 的 AssistantError.unavailable）。
     */
    private fun deliverEdit(instruction: String, turn: Int, selection: String) {
        // [selection]＝這一次開始錄音時存的（trim 過的）選取（[TurnSnapshot.mode]）。
        if (turns.isLatest(turn)) mode = KeyboardMode.Dictate
        keyboard?.showTranscript("")
        if (instruction.isBlank() || currentInputConnection == null) { endTurn(turn); refreshContext(); return }
        if (SmartCleanup.completionRoute(this) == null) {
            endTurn(turn)
            resetVoiceModeStateFor(turn)
            keyboard?.setHint(SmartCleanup.noRouteHint(this), error = true, offerSettings = true)
            return
        }
        keyboard?.setHint(getString(R.string.hint_editing, engineLabel()), error = false)
        val generation = inputGeneration
        answersInProgress[turn] = null
        SmartCleanup.completeAsync(this, Assistant.EDIT_SYSTEM, Assistant.editUser(selection, instruction), allowed = { turnAllowed(turn) }) { result ->
            val route = finishAssistant(turn, result) ?: return@completeAsync
            // 使用者在等的期間換了輸入框或收起鍵盤：不能貼到新的欄位去。
            if (generation != inputGeneration || sensitiveEditor()) return@completeAsync
            result.onSuccess { rewritten ->
                // 選取還是原本那一段才取代；使用者中途取消或改選別段就不動他的文字
                // （以前只檢查「還有選取」：等待時改選別段，改寫結果會蓋到新選的那段——review 抓到）。
                // 規則跟「問問題」取代選取同一條（VoiceModes.canReplace）。
                val rawNow = route.editor?.selection ?: return@onSuccess
                if (!targetMatches(route) || !VoiceUndoPlan.selectionUnchanged(selection, rawNow)) {   // Edit 存的是 trim 過的選取
                    resetVoiceModeStateFor(turn)
                    keyboard?.setHint(getString(R.string.assistant_selection_gone), error = true)
                    return@onSuccess
                }
                val ic = currentInputConnection ?: return@onSuccess
                if (!submit(route, rewritten)) { rejected(route, rewritten); return@onSuccess }
                writeHistory(route, instruction, rewritten)
                // modes-5：選取改寫是最常用的改寫路徑，以前是唯一不能復原的。復原放回**原樣**的選取（含前後空白）。
                val record = VoiceUndoPlan.forSelectionEdit(rewritten, rawNow, cursorOffset(ic) ?: -1)
                if (record == null) { refreshContext(); return@onSuccess }
                updateMode()   // 選取已經換掉了：光球回到聽寫的顏色
                rememberVoiceUndo(record, slotOf(route))
                showVoiceUndoCard(rewritten)
            }.onFailure {
                keepSpoken(turn, route, instruction, it)
            }
        }
    }

    /** 改寫失敗的短句（含補救方法），不丟系統訊息。 */
    private fun editFailureMessage(error: Throwable): String = when (error) {
        is SmartCleanup.NotConfigured -> getString(R.string.assistant_no_key, CloudASR.chosenServiceName(this))
        is SmartCleanup.EmptyOutput -> getString(R.string.assistant_empty)
        else -> AssistantErrors.detail(this, error)
    }

    // ── 幫我寫（Help me write）──

    /**
     * 說「要寫什麼」→ 產生一段可送出的文字，插在游標處。
     *
     * 參考游標前文字當上下文（500 字上限、沿用既有整理開關），讓回覆接得上對話。
     * 寫好直接插入，並留一次復原。
     *
     * 有選取文字時（使用者切到這個模式又選了一段）：選取是**參考上下文**，
     * 產出插在選取**之後**，不取代——取代掉使用者自己選的東西不是他要的。
     */
    private fun deliverHelpWrite(instruction: String, turn: Int) {
        if (!turnAllowed(turn)) return
        val ic = currentInputConnection
        keyboard?.showTranscript("")
        if (instruction.isBlank() || ic == null) { endTurn(turn); refreshContext(); return }
        val originalTurn = turns.snapshot(turn) ?: return
        val target = originalTurn.editor ?: return
        val selection = target.selection.trim()
        if (!ensureCompletionRoute(turn)) { endTurn(turn); return }
        val before = originalTurn.writingBefore.orEmpty()
        keyboard?.setHint(getString(R.string.hint_writing, engineLabel()), error = false)
        val generation = inputGeneration
        answersInProgress[turn] = null
        SmartCleanup.completeAsync(
            this, VoiceModes.HELP_WRITE_SYSTEM,
            VoiceModes.helpWriteUser(before, instruction, if (selection.isNotEmpty()) selection else ""),
            allowed = { turnAllowed(turn) }
        ) { result ->
            val route = finishAssistant(turn, result) ?: return@completeAsync
            if (generation != inputGeneration || sensitiveEditor()) return@completeAsync
            result.onSuccess { reply ->
                val text = VoiceModes.cleanAnswer(reply).trim()
                if (text.isEmpty()) {
                    keepSpoken(turn, route, instruction, SmartCleanup.EmptyOutput()); return@onSuccess
                }
                // 保留選取原樣，復原只刪新字。選取或游標改變就不再插入。
                val original = target.selection
                val output = if (original.isNotEmpty()) VoiceModes.insertAfterSelection(original, text) else text
                if (!submit(route, output)) { rejected(route, text); return@onSuccess }
                rememberVoiceUndo(VoiceUndo(rewritten = text, original = "", insertEnd = cursorOffset(ic) ?: -1), slotOf(route))
                writeHistory(route, instruction, text)
                advanceFollowing(turn, route, output)
                resetVoiceModeStateFor(turn)
                showVoiceUndoCard(text)
            }.onFailure {
                keepSpoken(turn, route, instruction, it)
            }
        }
    }

    // ── 改寫（Speak to edit，沒有選取文字時）──

    /**
     * 沒有選取文字的改寫：使用者先選了「這一段」或「全部文字」，再講指令。
     *
     * 用按下錄音時的絕對位置選取原文，核對後一次取代。若宿主拒絕插入，保留原文。
     */
    private fun deliverSpeakToEdit(instruction: String, turn: Int) {
        val ic = currentInputConnection
        keyboard?.showTranscript("")
        val target = turns.snapshot(turn)?.editor?.edit
        if (instruction.isBlank() || ic == null || target == null) {
            endTurn(turn)
            if (target == null && instruction.isNotBlank()) {
                resetVoiceModeStateFor(turn); keyboard?.setHint(getString(R.string.assistant_all_unavailable), error = true)
            } else refreshContext()
            return
        }
        if (!ensureCompletionRoute(turn)) { endTurn(turn); return }
        keyboard?.setHint(getString(R.string.hint_editing_scope, engineLabel()), error = false)
        val generation = inputGeneration
        answersInProgress[turn] = null
        SmartCleanup.completeAsync(
            this, VoiceModes.SPEAK_TO_EDIT_SYSTEM,
            VoiceModes.speakToEditUser(target.original, instruction),
            allowed = { turnAllowed(turn) }
        ) { result ->
            val route = finishAssistant(turn, result) ?: return@completeAsync
            if (generation != inputGeneration || sensitiveEditor()) return@completeAsync
            result.onSuccess { reply ->
                val rewritten = VoiceModes.cleanAnswer(reply).trim()
                if (rewritten.isEmpty()) {
                    keepSpoken(turn, route, instruction, SmartCleanup.EmptyOutput()); return@onSuccess
                }
                if (!submit(route, rewritten)) { rejected(route, rewritten); return@onSuccess }
                rememberVoiceUndo(VoiceUndo(rewritten, target.original, cursorOffset(ic) ?: -1), slotOf(route))
                writeHistory(route, instruction, rewritten)
                resetVoiceModeStateFor(turn)
                showVoiceUndoCard(rewritten)
            }.onFailure {
                keepSpoken(turn, route, instruction, it)
            }
        }
    }

    // ── 問問題（Ask anything）──

    /**
     * 講問題 → 回答卡（可捲動）＋插入／複製／關閉。
     *
     * 有選取文字時模型可回 replace 取代選取，但**只有整個回應就是那個 JSON 才准取代**，
     * 其餘一律當回答（Mac 版踩過的坑，見 [VoiceModes.parseAskReply]）。
     * 取代前還要確認選取沒變，變了就改成回答卡。
     */
    private fun deliverAskAnything(question: String, turn: Int) {
        val ic = currentInputConnection
        keyboard?.showTranscript("")
        if (question.isBlank() || ic == null) { endTurn(turn); refreshContext(); return }
        val original = turns.snapshot(turn)?.editor?.selection ?: return
        val selection = original.trim()
        val hasSelection = selection.isNotEmpty()
        if (hasSelection && !VoiceModes.selectionWithinLimit(selection)) {
            endTurn(turn); resetVoiceModeStateFor(turn); keyboard?.setHint(getString(R.string.assistant_selection_too_long), error = true); return
        }
        if (!ensureCompletionRoute(turn)) { endTurn(turn); return }
        keyboard?.setHint(getString(R.string.hint_asking, engineLabel()), error = false)
        val generation = inputGeneration
        val (system, user) = if (hasSelection) {
            VoiceModes.ASK_WITH_SELECTION_SYSTEM to VoiceModes.askWithSelectionUser(selection, question)
        } else {
            VoiceModes.ASK_ANYTHING_SYSTEM to VoiceModes.askAnythingUser(question)
        }
        answersInProgress[turn] = null
        SmartCleanup.completeAsync(this, system, user, allowed = { turnAllowed(turn) }) { result ->
            val route = finishAssistant(turn, result, hasSelection) ?: return@completeAsync
            if (generation != inputGeneration || sensitiveEditor()) return@completeAsync
            result.onSuccess { reply ->
                val parsed = VoiceModes.parseAskReply(reply, hasSelection)
                if (parsed.isReplace) {
                    if (!targetMatches(route)) return@onSuccess
                    if (VoiceModes.canReplace(selection, original.trim())) {
                        if (!submit(route, parsed.text)) { rejected(route, parsed.text); return@onSuccess }
                        rememberVoiceUndo(VoiceUndo(parsed.text, original, cursorOffset(ic) ?: -1), slotOf(route))
                        writeHistory(route, question, parsed.text)
                        resetVoiceModeStateFor(turn)
                        showVoiceUndoCard(parsed.text)
                        return@onSuccess
                    }
                }
                if (parsed.text.isBlank()) {
                    keepSpoken(turn, route, question, SmartCleanup.EmptyOutput()); return@onSuccess
                }
                resetVoiceModeStateFor(turn)
                showAnswerCard(parsed.text, null, route.field)
            }.onFailure {
                keepSpoken(turn, route, question, it)
            }
        }
    }

    /** 沒有雲端 key 就不打任何網路，直接講清楚要去哪裡加（與既有改寫路徑同一句）。 */
    private fun ensureCompletionRoute(turn: Int): Boolean {
        if (SmartCleanup.completionRoute(this) != null) return true
        resetVoiceModeStateFor(turn)
        keyboard?.setHint(SmartCleanup.noRouteHint(this), error = true, offerSettings = true)
        return false
    }

    /**
     * 寫語音功能的歷史。**丟到背景執行緒**——HistoryStore 會讀檔、加鎖、寫檔，
     * 在主執行緒做會卡住輸入法（review 抓到 :1147／:1203／:1249）。
     */
    private fun showAnswerCard(text: String, note: String?, field: FieldTracker.Field) {
        enqueueCard(WaitingCard(text, note, field))
    }

    private fun enqueueCard(card: WaitingCard) {
        if (card.text.isBlank() || card.field.secret || !fields.mayReturn(card.field)) return
        if (shownCard == null && !turns.cancellable) waitingCards.addFirst(card) else waitingCards.addLast(card)
        showWaitingCard()
    }

    /** 宿主拒絕插入時，保留手動取回的文字，不記為插入成功。 */
    private fun rejected(route: TurnSnapshot, output: String) {
        val warning = getString(R.string.assistant_text_changed)
        if (sensitiveEditor() || route.field !== fields.here) return
        showAnswerCard(output, warning, route.field)
        if (!turns.cancellable) keyboard?.setHint(warning, error = true)
    }

    private fun spokenSoFar(turn: Int) = heldInsertions[turn] ?: inFlightWords[turn] ?:
        session?.takeIf { turns.isLatest(turn) }?.preview(lastPartial)

    private fun rebuilding(route: TurnSnapshot) = route.field === foldField &&
        android.os.SystemClock.elapsedRealtime() <= foldUntil

    private fun preserveDetached(turn: Int, route: TurnSnapshot, allowPreview: Boolean = false) {
        if (route.field.secret || !turns.ownsOriginal(turn)) return
        val spoken = spokenSoFar(turn) ?: return
        if (spoken.isBlank()) return
        val card = WaitingCard(spoken, getString(R.string.assistant_field_left), route.field)
        if (route.translateTarget != null && (turn in translating || turn in inFlightWords || turn in heldInsertions)) {
            // 換欄、收鍵盤不能把等待中的翻譯當成一次成功插入。原話只留給原欄的手動預覽。
            if (turn in translating && route.consent.valid && (allowPreview || rebuilding(route))) {
                foldedPreviews[turn] = FoldedTranslation(route, card)
            }
            enqueueCard(card)
            return
        }
        val pending = if (turn in answersInProgress) DetachedAnswer(card, route.consent, route.history) else null
        if (pending != null) answersInProgress[turn] = pending
        cloudDetached[turn]?.preserved = true
        writeHistory(route, spoken, spoken, turns.seconds(turn) ?: 0, pending)
        enqueueCard(card)
    }

    /** 關掉鍵盤前已送出的回覆，只能更新原本那張卡片，不能重新送出或自動貼上。 */
    private fun finishAssistant(turn: Int, result: Result<String>, askWithSelection: Boolean? = null): TurnSnapshot? {
        val detached = answersInProgress.remove(turn) ?: return finishForDelivery(turn)
        val card = detached.card
        if (!detached.consent.valid) return null
        val made = result.getOrNull()?.takeUnless(SmartCleanup::saysNothing)?.let {
            if (askWithSelection == null) VoiceModes.cleanAnswer(it).trim()
            else VoiceModes.parseAskReply(it, askWithSelection).text.trim()
        }.orEmpty()
        if (made.isNotBlank() && detached.permit != null) {
            val app = applicationContext
            val work = Runnable {
                val saved = detached.saved ?: return@Runnable
                if (detached.consent.valid)
                    HistoryStore.completeIfPresent(app, detached.permit, saved, made)
            }
            runCatching { cloudWorker.execute(work) }.onFailure { Thread(work, "history-complete").start() }
        }
        if (card !in waitingCards || !fields.mayReturn(card.field)) return null
        if (made.isNotBlank()) card.text = made
        else card.note = editFailureMessage(result.exceptionOrNull() ?: SmartCleanup.EmptyOutput())
        if (shownCard === card && card.field === fields.here && inputViewStarted && !turns.cancellable &&
            !sensitiveEditor() && keyboard?.isAnswerCardVisible() == true) {
            keyboard?.showAnswerCard(card.text, card.note)
            card.note?.let { keyboard?.setHint(it, error = true) }
        } else showWaitingCard()
        return null
    }

    private fun keepSpoken(turn: Int, route: TurnSnapshot, spoken: String, error: Throwable) {
        resetVoiceModeStateFor(turn)
        writeHistory(route, spoken, spoken)
        showAnswerCard(spoken, editFailureMessage(error), route.field)
    }

    private fun showWaitingCard() {
        val card = waitingCards.firstOrNull { it.field === fields.here } ?: return
        if (!inputViewStarted || turns.cancellable || keyboard?.isAnswerCardVisible() != false) return
        if (activeNotice() != null) {   // 剛貼上的那段還有話要說，看得到之後再換卡片
            mainHandler.postDelayed({ showWaitingCard() }, noticeUntil - android.os.SystemClock.uptimeMillis() + 50)
            return
        }
        shownCard = card
        keyboard?.hideScopePicker()
        keyboard?.showAnswerCard(card.text, card.note)
        keyboard?.showModeRow(false)
        keyboard?.setHint(card.note ?: getString(R.string.hint_idle), error = card.note != null)
    }

    private fun closeCard() {
        shownCard?.let { card ->
            foldedPreviews.entries.removeAll { it.value.original === card }
            waitingCards.remove(card)
        }
        shownCard = null
        keyboard?.hideAnswerCard()
    }

    private fun putCardAway() {
        if (keyboard?.isAnswerCardVisible() == true) { keyboard?.hideAnswerCard(); keyboard?.showModeRow(true) }
        val card = shownCard ?: return
        shownCard = null
        if (card.note == null || !fields.mayReturn(card.field)) waitingCards.remove(card)
    }

    /** 幫我寫／改寫已經把文字插進欄位了，卡片唯一的用途是復原。 */
    private fun showVoiceUndoCard(text: String) {
        if (turns.cancellable) return   // 已經在講下一段：字插好了，不用卡片蓋住花朵
        keyboard?.hideScopePicker()
        keyboard?.showUndoCard(text)
        keyboard?.showModeRow(false)
        keyboard?.setHint(getString(R.string.hint_idle), error = false)
    }

    private fun rememberVoiceUndo(record: VoiceUndo, slot: FieldExit.Slot) {
        voiceUndo = record
        voiceUndoSlot = slot
    }

    private fun dismissAnswer() {
        closeCard()
        keyboard?.showModeRow(true)   // 卡片收起後模式切換列要回來
        voiceUndo = null
        refreshContext()
        showWaitingCard()
    }

    /** 插入回答卡的文字到游標處。 */
    private fun insertAnswerAtCursor(text: String) {
        if (text.isBlank() || sensitiveEditor() || keyboard?.isAnswerCardVisible() != true) return
        val card = shownCard
        if (card != null && (card.field !== fields.here || card.text != text)) return
        val slot = exit.at(card?.field ?: fields.here)
        val editor = readTarget(VoiceMode.DICTATE, null) ?: return
        val from = minOf(editor.start, editor.end)
        if (!slot.write(editor.start, editor.end, from, editor.selection, text)) {
            keyboard?.showAnswerCard(text, getString(R.string.assistant_text_changed))
            return
        }
        rememberVoiceUndo(VoiceUndo(text, editor.selection, from + text.length), slot)
        closeCard()
        keyboard?.showModeRow(true)
        refreshContext()
        showWaitingCard()
    }

    /** 複製回答卡的文字（不動輸入欄位）。 */
    private fun copyAnswer(text: String) {
        if (text.isBlank()) return
        val cm = getSystemService(android.content.ClipboardManager::class.java)
        cm?.setPrimaryClip(android.content.ClipData.newPlainText(getString(R.string.answer_card), text))
        keyboard?.markAnswerCopied()
    }

    /**
     * 復原時一次取代剛插入／剛改寫的文字。
     *
     * 只留一次——使用者自己又動了欄位就作廢，不要復原到一個跟他現在看到的不一樣的狀態。
     *
     * 刪之前要**條件都成立**（[VoiceUndoPlan.canUndo]）：沒有選取、游標還停在插入的結尾、
     * 前文結尾就是插入的那段（[VoiceModes.undoStillApplies]）。舊版只看 endsWith：使用者把游標移到插入段中間、
     * 或前面有同樣的字時，會刪掉錯的那一段，而且原文還補回去，變成兩份。
     */
    private fun undoVoiceEdit() {
        val record = voiceUndo
        voiceUndo = null
        keyboard?.showInsertUndo(false)
        keyboard?.hideAnswerCard()
        keyboard?.showModeRow(true)
        if (record == null) { refreshContext(); return }
        val slot = voiceUndoSlot
        voiceUndoSlot = null
        val ic = currentInputConnection ?: return
        if (sensitiveEditor() || slot == null || !slot.open) return
        val before = slot.before(record.rewritten.length).orEmpty()
        val (selStart, selEnd) = selectionOffsets(ic) ?: (-1 to -1)
        if (!VoiceUndoPlan.canUndo(record, before, selStart, selEnd) ||
            !slot.write(selStart, selEnd, selStart - record.rewritten.length, record.rewritten, record.original)) {
            refreshContext()
            keyboard?.setHint(getString(R.string.hint_undo_unavailable), error = true)
            return
        }
        record.chainId?.let { id ->
            chain.remove(id)
            lastDictation = record.previousDictation
            learner.dictationInserted("")
        }
        syncAutoCapitalization()
        refreshContext()
        keyboard?.setHint(getString(R.string.hint_undone), error = false)
    }

    /**
     * 智慧整理：背景送出剛貼上的這段，回來時游標前還是原文才換（使用者動過就不換）。
     * 回傳這段在 [chain] 的 id（沒開智慧整理＝null）；一鍵復原靠它在換字之後跟著更新。
     */
    private fun refine(slot: FieldExit.Slot, inserted: String, raw: String, expectedEnd: Int, consent: CloudConsent, context: SmartCleanup.CleanupContext = SmartCleanup.CleanupContext(),
                       tone: FieldToneHint.Kind = FieldToneHint.infer(currentInputEditorInfo),
                       inputType: Int? = currentInputEditorInfo?.inputType, prefix: String = "",
                       validationSource: String = inserted): Long? {
        if (!consent.valid) return null
        if (!SmartCleanup.isEnabled(this)) {
            if (!turns.cancellable && SmartCleanup.takeNoKeyNotice(this))
                showNotice(getString(R.string.hint_refine_skipped_no_key), revert = true)
            return null
        }
        val target = readTarget(VoiceMode.DICTATE, null) ?: return null
        if (!target.at(expectedEnd, expectedEnd)) return null
        val anchor = CleanupAnchor(consent, target, prefix + inserted)
        if (!cleanupMatches(anchor)) return null
        val generation = inputGeneration
        val id = chain.add(inserted, prefix)
        refining++
        keyboard?.setHint(getString(R.string.hint_refining), error = false)
        var request: CleanupCancellation? = null
        val cleanupRequest = SmartCleanup.clean(this, raw, { result ->
            request?.let(pendingCleanupRequests::remove)
            refining--
            if (inputGeneration != generation || sensitiveEditor()) return@clean
            val corrected = result?.let { fitField(SmartCleanup.listForDelivery(it, true,
                SmartCleanup.autoList(this) && FieldShape.allowsNumberedLists(inputType) && tone != FieldToneHint.Kind.SEARCH), tone, inputType) }
            // 整理版這次被 fitField 拿掉的句尾標點（同 Mac：拿掉之前先算），換字之後接著講時用。
            val correctedMark = result?.let { com.utuvo.type.core.SentenceMood.finishDroppedMark(it) }.orEmpty()
            var swapped = false
            val ic = currentInputConnection
            if (corrected != null && corrected != inserted && ic != null && cleanupMatches(anchor) && chain.swap(slot, id, corrected)) {
                // 之後接著講要比對換過的文字、補回的標點也照整理版。
                lastDictation = DictationJoin.afterRefine(lastDictation, inserted, corrected, correctedMark)
                learner.dictationInserted(corrected)
                // 一鍵復原記的是換字前的文字與位置：跟著換，不然換字之後按「復原」會對不上。
                if (voiceUndo?.chainId != null) voiceUndo = VoiceUndoPlan.afterRefine(voiceUndo, id, corrected, cursorOffset(ic))
                swapped = true
            }
            if (!listening && refining == 0) {
                keyboard?.setHint(getString(if (swapped) R.string.hint_refined else R.string.hint_idle), error = false)
            }
        }, context = context, validationSource = validationSource, allowed = { checkedOnMain { cleanupMatches(anchor) } })
        request = cleanupRequest
        if (!cleanupRequest.isCancelled && refining > 0) pendingCleanupRequests[cleanupRequest] = anchor
        return id
    }

    private fun cleanupMatches(anchor: CleanupAnchor): Boolean {
        if (!anchor.consent.valid || anchor.target != readTarget(VoiceMode.DICTATE, null)) return false
        val inserted = anchor.inserted
        return currentInputConnection?.getTextBeforeCursor(inserted.length, 0)?.toString() == inserted
    }

    private fun cancelPendingCleanups(shouldCancel: (CleanupAnchor) -> Boolean = { true }) {
        if (pendingCleanupRequests.isEmpty()) return
        val requests = pendingCleanupRequests.filterValues(shouldCancel).keys
        for (request in requests) {
            pendingCleanupRequests.remove(request)
            request.cancel()
        }
    }

    /** 兩段之間重新開始聽（同一個辨識器、同一份請求）。要在回呼之外做：回呼裡直接 startListening 會 BUSY。 */
    private fun scheduleRestart(delayMillis: Long = 0) {
        restartPending = true
        mainHandler.removeCallbacks(restartRunnable)
        mainHandler.postDelayed(restartRunnable, delayMillis)
    }

    private fun restartRecognizer() {
        restartPending = false
        val s = session ?: return
        val r = recognizer
        val intent = activeIntent
        if (!listening || s.stopRequested || r == null || intent == null) return
        val id = turns.current
        if (originals[id] != null) {
            val route = turns.snapshot(id) ?: return
            if (originals[id]?.afterChange?.valid != true || !sameEditor(route)) return discardTurn(id)
        } else if (!turnAllowed(id)) return
        // 測試音檔：每段給一份複本（dup 共用讀取位置）。系統讀完一段可能把它拿到的那份關掉，原檔要留在我們手上。
        debugAudio?.let { intent.putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE, it.dup()) }
        r.startListening(intent)
    }

    /** 整次聽寫收尾：段落接好的文字走原本的輸出流程（雲端重辨識 → 整理 → 貼上，只貼一次）。 */
    private fun audioReady() = cloudProvider == null ||
        (turns.snapshot(turns.current)?.audioAnnounced == true && keyboard?.recordingControlsVisible() == true)

    private fun finishSession(text: String) {
        if (!audioReady()) { cancelVoiceTurn(); return }
        // 先記下是不是使用者自己按停的（下面就把 session 清掉了）。
        val stopRequested = session?.stopRequested == true
        turns.stopped()   // 60 秒自動收尾也一樣：錄音結束、等結果（✕ 還在）
        // 60 秒沒講話自動收尾、或出錯收尾時沒經過 stopListening：雲端錄音在這裡收（錄滿上限自己停的也算）。
        // 已經取過就不再收（同一個條件，取好的樣本才不會被清掉）。
        if (cloudRecorder.hasSamplesToClaim) finishCloudRecording()
        session = null
        restartPending = false
        mainHandler.removeCallbacks(restartRunnable)
        runCatching { debugAudio?.close() }
        debugAudio = null
        listening = false
        keyboard?.setListening(false)
        keyboard?.showTranscript("")
        keyboard?.setHint(getString(R.string.hint_idle), error = false)
        // 沒有經過 stopListening（60 秒自動收尾、出錯）的路徑，在這裡補算秒數。
        freezeSessionSeconds()
        if (text.isEmpty()) {
            // mobile-keyboard-v2：系統回空結果。以前一律丟掉錄音、靜默回到待機；
            // 現在跟 onError 一樣：使用者按了停又有雲端錄音就先送雲端救，救不回來（或不能救）都講「沒有聽到聲音」。
            val noSpeech = { keyboard?.setHint(getString(R.string.hint_no_speech), error = false) }
            when (EmptyStopPlan.decide(stopRequested, cloudSamples?.isNotEmpty() == true, snapshotOf(turns.current).translateTarget != null)) {
                EmptyStopPlan.Action.RESCUE -> deliverWithCloud("") { noSpeech() }
                EmptyStopPlan.Action.DROP -> { dropCloudRecording(); endTurn(turns.current); noSpeech() }
            }
            return
        }
        deliverWithCloud(text)
    }

    private val listener = object : RecognitionListener {
        override fun onPartialResults(partialResults: Bundle?) {
            val text = partialResults?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull() ?: return
            lastPartial = text
            // 停頓後即時結果會歸零、從下一句重來：交給 session 收起前一句（只預覽，不動輸入框）。
            keyboard?.showTranscript(session?.partial(text) ?: text)
        }

        override fun onResults(results: Bundle?) {
            // 有些情況最終結果是空的、字只在即時結果裡（音訊檔來源實測），這時用最後一次即時結果，不讓講的話消失。
            val final = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull().orEmpty().trim()
            val s = session
            // 這一段的完整文字：停頓前已經講完、但即時結果歸零而沒進最終結果的句子要接回來（模擬器實測會丟第一句）。
            val raw = s?.segmentText(final) ?: final.ifEmpty { lastPartial.trim() }
            lastPartial = ""
            restartRetries = 0
            busyErrors = 0
            // 系統聽到停頓就送出一段：使用者還沒按停 → 收起這段、繼續聽（2026-10-01 使用者：停頓一下就自動結束）。
            if (s != null && s.onSegment(raw) == ContinuousDictation.Next.RESTART) {
                keyboard?.showTranscript(s.preview())
                scheduleRestart()
                return
            }
            finishSession(s?.finish() ?: raw)
        }

        override fun onError(error: Int) {
            Log.w(TAG, "recognition error $error")
            val busy = error == SpeechRecognizer.ERROR_RECOGNIZER_BUSY
            busyErrors = if (busy) busyErrors + 1 else 0
            val s = session
            if (s != null) {
                val pending = s.segmentText("")
                lastPartial = ""
                when (error) {
                    // 這一段沒聽到字（停頓太久）：不是錯，照樣繼續聽；按停了或太久沒講話才收尾。
                    SpeechRecognizer.ERROR_NO_MATCH, SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> {
                        val next = if (pending.isNotEmpty()) s.onSegment(pending) else s.onSilence()
                        if (next == ContinuousDictation.Next.RESTART) { scheduleRestart(); return }
                        val text = s.finish()
                        if (text.isNotEmpty()) { finishSession(text); return }
                    }
                    // 系統語音服務重啟過（自動更新／被收掉）：換一個新的辨識器接著聽，使用者不用重點光球。
                    ERROR_RECOGNIZER_DISCONNECTED -> {
                        val dead = recognizer
                        if (dead != null && !s.stopRequested && listening && restartRetries < 3) {
                            if (pending.isNotEmpty()) s.onSegment(pending)
                            restartRetries++
                            val fresh = replaceDeadRecognizer(dead)
                            if (fresh != null) {
                                Log.i(TAG, "speech service disconnected: recreated recognizer (retry $restartRetries)")
                                fresh.setRecognitionListener(gatedListener(turns.current))
                                scheduleRestart(150L * restartRetries)
                                return
                            }
                        }
                    }
                    // 剛結束一段馬上重開，辨識器偶爾回「忙碌」：稍等再試，三次都不行才照錯誤處理。
                    SpeechRecognizer.ERROR_RECOGNIZER_BUSY -> {
                        if (busyErrors <= 2 && !s.stopRequested && listening) {
                            val engine = recognizer
                            val next = if (busyErrors == 1) engine else engine?.let(::replaceDeadRecognizer)
                            if (next != null) {
                                if (pending.isNotEmpty()) s.onSegment(pending)
                                if (next !== engine) next.setRecognitionListener(gatedListener(turns.current))
                                scheduleRestart(300L * busyErrors)
                                return
                            }
                        }
                    }
                    SpeechRecognizer.ERROR_CLIENT ->
                        if (!s.stopRequested && listening && restartRetries < 3) {
                            // 剛取出的這段先收進 session 再重試，不然重試期間就丟了（review 指出）。
                            if (pending.isNotEmpty()) s.onSegment(pending)
                            restartRetries++
                            scheduleRestart(300L * restartRetries)
                            return
                        }
                }
                // 其他錯誤：前面已經聽到的字不能丟，照樣送出。
                val text = s.finish(pending)
                if (text.isNotEmpty()) {
                    val id = turns.current
                    finishSession(text)
                    if (busy && turns.isLatest(id) && !turns.cancellable)
                        showNotice(getString(R.string.hint_speech_unavailable), error = true)
                    return
                }
                session = null
            }
            // 斷線卻沒能當場換新（按停了／重試用完）：至少別讓下一次又拿到同一個死掉的辨識器。
            if (error == ERROR_RECOGNIZER_DISCONNECTED) dropDeadRecognizer(recognizer)
            listening = false
            freezeSessionSeconds()   // 出錯走雲端救援也要在這裡凍結秒數，不能把網路延遲算進去
            // 麥克風同時有兩個人在用（辨識器＋我們的錄音），系統有可能因此報錯。
            // 這種時候手上還有錄音就丟給雲端救；雲端也沒救回來才照原本的錯誤提示走。
            if (cloudRecorder.hasSamplesToClaim) finishCloudRecording()
            if (cloudSamples?.isNotEmpty() == true && snapshotOf(turns.current).translateTarget == null) {
                keyboard?.setListening(false)
                keyboard?.showTranscript("")
                deliverWithCloud("") { showRecognitionError(error) }
                return
            }
            translateTarget = null
            resetVoiceModeState()
            dropCloudRecording()
            keyboard?.setListening(false)
            keyboard?.showTranscript("")
            endTurn(turns.current)
            showRecognitionError(error)
        }

        override fun onRmsChanged(rmsdB: Float) {
            if (!cloudRecorder.isActive) keyboard?.setLevel(rmsdB)
        }
        override fun onReadyForSpeech(params: Bundle?) {}
        override fun onBeginningOfSpeech() {}
        override fun onBufferReceived(buffer: ByteArray?) {}
        override fun onEndOfSpeech() {}
        override fun onEvent(eventType: Int, params: Bundle?) {}
    }
}
