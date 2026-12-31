package com.utuvo.type

import android.animation.ValueAnimator
import android.annotation.SuppressLint
import android.content.Context
import android.content.res.Configuration
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.LinearGradient
import android.graphics.RadialGradient
import android.graphics.Shader
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.SystemClock
import android.util.TypedValue
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.widget.ArrayAdapter
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import android.widget.ListView
import android.widget.ScrollView
import android.widget.TextView
import kotlin.math.abs
import kotlin.math.exp

/**
 * 鍵盤畫面（全部程式建立）。版面對齊 iOS build 14：
 * 語音區＝花朵置中、左排 EN／繁／简／Emoji、右排標點／刪除／空白／換行，頂列品牌＋字幕帶；
 * 打字區＝左上「🎙 語音」、候選列、右上循環切版面，下面是鍵。
 */
@SuppressLint("ViewConstructor")
class KeyboardView(context: Context, private val listener: Listener) : LinearLayout(context) {

    enum class Surface { VOICE, EN, HANT, HANS }

    interface Listener {
        fun onOrbTap()
        /** 長按花朵、滑到語言放開：用這個語言翻譯接下來講的話。 */
        fun onTranslatePick(target: Translation.Target)
        fun onTranslateArm()
        fun onTranslateCancel()
        fun onSurfaceChanged(surface: Surface)
        fun onCompose(key: Char)
        fun onInsert(text: String)
        fun markTarget(): MarkTarget? = null
        fun replaceMark(target: MarkTarget, symbol: String) {}
        fun onDelete()
        fun onSpace()
        fun onEnter()
        fun onPickCandidate(index: Int)
        /** 語音區右上徽章：換聽寫語言（同 iOS `languageButton` 選單）。 */
        fun onDictationLanguage(language: DictationLanguage)
        /** 候選列右端「⌄／⌃」：展開或收起整頁候選字（同 iOS `toggleCandidatePanel`）。 */
        fun onToggleCandidatePanel()
        fun onToggleHantInput()
        fun onSwitchKeyboard()
        // ── 語音模式（聽寫／Help me write／Speak to edit／Ask anything）──
        fun onVoiceModeSelected(mode: com.utuvo.type.core.VoiceMode) {}
        /** 沒有選取文字時進改寫模式：這一段 or 全部文字。 */
        fun onEditScopePicked(scope: com.utuvo.type.core.EditScope) {}
        // ── 回答卡（Ask anything）──
        fun onAnswerInsert(text: String) {}
        fun onAnswerCopy(text: String) {}
        fun onAnswerDismiss() {}
        /** 錄音中或整理中按 ✕：這一次作廢，什麼都不貼（mobile-keyboard-1）。 */
        fun onVoiceCancel() {}
        fun onOpenSettings() {}
        fun onPhoneDictation() {}
        /** 頂列「復原」：收回剛才一般聽寫／翻譯貼上的文字（delivery-learning-5）。 */
        fun onInsertUndo() {}
        /** 按住花朵不動、在花朵上放開：提示「不用按住，點一下」（mobile-keyboard-2）。 */
        fun onHoldTip() {}
        // ── 收回（手指滑開超過 20dp、或系統取消觸控時）──
        fun onUndoInsert(text: String)
        fun onUndoCompose()
        fun onUndoDelete()
        fun onKeyReleased() {}
        fun onUndoSpace()
    }

    private val dark = AppTheme.isDark(context)
    private val bg = if (dark) 0xFF0B1732.toInt() else 0xFFCDDEF9.toInt()

    private val keyBg = if (dark) 0xFF273D68.toInt() else Color.WHITE
    private val specialBg = if (dark) 0xFF192C52.toInt() else 0xFFACC6F5.toInt()
    private val ink = if (dark) Color.WHITE else 0xFF111111.toInt()
    private val ink2 = if (dark) 0xFFAAAAAA.toInt() else 0xFF344B70.toInt()
    private val accent = context.getColor(R.color.royal_blue)

    private fun dp(v: Float) = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v, resources.displayMetrics)
    private fun dpi(v: Int) = dp(v.toFloat()).toInt()

    override fun dispatchTouchEvent(event: MotionEvent): Boolean = try {
        super.dispatchTouchEvent(event)
    } finally {
        if (event.actionMasked == MotionEvent.ACTION_UP || event.actionMasked == MotionEvent.ACTION_CANCEL)
            listener.onKeyReleased()
    }

    private var surface = Surface.VOICE
    val activeSurface: Surface get() = surface
    /** 打字鍵盤增刪排序（[TypingSurfaces]）：目前啟用的、照使用者排的順序。 */
    private var enabledTyping: List<TypingSurfaces.Kind> = TypingSurfaces.DEFAULT_ORDER
    private val sideKeys = mutableMapOf<TypingSurfaces.Kind, TextView>()
    private val leftKeys = LinearLayout(context).apply { orientation = VERTICAL }
    private val rightKeys = LinearLayout(context).apply { orientation = VERTICAL }
    private val smile = TextView(context)
    private var picker: VoiceSymbolPanel? = null
    private var voiceLanguage = DictationLanguage.current(context)
    private val sideCenterYDp = 110
    private val orbSizeDp = 108
    private val actionsTopDp = if (resources.configuration.fontScale > 1.3f) 200 else 188
    private val hintTopDp = sideCenterYDp + orbSizeDp / 2 + 2
    private var hantPinyin = false
    private var enterLabel = context.getString(R.string.key_return)
    /** Shift 三態（同 iOS）：關／下一個字大寫／鎖住大寫。 */
    private enum class Shift { OFF, ONCE, LOCKED }
    private var shift = Shift.ONCE
    private var lastShiftTap = 0L
    private enum class Layer { LETTERS, NUMBERS, SYMBOLS }
    private var layer = Layer.LETTERS

    // 語音區
    private val voice = FrameLayout(context)
    private val brand = TextView(context)
    private val transcript = TextView(context)
    private val orb = OrbView(context)
    private companion object {
        const val HINT_SP = 13f
        /** 螢幕高度不到這麼多就是橫著拿的手機（平板和直拿的手機都超過）。 */
        const val SHORT_SCREEN_DP = 480
    }
    private val hint = TextView(context)
    private val settingsLink = android.widget.Button(context)
    private val phoneOnce = android.widget.Button(context)
    private var fullHint = false
    /** 提示正在用「高度不變、字縮小」的排法（[applyHintBounds]）。 */
    private var hintShrinks = false
    private val switchKey = TextView(context)
    /** 語音區右上的聽寫語言徽章（同 iOS `languageButton`）。 */
    private val langBadge = TextView(context)
    /** 錄音中／整理中的 ✕：放在徽章的位置，期間徽章藏起來（同 Typeless 與 iOS 的取消鈕）。 */
    private val cancelKey = TextView(context)
    /** 一般聽寫／翻譯貼上之後的「復原」小鈕（同 iOS 頂列的復原 chip）。 */
    private val undoChip = TextView(context)
    /** 四個語音模式的切換列（聽寫／Help me write／Speak to edit／Ask anything）。 */
    private val modeRow = LinearLayout(context)
    private val modeChips = LinkedHashMap<com.utuvo.type.core.VoiceMode, TextView>()
    /** 改寫範圍選擇（這一段／全部文字）；只有「沒有選取文字的 Speak to edit」才出現。 */
    private val scopeRow = LinearLayout(context)
    /** 回答卡（Ask anything 的結果）：可捲動的文字 ＋ 插入／複製／關閉。 */
    private val answerCard = LinearLayout(context)
    private val answerText = TextView(context)
    /** 沒做成的原因，寫在卡片裡面：不會被卡片蓋住，也不會被待機提示換掉。 */
    private val answerNote = TextView(context)
    private var answerContent = ""
    private var answerInsertBtn: TextView? = null
    private var answerCopyBtn: TextView? = null
    private var answerCloseBtn: TextView? = null

    // 長按翻譯的語言弧（要宣告在 init 之前：init 會呼叫 buildArc）
    private var topBand: View? = null
    /** 弧上要畫的目標：主 app 選的順序，來源跟聽寫語言走。換語言要重畫。 */
    private var arcTargets: List<Translation.Target> = Translation.quickPick(context)
    private val arcDots = mutableListOf<TextView>()
    private var languageMenu: android.widget.PopupWindow? = null

    /** 鍵盤收起（視窗隱藏或拆掉）時把語言選單一起關掉，不讓它殘留在下一個 app 上。 */
    override fun onWindowVisibilityChanged(visibility: Int) {
        super.onWindowVisibilityChanged(visibility)
        if (visibility != VISIBLE) { closeSymbols(); languageMenu?.dismiss(); languageMenu = null }
    }

    override fun onDetachedFromWindow() {
        languageMenu?.dismiss(); languageMenu = null
        super.onDetachedFromWindow()
    }
    private var arcVisible = false
    private var highlighted: Int? = null

    // 打字區
    private val typing = LinearLayout(context)
    private val candidateRow = LinearLayout(context)
    private val layoutKey = TextView(context)
    private val rows = LinearLayout(context)
    /** 打字區的容器：整頁候選字面板疊在鍵上面（同 iOS 蓋在 typingView 上的 CandidatePanelView）。 */
    private val typingHost = FrameLayout(context)
    private val panel = CandidatePanelView(context)
    /** 打字區最上面那排（🎙、候選列、⌄、EN／繁／简）：整頁面板要從它下面開始，候選列與 ⌃ 才點得到。 */
    private val topBar = LinearLayout(context)
    private val expandKey = TextView(context)
    private val candidateScroll = HorizontalScrollView(context)
    /** 候選列可見的格數；跟 ImeSession.keyboardCandidateLimit 一致（多出來的在整頁面板裡）。 */
    private val VISIBLE_LIMIT = 20
    private val candidateCells = mutableListOf<TextView>()
    private var lastItems: List<Item> = emptyList()
    private data class Item(val text: String, val index: Int, val lead: Boolean)
    /** 英文字母鍵 ＋ 它的小寫原字，改 Shift 時就地換標題用（不重建鍵盤，理由見 [setShift]）。 */
    private val letterKeys = mutableListOf<Pair<TextView, Char>>()
    private var shiftKeyView: TextView? = null

    init {
        orientation = VERTICAL
        setBackgroundColor(bg)
        buildVoice()
        buildTyping()
        addView(voice, LayoutParams(LayoutParams.MATCH_PARENT, dpi(actionsTopDp + 34 + 10)))
        applyModeRowVisibility()
        typingHost.addView(typing, FrameLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        typingHost.addView(panel, FrameLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        addView(typingHost, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        panel.onPick = { listener.onPickCandidate(it) }
        setExpanded(false)
        show(Surface.VOICE, false)
        // Android 15 起鍵盤視窗也是 edge-to-edge：系統會在最下面疊一條導覽列（收起鍵盤 ⌄、切換鍵盤 🌐）。
        // 不讓出這段高度，底排的鍵會被蓋住，按「拼」其實按到「收起鍵盤」（Pixel 7／Android 17 實測）。
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            setOnApplyWindowInsetsListener { _, insets ->
                val nav = insets.getInsets(WindowInsets.Type.navigationBars())
                // 橫向用過鍵盤後同時改字級又轉直向，視窗高度會停在還沒讓出導覽列的大小、最下面被切掉：下一輪再量一次。
                if (paddingBottom != nav.bottom) post { requestLayout() }
                setPadding(nav.left, 0, nav.right, nav.bottom)
                insets
            }
        }
    }

    // ── 公開 ──

    fun show(s: Surface, hantUsesPinyin: Boolean) {
        closeSymbols()
        surface = s
        hantPinyin = hantUsesPinyin
        voice.visibility = if (s == Surface.VOICE) VISIBLE else GONE
        // 語音頁與打字頁各有一顆送出鍵，只讓當前頁面提供這個無障礙名稱。
        voiceEnter?.contentDescription = enterLabel.takeIf { s == Surface.VOICE }
        typing.visibility = if (s == Surface.VOICE) GONE else VISIBLE
        hideCandidatePanel()      // 換版面時整頁候選過期（同 iOS setSurface）
        if (s != Surface.VOICE) {
            layoutKey.text = when (s) { Surface.HANT -> "繁"; Surface.HANS -> "简"; else -> "EN" }
            shift = Shift.ONCE
            layer = Layer.LETTERS
            buildRows()
        }
    }

    /**
     * 句首自動大寫（同 iOS `updateAutoCapitalization(contextBefore:)`）：游標前是空的、
     * 或剛打完 `.!?` 加空白、或換行之後 → 下一個字大寫；其他情況小寫。鎖定中的 Shift 不動。
     * 只在英文字母層有效。
     */
    fun updateAutoCapitalization(contextBefore: String?) {
        if (surface != Surface.EN || layer != Layer.LETTERS || shift == Shift.LOCKED) return
        val before = contextBefore ?: return
        val trimmed = before.trimEnd(' ', '\t')
        val start = before.isEmpty() ||
            (trimmed.lastOrNull()?.let { it in ".!?" } == true && before.last() == ' ') ||
            before.endsWith("\n")
        setShift(if (start) Shift.ONCE else Shift.OFF)
    }

    /** Shift 鍵：0.3 秒內點兩下＝大寫鎖定（同 iOS `shiftTapped`）。 */
    private fun shiftTapped() {
        val now = android.os.SystemClock.uptimeMillis()
        if (now - lastShiftTap < 300) setShift(Shift.LOCKED)
        else setShift(if (shift == Shift.OFF) Shift.ONCE else Shift.OFF)
        lastShiftTap = now
    }

    /**
     * 換 Shift 狀態只換字母的標題，**不重建整個鍵盤**（同 iOS `applyShiftLabels`）。
     * 重建會把手指底下那顆鍵換掉：Android 會對舊 view 送 ACTION_CANCEL，
     * 按下才插出來的字就沒機會收回，連左右滑切換語言也不會發生。
     */
    private fun setShift(s: Shift) {
        if (shift == s) return
        shift = s
        letterKeys.forEach { (view, base) -> view.text = if (s == Shift.OFF) base.toString() else base.uppercase() }
        shiftKeyView?.text = if (s == Shift.LOCKED) "⇪" else "⇧"
    }

    /** 鍵盤上左右滑切換：語音 → 啟用的打字鍵盤（照設定的順序）→ 語音（同 iOS `panned`）。全關＝滑了不做事。 */
    private fun swipeSurface(step: Int) {
        val next = surfaceOf(TypingSurfaces.next(kindOf(surface), enabledTyping, step))
        if (next == surface) return
        performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
        listener.onSurfaceChanged(next)
    }

    private fun kindOf(s: Surface): TypingSurfaces.Kind? = when (s) {
        Surface.VOICE -> null
        Surface.EN -> TypingSurfaces.Kind.EN
        Surface.HANT -> TypingSurfaces.Kind.HANT
        Surface.HANS -> TypingSurfaces.Kind.HANS
    }

    private fun surfaceOf(k: TypingSurfaces.Kind?): Surface = when (k) {
        null -> Surface.VOICE
        TypingSurfaces.Kind.EN -> Surface.EN
        TypingSurfaces.Kind.HANT -> Surface.HANT
        TypingSurfaces.Kind.HANS -> Surface.HANS
    }

    /** 設定頁的「打字鍵盤」：語音面左側只畫啟用的、照順序重新置中。回傳目前的面還在不在（不在＝呼叫端切回語音）。 */
    fun setEnabledTyping(list: List<TypingSurfaces.Kind>): Boolean {
        if (enabledTyping != list || leftKeys.childCount == 0) {
            enabledTyping = list.toList()
            val keys = list.mapNotNull { sideKeys[it] }
            leftKeys.removeAllViews()
            val all = keys.take(1) + smile + keys.drop(1)
            all.chunked(2).forEach { keyRow(leftKeys, it) }
        }
        return kindOf(surface)?.let { it in list } ?: true
    }

    /**
     * 不是按鍵的區域（空白處、頂列、語音區）也認左右滑：水平位移 > 70dp 且大於垂直 2 倍才切換，
     * 打字時手指的小幅移動不算。候選列捲動條（HorizontalScrollView）不掛：捲動優先。
     */
    private fun attachSwipe(view: View) {
        var downX = 0f
        var downY = 0f
        var done = false
        view.setOnTouchListener { _, e ->
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> { downX = e.rawX; downY = e.rawY; done = false }
                MotionEvent.ACTION_MOVE, MotionEvent.ACTION_UP -> {
                    val dx = e.rawX - downX
                    val dy = e.rawY - downY
                    if (!done && abs(dx) > dp(KeyFeedback.SWIPE_DP) && abs(dx) > abs(dy) * KeyFeedback.SWIPE_RATIO) {
                        done = true
                        swipeSurface(if (dx < 0) 1 else -1)
                    }
                }
            }
            // 按下時一定要回 true：回 false 的話系統不會再送 MOVE／UP 過來，空白處的左右滑永遠不會成立
            // （11-15 模擬器實測：語音區、頂列滑了都沒反應；按鍵上的滑動走 KeyFeedback，所以一直沒發現）。
            // 只有沒被子 view 接走的觸控才會到這裡，按鈕自己的點擊不受影響。
            e.actionMasked == MotionEvent.ACTION_DOWN
        }
    }

    /**
     * 候選列：`conversion`＝整串最佳轉換（第 0 格），`candidates`＝句首候選（同 iOS `show(preedit:candidates:)`）。
     * 每按一鍵都會叫；格子是重用的，只換標題與索引，不每次拆掉重建（打字會頓）。
     */
    fun showCandidates(conversion: String, candidates: List<String>) {
        setExpandable(!conversion.isEmpty() && candidates.isNotEmpty())
        if (conversion.isEmpty()) {
            if (lastItems.isEmpty()) return
            applyItems(emptyList())
            return
        }
        val wanted = ArrayList<Item>(VISIBLE_LIMIT + 1)
        wanted.add(Item(conversion, -1, lead = true))
        for (i in candidates.take(VISIBLE_LIMIT).indices) {
            val c = candidates[i]
            if (c != conversion) wanted.add(Item(c, i, lead = false))
        }
        applyItems(wanted)
    }

    /** 沒有組字時的建議（聯想詞、英文補完）：沒有「整串」那一格，點第 i 格回 `onPickCandidate(i)`。空陣列＝收起來。 */
    fun showSuggestions(items: List<String>) {
        setExpandable(false)
        applyItems(items.take(VISIBLE_LIMIT).mapIndexed { i, s -> Item(s, i, lead = false) })
    }

    /** 展開中顯示「⌃」（點了收起），收起時顯示「⌄」。 */
    fun setExpanded(on: Boolean) {
        expandKey.text = if (on) "⌃" else "⌄"
        expandKey.contentDescription = context.getString(
            if (on) R.string.key_fewer_candidates else R.string.key_more_candidates)
    }

    /** 整頁候選字目前是不是展開的。 */
    fun isCandidatePanelVisible(): Boolean = panel.visibility == VISIBLE

    /** 組字一變（打字、選字、刪字）整頁候選就過期了：收起來，候選列回到一般的前 20 個。 */
    fun hideCandidatePanel() {
        if (panel.visibility != VISIBLE) return
        panel.visibility = GONE
        setExpanded(false)
    }

    /**
     * 展開整頁候選字；候選列同時換成同一份清單的前段（組字整串＋`items`），兩邊的索引才對得到同一個候選。
     * 以前把 `items[0]` 當成整串那一格：`items[1]` 的索引變成 0，點第二個會送出第一個（review 抓到）。
     */
    fun showCandidatePanel(conversion: String, items: List<String>) {
        if (items.isEmpty()) return
        showCandidates(conversion, items)
        panel.show(items)
        // 同 iOS：面板只蓋按鍵，不蓋候選列。以前 MATCH_PARENT 蓋住整個打字區，
        // 候選列看得到但點下去是面板的格子（點「时」送出「试」），⌃ 也按不到、收不回來。
        // 高度也要釘死成按鍵區的高度：MATCH_PARENT 在 WRAP_CONTENT 的容器裡會被候選字撐高，整個鍵盤跟著變高。
        (panel.layoutParams as FrameLayout.LayoutParams).let { lp ->
            val below = topBar.height
            val height = (typing.height - below).coerceAtLeast(0)
            if (lp.topMargin != below || lp.height != height) { lp.topMargin = below; lp.height = height; panel.layoutParams = lp }
        }
        panel.visibility = VISIBLE
        setExpanded(true)
    }

    private fun setExpandable(on: Boolean) {
        if (expandKey.visibility == (if (on) VISIBLE else GONE)) return
        expandKey.visibility = if (on) VISIBLE else GONE
    }

    private fun applyItems(wanted: List<Item>) {
        if (wanted == lastItems) return
        lastItems = wanted
        candidateScroll.scrollTo(0, 0)
        while (candidateCells.size < wanted.size) {
            val cell = candidateCell()
            candidateRow.addView(cell, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dpi(40)))
            candidateCells.add(cell)
        }
        for (position in candidateCells.indices) {
            val cell = candidateCells[position]
            if (position < wanted.size) {
                val item = wanted[position]
                cell.visibility = VISIBLE
                cell.tag = item.index                       // 動作讀當下的 tag，不是建立時的 index
                if (cell.text != item.text) cell.text = item.text
                cell.setTextSize(android.util.TypedValue.COMPLEX_UNIT_SP, if (item.lead) 19f else 20f)
                cell.setTextColor(if (item.lead) accent else ink)
                cell.setTypeface(if (item.lead) Typeface.DEFAULT_BOLD else Typeface.DEFAULT)
            } else {
                cell.visibility = GONE
            }
        }
    }

    fun setEnterLabel(label: String) {
        enterLabel = label
        if (surface != Surface.VOICE) buildRows()
        voiceEnter?.apply {
            text = label
            contentDescription = label.takeIf { surface == Surface.VOICE }
        }
    }

    fun showSwitchKey(show: Boolean) { switchKey.visibility = if (show) VISIBLE else GONE }

    fun setHint(text: String, error: Boolean, offerSettings: Boolean = false, offerPhone: Boolean = false) {
        hint.text = text
        hint.setTextColor(if (error) (if (dark) 0xFFFF9A92.toInt() else 0xFFAE2828.toInt()) else ink2)
        settingsLink.visibility = if (offerSettings) VISIBLE else GONE
        phoneOnce.visibility = if (offerSettings && offerPhone) VISIBLE else GONE
        langBadge.visibility = if (phoneOnce.visibility == VISIBLE || isCancelVisible()) GONE else VISIBLE
        brand.visibility = if (!offerSettings && transcript.visibility != VISIBLE) VISIBLE else GONE
        // 卡片和選取範圍會暫時縮回提示列。連續兩個錯誤也要按現在的版面重算。
        fullHint = error
        if (!isAnswerCardVisible()) applyModeRowVisibility()
    }

    fun recordingHintText() = hint.text.toString()

    /** 整個鍵盤在畫面上還不夠，必須同時看得到辨識去向和取消鍵。 */
    fun recordingControlsVisible(): Boolean {
        fun shown(v: View): Boolean {
            val rect = android.graphics.Rect()
            return v.isShown && v.alpha > 0f && v.getGlobalVisibleRect(rect) && rect.width() > 0 && rect.height() > 0
        }
        return surface == Surface.VOICE && picker == null && shown(voice) && shown(hint) && shown(cancelKey) &&
            hint.text.isNotBlank() && !isAnswerCardVisible()
    }

    // 在可見鍵盤上錄音或剛輸入尚未選字時，避免換到外螢幕的瞬間自動休眠。
    // 不取得喚醒鎖，不喚醒已鎖的手機，電源鍵、隱藏和離開欄位仍照常停止。
    private val endTyping = Runnable { keepScreenOn = orb.listening }

    fun holdCompositionUntil(deadline: Long) {
        removeCallbacks(endTyping)
        val remaining = deadline - android.os.SystemClock.uptimeMillis()
        keepScreenOn = orb.listening || remaining > 0
        if (remaining > 0) postDelayed(endTyping, remaining)
    }

    fun setListening(on: Boolean) {
        removeCallbacks(endTyping)
        keepScreenOn = on
        if (on) {
            closeSymbols()
            if (settingsLink.visibility == VISIBLE || fullHint) setHint(context.getString(R.string.hint_idle), false)
        }
        orb.listening = on
        applyModeRowVisibility()
    }

    /**
     * ✕ 鍵：錄音中與整理中顯示，期間把聽寫語言徽章藏起來（✕ 就放在徽章的位置）。
     * 復原小鈕跟 ✕ 不會同時出現：開始錄音時復原就作廢了。
     */
    fun setCancelVisible(on: Boolean) {
        cancelKey.visibility = if (on) VISIBLE else GONE
        langBadge.visibility = if (on || phoneOnce.visibility == VISIBLE) GONE else VISIBLE
        if (on) { closeSymbols(); undoChip.visibility = GONE }
    }

    fun isCancelVisible(): Boolean = cancelKey.visibility == VISIBLE

    /** 一般聽寫／翻譯剛貼上：頂列出現「復原」；錄音中（✕ 在）不顯示。 */
    fun showInsertUndo(on: Boolean) {
        undoChip.visibility = if (on && cancelKey.visibility != VISIBLE) VISIBLE else GONE
    }

    fun isInsertUndoVisible(): Boolean = undoChip.visibility == VISIBLE

    /** 說出要怎麼改：花朵轉薰衣草（同 iOS `micButton.setTint(edit:)`）。 */
    fun setEditMode(on: Boolean) { orb.editPalette = on }

    fun setLevel(rmsDb: Float) { orb.receiveLevel((rmsDb + 1f) / 10f) }
    fun setCloudLevel(energy: Float) { orb.receiveLevel(energy) }

    /** 字幕帶：有字就顯示逐字稿、沒字就回到品牌。 */
    fun showTranscript(text: String) {
        transcript.text = text
        transcript.visibility = if (text.isEmpty()) GONE else VISIBLE
        brand.visibility = if (text.isEmpty() && settingsLink.visibility != VISIBLE) VISIBLE else GONE
    }

    // ── 語音模式切換列 ──

    private fun modeChip(mode: com.utuvo.type.core.VoiceMode): TextView {
        val label = when (mode) {
            com.utuvo.type.core.VoiceMode.DICTATE -> context.getString(R.string.voice_mode_dictate)
            com.utuvo.type.core.VoiceMode.HELP_WRITE -> context.getString(R.string.voice_mode_help_write)
            com.utuvo.type.core.VoiceMode.SPEAK_TO_EDIT -> context.getString(R.string.voice_mode_speak_to_edit)
            com.utuvo.type.core.VoiceMode.ASK_ANYTHING -> context.getString(R.string.voice_mode_ask_anything)
        }
        return TextView(context).apply {
            text = label
            gravity = Gravity.CENTER
            maxLines = 1   // 不用isSingleLine：那樣系統不會照寬度縮字
            typeface = Typeface.DEFAULT_BOLD
            shrinkToFit(9, 12f)
            val pad = dpi(8)
            setPadding(pad, 0, pad, 0)
            contentDescription = label
            setOnClickListener {
                KeyFeedback.attach(this, KeyFeedback.Kind.SPECIAL)
                listener.onVoiceModeSelected(mode)
            }
        }
    }

    private fun buildModeRow() {
        modeRow.gravity = Gravity.CENTER
        for (mode in com.utuvo.type.core.VoiceMode.entries) {
            val chip = modeChip(mode)
            modeChips[mode] = chip
            val lp = LinearLayout.LayoutParams(0, LayoutParams.MATCH_PARENT, 1f).apply {
                leftMargin = dpi(3); rightMargin = dpi(3)
            }
            modeRow.addView(chip, lp)
        }
        modeRow.visibility = VISIBLE
        setVoiceMode(com.utuvo.type.core.VoiceMode.DICTATE)
    }

    /**
     * 目前選的語音模式（決定花朵顏色、提示、接下來送到模型的是哪一種）。
     * 鍵盤只是畫出來，選取邏輯在 [com.utuvo.type.core.VoiceMode]。
     */
    fun setVoiceMode(mode: com.utuvo.type.core.VoiceMode) {
        for ((m, chip) in modeChips) {
            val on = m == mode
            chip.background = roundedRect(
                if (on) accent else (if (dark) 0xFF192C52.toInt() else 0xFFEAF1FF.toInt()),
                dpi(8)
            )
            chip.setTextColor(if (on) Color.WHITE else ink2)
        }
        orb.editPalette = mode != com.utuvo.type.core.VoiceMode.DICTATE
    }

    /** 模式列「應該」顯示嗎（不含錄音中暫時藏起來）。 */
    private var modeRowWanted = true

    fun showModeRow(show: Boolean) {
        modeRowWanted = show
        if (show) { setAnswerCardShown(false); scopeRow.visibility = GONE }
        applyModeRowVisibility()
    }

    /**
     * 錄音中藏起模式列（講到一半不會換模式），提示放寬到整列、不限行數並撐開語音區高度，
     * 讓 320dp 寬度與 200% 字級下也能完整看見音訊去向；閒置時維持原本 200dp 與 232dp 高度，不改變一般畫面任何像素。
     */
    private fun applyModeRowVisibility() {
        val listening = orb.listening
        val show = modeRowWanted && !listening && !fullHint && scopeRow.visibility != VISIBLE
        modeRow.visibility = if (show) VISIBLE else GONE
        hint.maxLines = if (show) 1 else Int.MAX_VALUE
        hint.ellipsize = null
        applyHintBounds(expanded = listening || fullHint)
    }

    /**
     * 橫著拿的手機畫面很矮，語音區一長高，上面的打字欄位就被擠出去。
     * 那時高度不動，改把字縮到放得下，最小不低於系統字 100% 時的大小。
     */
    private fun applyHintBounds(expanded: Boolean) {
        val baseHeight = dpi(actionsTopDp + 34 + 10)
        val shrink = expanded && resources.configuration.screenHeightDp < SHORT_SCREEN_DP
        val grow = expanded && !shrink
        val autoSize = !grow
        if (autoSize != hintShrinks) {
            hintShrinks = autoSize
            if (autoSize) hint.shrinkToFit(10, HINT_SP)
            else {
                hint.setAutoSizeTextTypeWithDefaults(TextView.AUTO_SIZE_TEXT_TYPE_NONE)
                hint.textSize = HINT_SP
            }
        }
        (hint.layoutParams as? FrameLayout.LayoutParams)?.let { lp ->
            val wantedWidth = if (expanded) LayoutParams.MATCH_PARENT else dpi(200)
            val wantedHeight = when {
                shrink -> baseHeight - lp.topMargin - dpi(4)
                grow -> LayoutParams.WRAP_CONTENT
                else -> dpi(actionsTopDp - hintTopDp)
            }
            val wantedSide = if (expanded) dpi(12) else 0
            val wantedBottom = if (grow) dpi(10) else 0
            if (lp.width != wantedWidth || lp.height != wantedHeight || lp.leftMargin != wantedSide ||
                lp.rightMargin != wantedSide || lp.bottomMargin != wantedBottom) {
                lp.width = wantedWidth
                lp.height = wantedHeight
                lp.leftMargin = wantedSide
                lp.rightMargin = wantedSide
                lp.bottomMargin = wantedBottom
                hint.layoutParams = lp
            }
        }
        val wantedMin = if (grow) baseHeight else 0
        if (voice.minimumHeight != wantedMin) voice.minimumHeight = wantedMin
        (voice.layoutParams as? LayoutParams)?.let { vp ->
            val wantedHeight = if (grow) LayoutParams.WRAP_CONTENT else baseHeight
            if (vp.height != wantedHeight) {
                vp.height = wantedHeight
                voice.layoutParams = vp
            }
        }
    }

    // ── 改寫範圍選擇（這一段／全部文字）──

    private fun scopeButton(label: String, scope: com.utuvo.type.core.EditScope): TextView =
        TextView(context).apply {
            text = label
            maxLines = 1
            shrinkToFit(10, 13f)
            gravity = Gravity.CENTER
            typeface = Typeface.DEFAULT_BOLD
            setTextColor(ink)
            background = roundedRect(if (dark) 0xFF273D68.toInt() else Color.WHITE, dpi(10))
            contentDescription = label
            val pad = dpi(10)
            setPadding(pad, 0, pad, 0)
            setOnClickListener { listener.onEditScopePicked(scope) }
        }

    private fun buildScopeRow() {
        scopeRow.gravity = Gravity.CENTER_VERTICAL
        val inner = LinearLayout(context).apply { gravity = Gravity.CENTER }
        inner.addView(scopeButton(context.getString(R.string.edit_scope_paragraph), com.utuvo.type.core.EditScope.PARAGRAPH),
            LinearLayout.LayoutParams(0, LayoutParams.MATCH_PARENT, 1f).apply { rightMargin = dpi(6) })
        inner.addView(scopeButton(context.getString(R.string.edit_scope_all), com.utuvo.type.core.EditScope.ALL),
            LinearLayout.LayoutParams(0, LayoutParams.MATCH_PARENT, 1f))
        scopeRow.addView(inner, LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        scopeRow.visibility = GONE
    }

    /**
     * 顯示範圍選擇。[allAvailable] 為 false 代表拿不到完整文字
     * （[android.view.inputmethod.ExtractedText] 為 null 或被截斷），「全部文字」就不給。
     */
    fun showScopePicker(allAvailable: Boolean) {
        setAnswerCardShown(false)
        modeRow.visibility = GONE; applyHintBounds(expanded = false)
        val inner = scopeRow.getChildAt(0) as? LinearLayout ?: return
        val paragraph = inner.getChildAt(0) ?: return
        val all = inner.getChildAt(1) ?: return
        all.visibility = if (allAvailable) VISIBLE else GONE
        // 拿不到完整文字就只剩一個選擇，讓它佔滿整列（不要留半列空白）
        paragraph.layoutParams = LinearLayout.LayoutParams(
            0, LayoutParams.MATCH_PARENT, 1f
        ).apply { if (allAvailable) rightMargin = dpi(6) }
        scopeRow.visibility = VISIBLE
    }

    fun hideScopePicker() {
        scopeRow.visibility = GONE
        applyModeRowVisibility()
    }

    /** 範圍選擇是不是正顯示（花朵在這個狀態下是「取消」，不是「開始錄音」）。 */
    fun isScopePickerVisible(): Boolean = scopeRow.visibility == VISIBLE

    // ── 回答卡（Ask anything）──

    private fun answerButton(label: String, desc: String, onClick: () -> Unit): TextView =
        TextView(context).apply {
            text = label
            maxLines = 1
            shrinkToFit(10, 13f)
            gravity = Gravity.CENTER
            typeface = Typeface.DEFAULT_BOLD
            setTextColor(ink)
            background = roundedRect(if (dark) 0xFF273D68.toInt() else Color.WHITE, dpi(10))
            contentDescription = desc
            val pad = dpi(10)
            setPadding(pad, 0, pad, 0)
            setOnClickListener { onClick() }
        }

    /** 字平常是[normalSp]，放不下就縮，最小[smallestDp]。上限一定要比下限大，不然系統會丟例外：字級調到0.75時，13sp比10dp還小。 */
    private fun TextView.shrinkToFit(smallestDp: Int, normalSp: Float) {
        val smallest = dpi(smallestDp)
        val normal = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, normalSp, resources.displayMetrics).toInt()
        setAutoSizeTextTypeUniformWithConfiguration(smallest, maxOf(normal, smallest + 1), 1, TypedValue.COMPLEX_UNIT_PX)
    }

    private fun buildAnswerCard() {
        answerCard.orientation = VERTICAL
        answerCard.setBackgroundColor(if (dark) 0xFF14233C.toInt() else 0xFFF7F8FA.toInt())
        answerNote.apply {
            setTextColor(if (dark) 0xFFFF8A80.toInt() else 0xFFD32F2F.toInt())
            gravity = Gravity.CENTER_VERTICAL
            // 高度固定、字自己縮到放得下：系統字放到最大時，下面還留得住講過的話和按鈕。
            shrinkToFit(10, 13f)
            visibility = GONE
        }
        answerCard.addView(answerNote, LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, dpi(40)).apply {
            setMargins(dpi(10), dpi(4), dpi(10), 0)
        })
        answerText.apply {
            setTextColor(ink)
            textSize = 14f
            contentDescription = context.getString(R.string.answer_card)
        }
        // 字放大或內容很長時捲動看，不會切掉半行、也不會把原因或按鈕擠出去。
        answerCard.addView(android.widget.ScrollView(context).apply { addView(answerText) },
            LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, 0, 1f).apply { setMargins(dpi(10), dpi(6), dpi(10), 0) })
        val buttons = LinearLayout(context).apply { gravity = Gravity.CENTER_VERTICAL }
        answerInsertBtn = answerButton(context.getString(R.string.answer_insert), context.getString(R.string.answer_insert)) {
            listener.onAnswerInsert(answerContent)
        }.also { buttons.addView(it, LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f)) }
        answerCopyBtn = answerButton(context.getString(R.string.answer_copy), context.getString(R.string.answer_copy)) {
            listener.onAnswerCopy(answerContent)
        }.also { buttons.addView(it, LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f)) }
        answerCloseBtn = answerButton(context.getString(R.string.answer_close), context.getString(R.string.answer_close)) {
            listener.onAnswerDismiss()
        }.also { buttons.addView(it, LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f)) }
        answerCard.addView(buttons, LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply {
            setMargins(dpi(10), dpi(6), dpi(10), dpi(6))
        })
        setAnswerCardShown(false)
        // 點卡片上的字不能穿過去按到底下的花朵（會在卡片蓋著的時候開始錄音）；左右滑照樣換版面。
        attachSwipe(answerCard)
    }

    /** 卡片蓋住花朵和下面的提示，所以提示一起藏起來；要說的話放在卡片裡（[answerNote]）。 */
    private fun setAnswerCardShown(on: Boolean) {
        answerCard.visibility = if (on) VISIBLE else GONE
        hint.visibility = if (on) INVISIBLE else VISIBLE
    }

    private fun setAnswer(text: String, note: String?) {
        answerContent = text
        answerText.text = text
        (answerText.parent as? android.widget.ScrollView)?.scrollTo(0, 0)
        answerNote.text = note
        answerNote.visibility = if (note == null) GONE else VISIBLE
    }

    /**
     * 顯示回答卡（Ask anything 的結果；沒做成時是使用者講過的話，[note]＝原因）。比較長的內容可以捲動。
     * 顯示回答卡時把模式切換列收起來，兩個面板不會疊在一起。
     */
    fun showAnswerCard(text: String, note: String? = null) {
        closeSymbols()
        setAnswer(text, note)
        resetAnswerButtons()
        modeRow.visibility = GONE; applyHintBounds(expanded = false)
        scopeRow.visibility = GONE
        setAnswerCardShown(true)
    }

    /**
     * 顯示「已寫好／已改好」的卡片，只留「復原」與「關閉」。
     * 幫我寫與改寫都已經把文字插進欄位了，這裡唯一的用途就是讓使用者收回去。
     */
    fun showUndoCard(text: String) {
        closeSymbols()
        setAnswer(text, note = null)
        answerInsertBtn?.visibility = GONE
        // 「複製」這個位置改成「復原」：空字串代表復原，不是插入
        labelAnswerButton(answerCopyBtn, R.string.answer_undo) { listener.onAnswerInsert("") }
        labelAnswerButton(answerCloseBtn, R.string.answer_close) { listener.onAnswerDismiss() }
        modeRow.visibility = GONE; applyHintBounds(expanded = false)
        scopeRow.visibility = GONE
        setAnswerCardShown(true)
    }

    /** 從「復原卡」回到一般回答卡的按鈕設定（同一組元件會被重複使用）。 */
    private fun resetAnswerButtons() {
        answerInsertBtn?.visibility = VISIBLE
        labelAnswerButton(answerInsertBtn, R.string.answer_insert) { listener.onAnswerInsert(answerContent) }
        labelAnswerButton(answerCopyBtn, R.string.answer_copy) { listener.onAnswerCopy(answerContent) }
        labelAnswerButton(answerCloseBtn, R.string.answer_close) { listener.onAnswerDismiss() }
    }

    private fun labelAnswerButton(button: TextView?, labelRes: Int, onClick: () -> Unit) {
        button ?: return
        button.visibility = VISIBLE
        val label = context.getString(labelRes)
        button.text = label
        button.contentDescription = label
        button.setOnClickListener { onClick() }
    }

    /** 複製好了：直接標在按鈕上，原因那一行留著。 */
    fun markAnswerCopied() {
        answerCopyBtn?.apply {
            text = "✓ " + context.getString(R.string.answer_copy)
            contentDescription = context.getString(R.string.answer_copied)
        }
    }

    fun hideAnswerCard() {
        setAnswerCardShown(false)
        answerContent = ""
        resetAnswerButtons()
        applyModeRowVisibility()
    }

    fun isAnswerCardVisible(): Boolean = answerCard.visibility == VISIBLE

    // ── 語音區 ──

    private var voiceEnter: TextView? = null

    private fun buildVoice() {
        val top = LinearLayout(context).apply { gravity = Gravity.CENTER_VERTICAL }
        brand.apply {
            text = context.getString(R.string.app_name)
            maxLines = 1; ellipsize = android.text.TextUtils.TruncateAt.END; gravity = Gravity.CENTER_VERTICAL
            setTextColor(ink); typeface = Typeface.DEFAULT_BOLD
            shrinkToFit(10, 17f)
            val icon = context.getDrawable(R.mipmap.ic_launcher)?.apply { setBounds(0, 0, dpi(28), dpi(28)) }
            setCompoundDrawables(icon, null, null, null)
            compoundDrawablePadding = dpi(8)
        }
        transcript.apply {
            setTextColor(ink); textSize = 15f; maxLines = 1
            ellipsize = android.text.TextUtils.TruncateAt.START
            visibility = GONE
        }
        settingsLink.apply {
            text = context.getString(R.string.keyboard_open_settings)
            fitLabel()
            setTextColor(Color.WHITE)
            setTypeface(Typeface.DEFAULT_BOLD)
            background = roundedRect(accent, dpi(10))
            setPadding(dpi(8), 0, dpi(8), 0)
            setOnClickListener { listener.onOpenSettings() }
            visibility = GONE
        }
        phoneOnce.apply {
            text = context.getString(R.string.keyboard_phone_once)
            isAllCaps = false; maxLines = 2; minWidth = 0
            setHorizontallyScrolling(false)
            includeFontPadding = false
            gravity = Gravity.CENTER
            shrinkToFit(11, 14f)
            setTextColor(accent)
            background = roundedRect(if (dark) 0xFF192C52.toInt() else 0xFFEAF1FF.toInt(), dpi(10))
            setPadding(dpi(3), 0, dpi(3), 0)
            setOnClickListener { if (isShown && !orb.listening) listener.onPhoneDictation() }
            visibility = GONE
        }
        top.addView(settingsLink, LinearLayout.LayoutParams(0, LayoutParams.MATCH_PARENT, 1f).apply { rightMargin = dpi(8) })
        top.addView(phoneOnce, LinearLayout.LayoutParams(0, LayoutParams.MATCH_PARENT, 1.1f))
        top.addView(brand, LinearLayout.LayoutParams(0, LayoutParams.MATCH_PARENT, 1f))
        top.addView(transcript, LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
        // 聽寫語言徽章（同 iOS 右上）：09-29 真機回報徽章會被擠成直排兩行、按鈕變高。
        // 一律單行、固定寬度（照字量出來），左邊的 brand／transcript 先讓寬度。
        langBadge.apply {
            gravity = Gravity.CENTER
            maxLines = 1
            isSingleLine = true
            includeFontPadding = false
            isFallbackLineSpacing = false
            setTextColor(ink); textSize = 13f; typeface = Typeface.DEFAULT_BOLD
            background = roundedRect(if (dark) 0xFF192C52.toInt() else 0xFFEAF1FF.toInt(), dpi(8))
            contentDescription = context.getString(R.string.key_dictation_language)
        }
        undoChip.apply {
            text = context.getString(R.string.answer_undo)
            gravity = Gravity.CENTER
            maxLines = 1
            isSingleLine = true
            includeFontPadding = false; isFallbackLineSpacing = false   // 中文的行高比較高，字級2.0時「復原」下緣會被切
            setTextColor(accent); textSize = 13f; typeface = Typeface.DEFAULT_BOLD
            background = roundedRect(if (dark) 0xFF192C52.toInt() else 0xFFEAF1FF.toInt(), dpi(8))
            setPadding(dpi(12), 0, dpi(12), 0)
            contentDescription = context.getString(R.string.undo_insert_desc)
            visibility = GONE
            KeyFeedback.attach(this, KeyFeedback.Kind.SPECIAL)
            setOnClickListener { listener.onInsertUndo() }
        }
        top.addView(undoChip, LinearLayout.LayoutParams(LayoutParams.WRAP_CONTENT, dpi(30)).apply { rightMargin = dpi(6) })
        val badgeLp = LinearLayout.LayoutParams(dpi(52), dpi(30)).apply { rightMargin = dpi(6) }
        top.addView(langBadge, badgeLp)
        setLanguageBadge(DictationLanguage.current(context))
        langBadge.setOnClickListener { showLanguageMenu() }
        cancelKey.apply {
            text = "✕"
            gravity = Gravity.CENTER
            setTextColor(ink); textSize = 15f; typeface = Typeface.DEFAULT_BOLD
            background = roundedRect(if (dark) 0xFF192C52.toInt() else 0xFFEAF1FF.toInt(), dpi(8))
            contentDescription = context.getString(R.string.key_cancel_voice)
            visibility = GONE
            KeyFeedback.attach(this, KeyFeedback.Kind.SPECIAL)
            setOnClickListener { listener.onVoiceCancel() }
        }
        top.addView(cancelKey, LinearLayout.LayoutParams(dpi(52), dpi(30)).apply { rightMargin = dpi(6) })
        switchKey.apply {
            text = "🌐"; gravity = Gravity.CENTER; maxLines = 1; shrinkToFit(10, 18f)
            setOnClickListener { listener.onSwitchKeyboard() }
            contentDescription = context.getString(R.string.key_switch)
        }
        top.addView(switchKey, LinearLayout.LayoutParams(dpi(40), dpi(36)))
        voice.addView(top, FrameLayout.LayoutParams(LayoutParams.MATCH_PARENT, dpi(44)).apply {
            leftMargin = dpi(16); rightMargin = dpi(16); topMargin = dpi(6)
        })

        KeyFeedback.attach(orb, KeyFeedback.Kind.SPECIAL)
        orb.setOnClickListener { listener.onOrbTap() }
        // 長按＝翻譯（同 iOS）：按住出現弧形語言點，滑到語言放開就開始錄；放開在弧以外取消。
        // mobile-keyboard-2：不預選任何一顆。以前一長按就亮中間那顆、提示寫「再點一下完成，翻成X」，
        // 習慣「按住說話」的人會以為正在錄音（其實放開才開始）。
        orb.setOnLongClickListener {
            if (orb.listening) return@setOnLongClickListener false
            it.performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
            setArcVisible(true)
            listener.onTranslateArm()
            true
        }
        var orbDownX = 0f
        var orbDownY = 0f
        var orbSwiped = false
        orb.setOnTouchListener { v, e ->
            if (!arcVisible) {
                // 花朵上左右滑一樣切換版面（同 iOS：整個鍵盤都有 pan 手勢）；認到滑動就吃掉這次觸控，不會順手觸發點擊。
                return@setOnTouchListener when (e.actionMasked) {
                    MotionEvent.ACTION_DOWN -> { orbDownX = e.rawX; orbDownY = e.rawY; orbSwiped = false; false }
                    MotionEvent.ACTION_MOVE, MotionEvent.ACTION_UP -> {
                        val dx = e.rawX - orbDownX
                        val dy = e.rawY - orbDownY
                        val isSwipe = abs(dx) > dp(KeyFeedback.SWIPE_DP) && abs(dx) > abs(dy) * KeyFeedback.SWIPE_RATIO
                        if (!orbSwiped && isSwipe) { orbSwiped = true; swipeSurface(if (dx < 0) 1 else -1); true }
                        else orbSwiped
                    }
                    else -> orbSwiped
                }
            }
            when (e.actionMasked) {
                MotionEvent.ACTION_MOVE -> highlight(nearestDot(e.rawX, e.rawY))
                MotionEvent.ACTION_UP -> {
                    val nearest = nearestDot(e.rawX, e.rawY)
                    val onOrb = fingerOnOrb(e.rawX, e.rawY)
                    endArc(v)
                    when {
                        nearest == null -> {
                            listener.onTranslateCancel()
                            // 按住不動、在花朵上放開＝以為要按住說話：告訴他點一下就好（拖到空白處放開維持一般取消）。
                            if (com.utuvo.type.core.ArcPick.showsHoldTip(null, onOrb, e.eventTime - e.downTime)) {
                                v.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                                listener.onHoldTip()
                            }
                        }
                        nearest == arcTargets.size -> {
                            v.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                            showAddLanguageMenu()
                        }
                        else -> {
                            val picked = arcTargets.getOrNull(nearest)
                            if (picked != null) {
                                v.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                                listener.onTranslatePick(picked)
                            } else listener.onTranslateCancel()
                        }
                    }
                }
                MotionEvent.ACTION_CANCEL -> { endArc(v); listener.onTranslateCancel() }
            }

            true
        }
        orb.contentDescription = context.getString(R.string.orb)
        voice.addView(orb, FrameLayout.LayoutParams(dpi(orbSizeDp), dpi(orbSizeDp), Gravity.CENTER_HORIZONTAL).apply { topMargin = dpi(sideCenterYDp - orbSizeDp / 2) })
        buildArc()
        topBand = top

        hint.apply {
            text = context.getString(R.string.hint_idle); textSize = HINT_SP; setTextColor(ink2); gravity = Gravity.CENTER
            includeFontPadding = false; isFallbackLineSpacing = false
        }
        voice.addView(hint, FrameLayout.LayoutParams(LayoutParams.MATCH_PARENT, dpi(actionsTopDp - hintTopDp)).apply {
            gravity = Gravity.CENTER_HORIZONTAL; topMargin = dpi(hintTopDp)
        })

        // 三個面板共用同一個位置，任一時間只有一個可見：模式列／範圍選擇／回答卡。
        buildModeRow()
        voice.addView(modeRow, FrameLayout.LayoutParams(LayoutParams.MATCH_PARENT, dpi(34)).apply {
            leftMargin = dpi(16); rightMargin = dpi(16); topMargin = dpi(actionsTopDp)
        })

        buildScopeRow()
        voice.addView(scopeRow, FrameLayout.LayoutParams(LayoutParams.MATCH_PARENT, dpi(34)).apply {
            leftMargin = dpi(16); rightMargin = dpi(16); topMargin = dpi(actionsTopDp)
        })

        // 回答卡蓋住花朵那一整塊：結果比花朵重要，看得到回答才需要再按一次花朵。
        // 底部停在212dp：再往下，按鈕會跟系統的「收起鍵盤」「切換鍵盤」疊在一起。
        buildAnswerCard()
        voice.addView(answerCard, FrameLayout.LayoutParams(LayoutParams.MATCH_PARENT, dpi(160)).apply {
            leftMargin = dpi(12); rightMargin = dpi(12); topMargin = dpi(52)
        })

        fun side(label: String, desc: String = label, key: TextView = TextView(context)) = key.apply {
            text = label
            gravity = Gravity.CENTER
            maxLines = 1
            setHorizontallyScrolling(false)
            shrinkToFit(9, 16f)
            setPadding(dpi(2), 0, dpi(2), 0)
            setTextColor(ink)
            typeface = Typeface.DEFAULT_BOLD
            background = keyShape(keyBg)
            contentDescription = desc
        }
        fun typingKey(kind: TypingSurfaces.Kind, label: String, description: Int) {
            sideKeys[kind] = side(label, context.getString(description)).also {
                KeyFeedback.bindReleaseKey(it, KeyFeedback.Kind.SPECIAL) { listener.onSurfaceChanged(surfaceOf(kind)) }
            }
        }
        typingKey(TypingSurfaces.Kind.EN, "EN", R.string.kb_english)
        typingKey(TypingSurfaces.Kind.HANT, "繁", R.string.kb_hant)
        typingKey(TypingSurfaces.Kind.HANS, "简", R.string.kb_hans)
        side("☺︎", "Emoji", smile)
        smile.setAutoSizeTextTypeUniformWithConfiguration(16, 27, 1, TypedValue.COMPLEX_UNIT_DIP)
        KeyFeedback.bindReleaseKey(smile, KeyFeedback.Kind.SPECIAL) { openSymbols(true) }
        setEnabledTyping(enabledTyping)
        val marks = side(context.getString(R.string.voice_marks), context.getString(R.string.voice_punctuation))
        KeyFeedback.bindReleaseKey(marks, KeyFeedback.Kind.SPECIAL) { openSymbols(false) }
        val delete = side("⌫", context.getString(R.string.key_delete))
        delete.setAutoSizeTextTypeUniformWithConfiguration(14, 24, 1, TypedValue.COMPLEX_UNIT_DIP)
        KeyFeedback.bindRepeatKey(delete, KeyFeedback.Kind.SPECIAL, 80L,
            onUndo = listener::onUndoDelete, onSwipe = ::swipeSurface, action = listener::onDelete)
        val space = side(context.getString(R.string.key_space))
        KeyFeedback.bindUndoKey(space, KeyFeedback.Kind.SPECIAL, onUndo = listener::onUndoSpace,
            onSwipe = ::swipeSurface, action = listener::onSpace)
        val enter = side(enterLabel)
        voiceEnter = enter
        KeyFeedback.bindReleaseKey(enter, KeyFeedback.Kind.SPECIAL, listener::onEnter)
        keyRow(rightKeys, listOf(marks, delete))
        keyRow(rightKeys, listOf(space, enter))
        for (group in listOf(leftKeys, rightKeys)) {
            group.gravity = Gravity.CENTER_VERTICAL
            val edge = if (group === leftKeys) Gravity.START else Gravity.END
            voice.addView(group, FrameLayout.LayoutParams(dpi(100), dpi(112), edge).apply {
                leftMargin = dpi(8); rightMargin = dpi(8); topMargin = dpi(sideCenterYDp - 56)
            })
        }
        answerCard.bringToFront()
        attachSwipe(voice)
        attachSwipe(top)
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val available = MeasureSpec.getSize(widthMeasureSpec) - paddingLeft - paddingRight
        val groupWidth = ((available - dpi(orbSizeDp + 16)) / 2).coerceIn(1, dpi(158))
        leftKeys.layoutParams.width = groupWidth
        rightKeys.layoutParams.width = groupWidth
        super.onMeasure(widthMeasureSpec, heightMeasureSpec)
    }

    private fun keyRow(group: LinearLayout, keys: List<TextView>) {
        val row = LinearLayout(context)
        for (key in keys) {
            (key.parent as? ViewGroup)?.removeView(key)
            row.addView(key, LayoutParams(0, LayoutParams.MATCH_PARENT, 1f).apply {
                setMargins(dpi(3), dpi(3), dpi(3), dpi(3))
            })
        }
        group.addView(row, LayoutParams(LayoutParams.MATCH_PARENT, dpi(56)))
    }

    private fun openSymbols(emoji: Boolean) {
        if (picker != null || orb.listening || isCancelVisible() || arcVisible) return
        val panel = VoiceSymbolPanel(context, listener, ink, keyBg, specialBg, accent, ::closeSymbols)
        if (emoji) panel.emoji() else panel.marks(voiceLanguage)
        panel.setBackgroundColor(bg)
        picker = panel
        voice.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        voice.visibility = GONE
        addView(panel, LayoutParams(LayoutParams.MATCH_PARENT, dpi(actionsTopDp + 44)))
    }

    fun closeSymbols() {
        val panel = picker ?: return
        picker = null
        removeView(panel)
        voice.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_AUTO
        voice.visibility = if (surface == Surface.VOICE) VISIBLE else GONE
    }

    // ── 長按翻譯的語言弧 ──

    /** 徽章文字照字量出寬度寫死：不管字幕帶多長都不會被壓成直排兩行。 */
    private fun setLanguageBadge(language: DictationLanguage) {
        val label = context.getString(language.shortRes)
        langBadge.text = label
        val w = View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED)
        val height = dpi(if (resources.configuration.fontScale > 1.3f) 40 else 30)
        val h = View.MeasureSpec.makeMeasureSpec(height, View.MeasureSpec.EXACTLY)
        langBadge.measure(w, h)
        val width = maxOf(dpi(52), langBadge.measuredWidth + dpi(20))
        (langBadge.layoutParams as? LinearLayout.LayoutParams)?.let { lp ->
            lp.width = width
            lp.height = height
            langBadge.layoutParams = lp
        }
        langBadge.contentDescription =
            context.getString(R.string.key_dictation_language) + "：" + context.getString(language.labelRes)
    }

    /** 徽章選完：換聽寫語言，順便把弧重畫（來源變了，弧上的預設語言也變）。 */
    fun setDictationLanguage(language: DictationLanguage) {
        voiceLanguage = language
        setLanguageBadge(language)
        arcTargets = Translation.quickPick(context)
        rebuildArc()
    }

    /** 徽章的選單：五種聽寫語言，單選（同 iOS `languageButton.menu`）。 */
    private fun showLanguageMenu() {
        val current = DictationLanguage.current(context)
        val labels = DictationLanguage.all.map { context.getString(it.labelRes) }.toTypedArray()
        val checked = DictationLanguage.all.indexOf(current)
        val list = ListView(context).apply {
            // 10-10 使用者：深色模式這個選單幾乎看不到字——系統樣式在鍵盤服務裡是深色字，背景卻是深灰。
            // 文字跟著鍵盤的 ink、勾選記號用藍色，深淺色都看得清楚。
            adapter = object : ArrayAdapter<String>(context, android.R.layout.simple_list_item_single_choice, labels) {
                override fun getView(position: Int, convertView: View?, parent: android.view.ViewGroup): View =
                    super.getView(position, convertView, parent).also { row ->
                        (row as? android.widget.CheckedTextView)?.apply {
                            setTextColor(ink)
                            checkMarkTintList = android.content.res.ColorStateList.valueOf(accent)
                        }
                    }
            }
            choiceMode = ListView.CHOICE_MODE_SINGLE
            setItemChecked(checked, true)
            divider = null
            setOnItemClickListener { _, _, index, _ ->
                languageMenu?.dismiss()
                val picked = DictationLanguage.all[index]
                if (picked != current) {
                    DictationLanguage.set(context, picked)
                    setDictationLanguage(picked)
                    listener.onDictationLanguage(picked)
                }
            }
        }
        // 鍵盤服務沒有 Activity 視窗，選單用 PopupWindow 釘在徽章上（徽章在輸入框裡，有 window token）。
        val popup = android.widget.PopupWindow(context).apply {
            contentView = list
            width = dpi(200)                        // PopupWindow 的寬高是像素值，不是 MeasureSpec
            height = minOf(labels.size * dpi(48), dpi(300))
            isOutsideTouchable = true
            setBackgroundDrawable(roundedRect(if (dark) 0xFF192948.toInt() else Color.WHITE, dpi(12)))
        }
        languageMenu = popup
        popup.showAsDropDown(langBadge, 0, -dpi(4))
    }

    private fun rebuildArc() {
        arcDots.forEach { voice.removeView(it) }
        arcDots.clear()
        buildArc()
    }


    /** 語言點＋最後一顆「＋新增語言」排在花朵上方的半圓弧（半徑 86dp、左右各 70°）。 */
    private fun buildArc() {
        val n = arcTargets.size + 1
        if (n < 2) { highlight(null); return }
        val radius = 86.0
        val orbCenterY = sideCenterYDp
        for (i in 0 until n) {
            val deg = -160.0 + 140.0 * i / (n - 1)          // -160°（左下）→ -20°（右下），往上拱
            val rad = Math.toRadians(deg)
            val dx = (radius * Math.cos(rad)).toFloat()
            val dy = (radius * Math.sin(rad)).toFloat()
            val isAdd = (i == arcTargets.size)
            val dot = TextView(context).apply {
                if (isAdd) {
                    text = context.getString(R.string.translate_add_language_short)
                    contentDescription = context.getString(R.string.translate_add_language)
                } else {
                    val t = arcTargets[i]
                    text = context.getString(t.shortRes)
                    contentDescription = context.getString(R.string.translate_to, context.getString(t.labelRes))
                }
                textSize = 15f; gravity = Gravity.CENTER
                typeface = Typeface.DEFAULT_BOLD
                visibility = GONE
                translationX = dp(dx)
            }
            voice.addView(dot, FrameLayout.LayoutParams(dpi(44), dpi(44), Gravity.CENTER_HORIZONTAL).apply {
                topMargin = dpi((orbCenterY + dy - 22).toInt())
            })
            arcDots += dot
        }
        highlight(null)
    }

    private fun setArcVisible(visible: Boolean) {
        arcVisible = visible
        leftKeys.alpha = if (visible) 0f else 1f
        rightKeys.alpha = leftKeys.alpha
        arcDots.forEach { it.visibility = if (visible) VISIBLE else GONE }
        topBand?.alpha = if (visible) 0f else 1f
        if (visible) setHint(context.getString(R.string.hint_translate_arm), error = false)
    }

    private fun endArc(orbView: View) {
        setArcVisible(false)
        highlight(null)
        orbView.isPressed = false
        orbView.animate().scaleX(1f).scaleY(1f).setDuration(180).start()
    }

    private fun highlight(index: Int?) {
        val changed = index != highlighted
        if (changed && index != null && arcVisible) performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
        highlighted = index
        arcDots.forEachIndexed { i, d ->
            val on = i == index
            d.background = round(if (on) accent else keyBg)
            d.setTextColor(if (on) Color.WHITE else ink)
            d.scaleX = if (on) 1.15f else 1f; d.scaleY = d.scaleX
        }
        if (!arcVisible || !changed) return
        // 按住期間還沒在錄音：提示講「放開就翻成X」，不是錄音中的「再點一下完成」（mobile-keyboard-2）。
        // 手指移回花朵或弧外（沒選到）→ 回到「滑到語言…」。
        when {
            index == null -> setHint(context.getString(R.string.hint_translate_arm), error = false)
            index == arcTargets.size -> setHint(context.getString(R.string.translate_add_language), error = false)
            else -> arcTargets.getOrNull(index)?.let { t ->
                setHint(context.getString(R.string.hint_translate_release, context.getString(t.labelRes)), error = false)
            }
        }
    }

    private fun showAddLanguageMenu() {
        val currentSource = Translation.sourceMlKit(DictationLanguage.current(context).code)
        val available = Translation.all.filter { it.code != currentSource }
        val labels = available.map { context.getString(it.labelRes) }
        val list = android.widget.ListView(context).apply {
            adapter = object : android.widget.ArrayAdapter<String>(context, android.R.layout.simple_list_item_1, labels) {
                override fun getView(position: Int, convertView: View?, parent: android.view.ViewGroup): View =
                    super.getView(position, convertView, parent).also { row ->
                        (row as? TextView)?.apply {
                            setTextColor(ink)
                            textSize = 15f
                            setPadding(dpi(16), dpi(12), dpi(16), dpi(12))
                        }
                    }
            }
            divider = null
            setOnItemClickListener { _, _, index, _ ->
                languageMenu?.dismiss()
                val picked = available[index]
                Translation.addQuickPick(context, picked.code)
                arcTargets = Translation.quickPick(context)
                rebuildArc()
                performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)

                listener.onTranslatePick(picked)
            }
        }
        val popup = android.widget.PopupWindow(context).apply {
            contentView = list
            width = dpi(220)
            height = minOf(labels.size * dpi(48), dpi(280))
            isOutsideTouchable = true
            setBackgroundDrawable(roundedRect(if (dark) 0xFF192948.toInt() else Color.WHITE, dpi(12)))
        }
        languageMenu = popup
        popup.showAtLocation(this, Gravity.CENTER, 0, 0)
    }


    /**
     * 手指選到哪一顆（規則在 core [com.utuvo.type.core.ArcPick]）：在花朵圓內、或離所有點都超過 56dp 就是 null＝放開取消。
     * 以前沒有「花朵圓內」這一條：手指留在花朵上緣也會選到最近那顆。
     */
    private fun nearestDot(rawX: Float, rawY: Float): Int? {
        val loc = IntArray(2)
        val centers = arcDots.map { d ->
            d.getLocationOnScreen(loc)
            // 選中的點放大 1.15 倍（以中心為軸）：螢幕上的左上角跟著移，中心＝左上角＋縮放後的半寬。
            com.utuvo.type.core.ArcPick.Point(loc[0] + d.width * d.scaleX / 2f, loc[1] + d.height * d.scaleY / 2f)
        }
        val (center, radius) = orbCircle()
        return com.utuvo.type.core.ArcPick.resolve(
            com.utuvo.type.core.ArcPick.Point(rawX, rawY), centers, center, radius,
            dp(com.utuvo.type.core.ArcPick.MAX_DISTANCE_DP))
    }

    /** 手指是不是在花朵畫出來的圓裡（螢幕座標）。 */
    private fun fingerOnOrb(rawX: Float, rawY: Float): Boolean {
        val (center, radius) = orbCircle()
        return com.utuvo.type.core.ArcPick.insideOrb(com.utuvo.type.core.ArcPick.Point(rawX, rawY), center, radius)
    }

    /** 花朵圓心（螢幕座標）與畫出來的半徑。按下時花朵縮到 0.93 倍，半徑照縮放後的大小算。 */
    private fun orbCircle(): Pair<com.utuvo.type.core.ArcPick.Point, Float> {
        val loc = IntArray(2)
        orb.getLocationOnScreen(loc)
        val center = com.utuvo.type.core.ArcPick.Point(loc[0] + orb.width * orb.scaleX / 2f, loc[1] + orb.height * orb.scaleY / 2f)
        return center to orb.visualRadius * orb.scaleX
    }

    // ── 打字區 ──

    private fun buildTyping() {
        typing.orientation = VERTICAL
        val top = topBar.apply { gravity = Gravity.CENTER_VERTICAL; setPadding(dpi(8), dpi(6), dpi(8), dpi(2)) }
        val voiceKey = TextView(context).apply {
            text = context.getString(R.string.key_voice); textSize = 14f; setTextColor(accent); typeface = Typeface.DEFAULT_BOLD
            gravity = Gravity.CENTER; background = pill(keyBg); setPadding(dpi(12), 0, dpi(12), 0)
            contentDescription = context.getString(R.string.key_voice_desc)
            setOnClickListener { listener.onSurfaceChanged(Surface.VOICE) }
        }
        top.addView(voiceKey, LinearLayout.LayoutParams(LayoutParams.WRAP_CONTENT, dpi(34)))
        val scroll = candidateScroll.apply { isHorizontalScrollBarEnabled = false }
        candidateRow.gravity = Gravity.CENTER_VERTICAL
        scroll.addView(candidateRow)
        // 候選列裡整片都是可點的格子：手指一定是從某個候選字上開始滑，捲動優先（點擊留給沒滑的情況）。
        // ScrollView 的 onInterceptTouchEvent 在垂直移動超過 slop 時會搶回觸控，所以不會被格子吃掉。
        scroll.isFillViewport = true
        top.addView(scroll, LinearLayout.LayoutParams(0, dpi(40), 1f).apply { leftMargin = dpi(6); rightMargin = dpi(2) })
        expandKey.apply {
            textSize = 16f; setTextColor(ink2); gravity = Gravity.CENTER
            contentDescription = context.getString(R.string.key_more_candidates)
            visibility = GONE
            setOnClickListener { listener.onToggleCandidatePanel() }
        }
        top.addView(expandKey, LinearLayout.LayoutParams(dpi(30), dpi(40)))
        layoutKey.apply {
            textSize = 15f; setTextColor(ink); typeface = Typeface.DEFAULT_BOLD; gravity = Gravity.CENTER
            background = round(keyBg); contentDescription = context.getString(R.string.key_cycle_layout)
            setOnClickListener {
                val current = kindOf(surface) ?: return@setOnClickListener
                val next = TypingSurfaces.nextTyping(current, enabledTyping)
                if (next != current) listener.onSurfaceChanged(surfaceOf(next))
            }
        }
        top.addView(layoutKey, LinearLayout.LayoutParams(dpi(44), dpi(34)))
        typing.addView(top)
        rows.orientation = VERTICAL
        rows.setPadding(dpi(3), 0, dpi(3), dpi(6))
        typing.addView(rows)
        attachSwipe(top)
        attachSwipe(typing)
    }

    private val englishRows = listOf("qwertyuiop", "asdfghjkl", "zxcvbnm")
    /** 大千注音，聲調在第一排（同 iOS 系統注音）。 */
    private val zhuyinRows = listOf("ㄅㄉˇˋㄓˊ˙ㄚㄞㄢㄦ", "ㄆㄊㄍㄐㄔㄗㄧㄛㄟㄣ", "ㄇㄋㄎㄑㄕㄘㄨㄜㄠㄤ", "ㄈㄌㄏㄒㄖㄙㄩㄝㄡㄥ")

    private val numberRows = listOf("1234567890", "-/:;()$&@\"", ".,?!'")
    private val symbolRows = listOf("[]{}#%^*+=", "_\\|~<>€£¥•", ".,?!'")
    /** 中文的數字／符號層用全形中文標點（同 iOS）。 */
    private val chineseNumberRows = listOf("1234567890", "，。？！、：；「」…", "（）《》～")

    private fun buildRows() {
        rows.removeAllViews()
        letterKeys.clear()
        shiftKeyView = null
        val zhuyin = surface == Surface.HANT && !hantPinyin
        if (layer != Layer.LETTERS) {
            val english = surface == Surface.EN
            val table = if (!english) chineseNumberRows else if (layer == Layer.NUMBERS) numberRows else symbolRows
            table.forEachIndexed { i, r ->
                val keys = r.map { ch ->
                    charKey(ch.toString(), 20f, onUndo = { listener.onUndoInsert(ch.toString()) }) { listener.onInsert(ch.toString()) }
                }.toMutableList<View>()
                if (i == 2) {
                    if (english) keys.add(0, special(if (layer == Layer.NUMBERS) "#+=" else "123", 1.4f, "symbols") {
                        layer = if (layer == Layer.NUMBERS) Layer.SYMBOLS else Layer.NUMBERS; buildRows()
                    })
                    keys.add(deleteKey(1.4f))
                }
                addRow(keys, 0f)
            }
        } else if (zhuyin) {
            zhuyinRows.forEachIndexed { i, r ->
                val keys = r.map { ch -> charKey(ch.toString(), 19f, onUndo = { listener.onUndoCompose() }) { listener.onCompose(ch) } }.toMutableList()
                if (i == 3) keys.add(deleteKey(1f))
                addRow(keys, 11f)
            }
        } else {
            val english = surface == Surface.EN
            englishRows.forEachIndexed { i, r ->
                val keys = r.map { ch ->
                    // 要打出去的大小寫在**按下當下**依 Shift 決定（標題可以事後被 setShift 換掉），
                    // 收回時要用同一個字，所以記在這個鍵自己的變數裡。
                    var typed = ""
                    charKey(if (english && shift != Shift.OFF) ch.uppercase() else ch.toString(), 22f, onUndo = {
                        if (english) listener.onUndoInsert(typed) else listener.onUndoCompose()
                    }) {
                        if (english) {
                            typed = if (shift == Shift.OFF) ch.toString() else ch.uppercase()
                            listener.onInsert(typed)
                            if (shift == Shift.ONCE) setShift(Shift.OFF)
                        } else listener.onCompose(ch)
                    }.also { if (english) letterKeys += it to ch }
                }.toMutableList()
                if (i == 2) {
                    if (english) {
                        val sk = special(if (shift == Shift.LOCKED) "⇪" else "⇧", 1.5f, "shift") { shiftTapped() }
                        shiftKeyView = sk
                        keys.add(0, sk)
                    } else keys.add(0, special("'", 1.5f, context.getString(R.string.key_separator), onUndo = { listener.onUndoCompose() }) { listener.onCompose('\'') })
                    keys.add(deleteKey(1.5f))
                }
                addRow(keys, 10f, inset = if (i == 1) 0.5f else 0f)
            }
        }
        // 底排：[123／ABC]＋[拼／注]（只有繁、字母層）＋空白＋送出
        val bottom = mutableListOf<View>()
        val layerLabel = if (layer == Layer.LETTERS) "123" else when {
            surface == Surface.EN -> "ABC"
            surface == Surface.HANT && !hantPinyin -> context.getString(R.string.layer_zhuyin)
            else -> context.getString(R.string.layer_pinyin)
        }
        bottom.add(special(layerLabel, 1.6f, context.getString(R.string.key_layer)) {
            layer = if (layer == Layer.LETTERS) Layer.NUMBERS else Layer.LETTERS; buildRows()
        })
        if (surface == Surface.HANT && layer == Layer.LETTERS) {
            bottom.add(special(if (hantPinyin) "注" else "拼", 1.4f,
                context.getString(if (hantPinyin) R.string.use_zhuyin else R.string.use_pinyin)) { listener.onToggleHantInput() })
        }
        bottom.add(charKey(spaceLabel(), 15f, weight = 5f, onUndo = { listener.onUndoSpace() }) { listener.onSpace() })
        bottom.add(special(enterLabel, 2f, enterLabel, release = true) { listener.onEnter() }.apply { setTextColor(accent) })
        addRow(bottom, 0f)
    }

    /** 空白鍵的標籤：注音「空白」、拼音「空格」、英文「space」（同 iOS `TypingKeyboardView:179`）。 */
    private fun spaceLabel(): String = when {
        surface == Surface.EN -> "space"
        surface == Surface.HANT && !hantPinyin -> context.getString(R.string.key_space)
        else -> context.getString(R.string.key_space_pinyin)
    }

    /**
     * 每一列按鍵的高度。同 iOS（語音 236／英文 262／注音 296／拼音 262 pt）：注音多了兩列，
     * 整個版面要比拼音／英文高 296/262 倍；英文的列高沿用原本調好的 48dp，
     * 注音的列高＝48 × (296/262) × (4 列/5 列)。
     */
    private fun rowHeight(): Int {
        val zhuyin = surface == Surface.HANT && !hantPinyin
        return if (zhuyin) dp(48f * (296f / 262f) * (4f / 5f)).toInt() else dpi(48)
    }

    /** 測試用（androidTest）：打字區每一列目前量到的高度。 */
    internal fun typingRowHeights(): List<Int> = (0 until rows.childCount).map { rows.getChildAt(it).height }

    private fun addRow(keys: List<View>, units: Float, inset: Float = 0f) {
        val row = LinearLayout(context).apply { gravity = Gravity.CENTER; setPadding(0, dpi(3), 0, dpi(3)) }
        val total = if (units > 0) units else keys.sumOf { ((it.layoutParams as? LinearLayout.LayoutParams)?.weight ?: 1f).toDouble() }.toFloat()
        if (inset > 0) row.addView(View(context), LinearLayout.LayoutParams(0, 1, inset))
        keys.forEach { k -> row.addView(k) }
        if (inset > 0) row.addView(View(context), LinearLayout.LayoutParams(0, 1, inset))
        row.weightSum = total + inset * 2
        rows.addView(row, LayoutParams(LayoutParams.MATCH_PARENT, rowHeight()))
    }

    private fun charKey(label: String, size: Float, weight: Float = 1f, onUndo: () -> Unit = {}, action: () -> Unit) = TextView(context).apply {
        text = label; textSize = size; setTextColor(ink); gravity = Gravity.CENTER
        val normal = keyShape(keyBg)
        val pressed = keyShape(specialBg)     // 按下時反色（同 iOS applyColors(pressed:)）
        background = normal
        layoutParams = LinearLayout.LayoutParams(0, LayoutParams.MATCH_PARENT, weight).apply { leftMargin = dpi(3); rightMargin = dpi(3) }
        // 按下的當下就出字（放開才出會慢一拍、連打時像頓住）；手指滑開就收回。
        KeyFeedback.bindUndoKey(this, KeyFeedback.Kind.CHARACTER,
            onUndo = onUndo,
            onSwipe = { step -> swipeSurface(step) },
            onPress = { down -> background = if (down) pressed else normal },
            action = action)
    }

    private fun special(label: String, weight: Float, desc: String, release: Boolean = false, onUndo: () -> Unit = {}, action: () -> Unit) = TextView(context).apply {
        text = label; textSize = 16f; setTextColor(ink); gravity = Gravity.CENTER; typeface = Typeface.DEFAULT_BOLD
        val normal = keyShape(specialBg)
        val pressed = keyShape(keyBg)
        background = normal
        contentDescription = desc
        layoutParams = LinearLayout.LayoutParams(0, LayoutParams.MATCH_PARENT, weight).apply { leftMargin = dpi(3); rightMargin = dpi(3) }
        if (release) KeyFeedback.bindReleaseKey(this, KeyFeedback.Kind.SPECIAL) { action() }
        else KeyFeedback.bindUndoKey(this, KeyFeedback.Kind.SPECIAL,
            onUndo = onUndo,
            onSwipe = { step -> swipeSurface(step) },
            onPress = { down -> background = if (down) pressed else normal },
            action = action)
    }

    /** 刪除鍵：按下就刪、滑開收回（把剛刪掉的字補回來）、按住連續刪（同 iOS `deleteKey`）。 */
    private fun deleteKey(weight: Float, intervalMs: Long = 90L) = TextView(context).apply {
        text = "⌫"; textSize = 16f; setTextColor(ink); gravity = Gravity.CENTER; typeface = Typeface.DEFAULT_BOLD
        val normal = keyShape(specialBg)
        val pressed = keyShape(keyBg)
        background = normal
        contentDescription = context.getString(R.string.key_delete)
        layoutParams = LinearLayout.LayoutParams(0, LayoutParams.MATCH_PARENT, weight).apply { leftMargin = dpi(3); rightMargin = dpi(3) }
        KeyFeedback.bindRepeatKey(this, KeyFeedback.Kind.SPECIAL, intervalMs,
            onUndo = { listener.onUndoDelete() },
            onSwipe = { step -> swipeSurface(step) },
            onPress = { down -> background = if (down) pressed else normal },
            action = { listener.onDelete() })
    }

    /** 重用的候選格子：`tag` 會被 [applyItems] 改掉，所以動作要讀當下的 tag，不能抓建立時的 index。 */
    private fun candidateCell() = TextView(context).apply {
        textSize = 20f
        gravity = Gravity.CENTER
        setPadding(dpi(10), 0, dpi(10), 0)
        visibility = GONE
        KeyFeedback.attach(this)
        setOnClickListener { listener.onPickCandidate(tag as? Int ?: -1) }
    }

    private fun keyShape(color: Int) = GradientDrawable().apply { setColor(color); cornerRadius = dp(6f) }
    private fun round(color: Int) = GradientDrawable().apply { shape = GradientDrawable.OVAL; setColor(color) }

    /** 圓角矩形（膠囊徽章、選單底用；[round] 是正圓形，不適合）。 */
    private fun roundedRect(color: Int, radiusPx: Int) = GradientDrawable().apply {
        shape = GradientDrawable.RECTANGLE; cornerRadius = radiusPx.toFloat(); setColor(color)
    }
    private fun pill(color: Int) = GradientDrawable().apply { setColor(color); cornerRadius = dp(17f) }
}

/**
 * 展開的整頁候選字（疊在鍵上面，同 iOS 的 CandidatePanelView）：依字寬換行排列、可以上下捲、點了就選。
 *
 * 捲動：Android 的 ScrollView 會在垂直移動超過 slop 時於 onInterceptTouchEvent 搶回觸控，
 * 所以「手指從某個候選字上開始滑」照樣捲得動，不需要 iOS 那種 touchesShouldCancel。
 * （iPhone 踩過的坑：捲動區裡整片按鈕會把滑動吃掉。）
 */
class CandidatePanelView(context: Context) : FrameLayout(context) {
    companion object {
        /** 整頁候選每一格的 contentDescription 前綴，後面接 0 起的索引（UI 測試靠它分辨第幾個）。 */
        const val CELL_DESC_PREFIX = "candidatePanelCell-"
    }

    var onPick: ((Int) -> Unit)? = null
    private val scroll = ScrollView(context).apply { isVerticalScrollBarEnabled = false }
    private val wrap = WrapLayout(context)
    private val cells = mutableListOf<TextView>()
    private val rowHeight = dp(46f).toInt()
    /** 每格要自己一個：drawable 的 bounds 跟著 view 走，共用一個時寬度不同的格子會用到別格的 bounds 畫底。 */
    private fun cellBackground() = GradientDrawable().apply { cornerRadius = dp(8f); setColor(0xFFFFFFFF.toInt()) }

    init {
        visibility = GONE
        setBackgroundColor(0xFFF0F6FF.toInt())
        contentDescription = context.getString(R.string.candidate_panel)
        // 同 iOS CandidatePanelView.layoutSubviews：外框 8、間距 6、每格至少 52 寬、字左右各 12。
        dp(8f).toInt().let { wrap.setPadding(it, it, it, it) }
        wrap.gap = dp(6f).toInt()
        scroll.addView(wrap, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        addView(scroll, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
    }

    fun show(items: List<String>) {
        while (cells.size < items.size) {
            val cell = TextView(context).apply {
                textSize = 22f
                gravity = Gravity.CENTER
                setTextColor(0xFF111111.toInt())
                background = cellBackground()
                minWidth = dp(52f).toInt()
                dp(12f).toInt().let { setPadding(it, 0, it, 0) }
                maxLines = 1
                visibility = GONE
                KeyFeedback.attach(this)
                setOnClickListener { onPick?.invoke(tag as? Int ?: -1) }
            }
            wrap.addView(cell, LayoutParams(LayoutParams.WRAP_CONTENT, rowHeight))
            cells.add(cell)
        }
        for (i in cells.indices) {
            val cell = cells[i]
            if (i >= items.size) { cell.visibility = GONE; continue }
            cell.visibility = VISIBLE
            cell.tag = i
            // 帶索引的描述：整頁裡同樣的字可能出現不只一次，UI 測試要分辨第幾個。
            cell.contentDescription = "$CELL_DESC_PREFIX$i"
            if (cell.text != items[i]) cell.text = items[i]
        }
        scroll.scrollTo(0, 0)
        requestLayout()
    }

    private fun dp(v: Float) = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v, resources.displayMetrics)
}

/** 依子字的寬度換行排列（同 iOS CandidatePanelView.layoutSubviews 的手動換行）。 */
class WrapLayout(context: Context) : ViewGroup(context) {
    /** 格與格之間的間距（px），同 iOS CandidatePanelView.gap（6pt）。外框用 padding。 */
    var gap = 0

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val maxWidth = MeasureSpec.getSize(widthMeasureSpec) - paddingLeft - paddingRight
        var x = 0
        var y = 0
        var rowHeight = 0
        val childWidthSpec = MeasureSpec.makeMeasureSpec(maxOf(0, maxWidth), MeasureSpec.AT_MOST)
        for (i in 0 until childCount) {
            val child = getChildAt(i)
            if (child.visibility == GONE) continue
            child.measure(childWidthSpec, MeasureSpec.makeMeasureSpec(child.layoutParams.height, MeasureSpec.EXACTLY))
            if (x > 0 && x + child.measuredWidth > maxWidth) { x = 0; y += rowHeight + gap; rowHeight = 0 }
            x += child.measuredWidth + gap
            rowHeight = maxOf(rowHeight, child.measuredHeight)
        }
        val height = paddingTop + paddingBottom + y + rowHeight
        setMeasuredDimension(MeasureSpec.getSize(widthMeasureSpec), resolveSize(height, heightMeasureSpec))
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        val right = r - l - paddingRight
        var x = paddingLeft
        var y = paddingTop
        var rowHeight = 0
        for (i in 0 until childCount) {
            val child = getChildAt(i)
            if (child.visibility == GONE) continue
            if (x > paddingLeft && x + child.measuredWidth > right) {
                x = paddingLeft; y += rowHeight + gap; rowHeight = 0
            }
            child.layout(x, y, x + child.measuredWidth, y + child.measuredHeight)
            x += child.measuredWidth + gap
            rowHeight = maxOf(rowHeight, child.measuredHeight)
        }
    }
}

/** 語音花朵。音量只影響繪製，不改動觸控範圍。 */
class OrbView(context: Context, private val clock: () -> Long = SystemClock::uptimeMillis) : View(context) {
    var listening = false
        set(v) {
            if (field == v) return
            field = v
            target = 0f
            level = 0f
            lastInput = 0L
            lastFrame = clock()
            invalidate()
        }
    private var target = 0f
    private var lastInput = 0L
    private var lastFrame = 0L
    private var level = 0f

    fun receiveLevel(value: Float) {
        if (!listening) return
        target = if (value.isFinite()) value.coerceIn(0f, 1f) else 0f
        lastInput = clock()
        invalidate()
    }

    // 跟 iOS 共用起音與收尾時間。辨識器停止回報時，最後一拍也會自然淡出。
    private fun advance(now: Long) {
        val next = if (now - lastInput < 190) target else 0f
        val dt = (now - lastFrame).coerceIn(1, 40).toFloat()
        lastFrame = now
        level += (next - level) * (1f - exp(-dt / if (next > level) 34f else 115f))
        if (abs(next - level) < .002f) level = next
        if (level != next || next > 0f) postInvalidateOnAnimation()
    }

    /** 說出要怎麼改：花朵轉薰衣草，一眼看出現在講的是指示（同 iOS `setTint(edit:)`）。 */
    var editPalette = false
        set(v) { if (field != v) { field = v; invalidate() } }
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)

    init { isClickable = true }

    /** 待機時的花朵半徑（view 自己的座標；長按選語言用它判斷手指還在不在花朵上）。 */
    val visualRadius: Float get() = minOf(width, height) / 2f * RADIUS_RATIO

    // Same five notched petals, staggered outer petals and 56-unit grid as VoiceBloomView.
    private val front = Path().apply {
        moveTo(0f, 0f)
        cubicTo(-9f, -6f, -13f, -20f, -2.5f, -21.4f)
        quadTo(-1.3f, -21.5f, 0f, -18.5f)
        quadTo(1.3f, -21.5f, 2.5f, -21.4f)
        cubicTo(13f, -20f, 9f, -6f, 0f, 0f)
        close()
    }
    private val back = Path().apply {
        moveTo(0f, 0f)
        cubicTo(-10f, -8f, -7f, -22f, 0f, -22f)
        cubicTo(7f, -22f, 10f, -8f, 0f, 0f)
        close()
    }
    private fun gradient(vararg colors: Int) = LinearGradient(-7f, -22f, 5f, 0f, colors,
        floatArrayOf(0f, .3f, .75f, 1f), Shader.TileMode.CLAMP)
    private val blue = gradient(0xff5cc7ff.toInt(), 0xff1c62ff.toInt(), 0xff0531d1.toInt(), 0xff3ba3ff.toInt())
    private val lavender = gradient(0xffaaa0ff.toInt(), 0xff8862ff.toInt(), 0xff6032d1.toInt(), 0xffb197ff.toInt())
    private val outer = gradient(0xffbbfaff.toInt(), 0xff42ccff.toInt(), 0xff155dff.toInt(), 0xff1034d8.toInt())
    private val halo = RadialGradient(0f, 0f, 28f, 0xff56dfff.toInt(), 0x002643ff, Shader.TileMode.CLAMP)
    private val center = RadialGradient(0f, 0f, 3.5f, Color.WHITE, 0xff57ccff.toInt(), Shader.TileMode.CLAMP)

    override fun onDraw(canvas: Canvas) {
        if (listening) advance(clock())
        val moving = listening && ValueAnimator.areAnimatorsEnabled()
        val bloom = if (moving) level else 0f
        val unit = minOf(width, height) / 56f
        canvas.save()
        canvas.translate(width / 2f, height / 2f)
        canvas.scale(unit, unit)
        if (listening) {
            paint.shader = halo
            paint.alpha = (level * if (moving) 225f else 125f).toInt()
            canvas.drawCircle(0f, 0f, 28f, paint)
        }
        paint.shader = if (editPalette) lavender else outer
        for (i in 0..4) {
            val open = ((bloom - i * .035f) * 1.25f).coerceIn(0f, 1f)
            if (open == 0f) continue
            paint.alpha = (510 * open).toInt().coerceAtMost(255)
            canvas.save()
            canvas.rotate(72f * i + 36f)
            canvas.scale(.50f + .35f * open, .54f + .50f * open)
            canvas.drawPath(back, paint)
            canvas.restore()
        }
        paint.alpha = 255
        paint.shader = if (editPalette) lavender else blue
        for (i in 0..4) {
            canvas.save()
            canvas.rotate(72f * i + 7.5f * bloom)
            canvas.scale(.85f + .12f * bloom, .94f + .10f * bloom)
            canvas.drawPath(front, paint)
            canvas.restore()
        }
        paint.shader = center
        canvas.drawCircle(0f, 0f, 3.5f, paint)
        canvas.restore()
    }

    private companion object { const val RADIUS_RATIO = 0.82f }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (event.action == MotionEvent.ACTION_DOWN) animate().scaleX(0.93f).scaleY(0.93f).setDuration(120).start()
        if (event.action == MotionEvent.ACTION_UP || event.action == MotionEvent.ACTION_CANCEL) animate().scaleX(1f).scaleY(1f).setDuration(180).start()
        return super.onTouchEvent(event)
    }
}
