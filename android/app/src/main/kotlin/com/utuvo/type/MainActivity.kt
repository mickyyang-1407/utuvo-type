package com.utuvo.type

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Typeface
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.text.InputType
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.Window
import android.view.WindowInsets
import android.view.inputmethod.InputMethodManager
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView

/**
 * 主 app：聽寫／歷史／設定三個分頁（同 iPhone `UTUVOTypeIOSApp` 的 TabView）。
 * 聽寫頁＝試打區＋把鍵盤設定好的三個步驟＋使用說明；設定頁＝打字手感、「繁」輸入法、個人字典、
 * 智慧整理、詞庫包、雲端 key。
 */
/** 導覽與同一排的短按鈕保持整個詞，窄窗才縮小，不讓字從中間斷開。 */
internal fun Button.fitLabel() {
    isAllCaps = false
    maxLines = 1
    setHorizontallyScrolling(false)
    val density = resources.displayMetrics.density
    val min = (11 * density).toInt()
    val side = (5 * density).toInt()
    minimumHeight = (48 * density).toInt()
    minWidth = 0
    setPadding(side, paddingTop, side, paddingBottom)
    setAutoSizeTextTypeUniformWithConfiguration(min, maxOf(min + 1, textSize.toInt()), 1, TypedValue.COMPLEX_UNIT_PX)
}

class MainActivity : Activity() {
    companion object { internal const val SHOW_SMART_SETTINGS = "com.utuvo.type.SHOW_SMART_SETTINGS" }
    private lateinit var setupSteps: List<View>
    private lateinit var practiceInstructions: View
    private lateinit var practiceField: EditText

    // 旋轉或變更語言等情況會重建 Activity。只在同一行程交接試打內容，不寫入Bundle，也不保留欄位元件。
    private class PracticeDraft(val tab: Int, var text: String, val start: Int, val end: Int, val focused: Boolean)

    override fun onRetainNonConfigurationInstance(): Any? {
        if (!::practiceField.isInitialized) return null
        val field = practiceField
        val tab = tabButtons.indexOfFirst { it.isSelected }.coerceAtLeast(0)
        return PracticeDraft(tab, field.text.toString(), field.selectionStart, field.selectionEnd, field.hasFocus())
    }

    private val sections = MainSections(this)
    private val usagePanel = UsagePanel(this)
    private val pages = mutableMapOf<Int, View>()
    private lateinit var host: FrameLayout
    private fun matchParent() =
        FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT)

    private val accent get() = getColor(R.color.royal_blue)

    private fun dp(v: Int) = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v.toFloat(), resources.displayMetrics).toInt()

    /** android-D：介面語言不是靠 AppCompat，是自己蓋 configuration（MainActivity 繼承平台 Activity）。 */
    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(AppTheme.wrapContext(newBase))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        AppTheme.applySavedSettings(this)
        super.onCreate(savedInstanceState)
        HistoryExpiry.onOpen(this)
        requestWindowFeature(Window.FEATURE_NO_TITLE)   // 大標題自己畫，不要系統標題列
        val root = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        host = FrameLayout(this)
        root.addView(host, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f))
        root.addView(tabBar())
        // Android 15 起強制延伸到螢幕邊緣：自己讓出狀態列／導覽列的高度，標題才不會被蓋住。
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            root.setOnApplyWindowInsetsListener { v, insets ->
                val bars = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.ime() or
                    WindowInsets.Type.displayCutout())
                v.setPadding(bars.left, bars.top, bars.right, bars.bottom)
                insets
            }
        }
        setContentView(root)
        val dark = AppTheme.isDark(this)
        if (android.os.Build.VERSION.SDK_INT >= 30) {
            val light = android.view.WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS
            window.insetsController?.setSystemBarsAppearance(if (dark) 0 else light, light)
        } else {
            @Suppress("DEPRECATION")
            window.decorView.systemUiVisibility = if (dark) 0 else View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR
        }
        show(0)
        restoreDraft(lastNonConfigurationInstance as? PracticeDraft)
        handleSettingsLink(intent)
    }

    override fun onConfigurationChanged(newConfig: android.content.res.Configuration) {
        super.onConfigurationChanged(newConfig)
        // 同一個試打框只換尺寸時可直接重排。不拆掉仍在組字、錄音的欄位或重新核發傳送權。
        // 設定、歷史及其他頁仍走原本的重建，測試連線與敏感輸入不跨畫面。
        if (!::practiceField.isInitialized || !practiceField.hasFocus() || !practiceField.isShown) {
            sections.cancelCloudTest()
            recreate()
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleSettingsLink(intent)
    }

    private fun handleSettingsLink(request: Intent) {
        if (request.action != SHOW_SMART_SETTINGS) return
        request.action = null
        practiceField.clearFocus()
        getSystemService(InputMethodManager::class.java)?.hideSoftInputFromWindow(host.windowToken, 0)
        show(2)
        val page = pages[2] as? ScrollView ?: return
        page.viewTreeObserver.addOnGlobalLayoutListener(object : android.view.ViewTreeObserver.OnGlobalLayoutListener {
            override fun onGlobalLayout() {
                if (!page.isLaidOut || page.height == 0) return
                page.viewTreeObserver.removeOnGlobalLayoutListener(this)
                page.scrollTo(0, sections.smartTop())
            }
        })
        page.requestLayout()
    }

    private fun restoreDraft(draft: PracticeDraft?) {
        if (draft == null) return
        practiceField.setText(draft.text)
        draft.text = ""
        if (draft.tab != 0) show(draft.tab)
        else if (draft.focused) practiceField.requestFocus()
        val length = practiceField.length()
        if (draft.start in 0..length && draft.end in 0..length) restorePracticeSelection(practiceField, draft.start, draft.end)
    }


    private lateinit var tabButtons: List<Button>

    private fun tabBar(): View {
        val bar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            // 10-10：深色模式原本是白條＋灰按鈕灰字，「歷史」「設定」幾乎看不到。
            setBackgroundColor(if (isNight()) 0xFF0B1732.toInt() else 0xFFEFF5FF.toInt())
            setPadding(0, dp(4), 0, dp(4))
        }
        tabButtons = listOf(
            R.string.tab_dictate to 0, R.string.tab_history to 1, R.string.tab_settings to 2
        ).map { (res, index) ->
            Button(this).apply {
                text = getString(res)
                fitLabel()
                contentDescription = "tab:$index"
                setOnClickListener { show(index) }
            }.also { bar.addView(it, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)) }
        }
        return bar
    }

    private fun isNight() = AppTheme.isDark(this)


    /** 切分頁：第一次進來才把那頁組出來（設定頁最重，不在啟動時組）。 */
    private fun show(index: Int) {
        if (index != 2) sections.cancelCloudTest()
        if (index != 1) sections.hideHistory()
        val page = pages.getOrPut(index) {
            when (index) {
                1 -> buildHistoryPage()
                2 -> buildSettingsPage()
                else -> buildDictatePage()
            }
        }
        if (page.parent !== host) host.addView(page, matchParent())
        page.visibility = View.VISIBLE
        // 切到歷史分頁就重讀：鍵盤剛聽寫的新紀錄要立刻出現（分頁切換不會觸發 onResume；luna-review A r3）。
        if (index == 1) sections.refreshHistoryAsync()
        if (index == 2) sections.refreshStopLatency()
        pages.forEach { (i, view) -> if (i != index) view.visibility = View.GONE }
        tabButtons.forEachIndexed { i, b ->
            b.isSelected = i == index
            b.setTextColor(if (i == index) accent else if (isNight()) 0xFFE5E5EA.toInt() else 0xFF444444.toInt())
            b.setTypeface(if (i == index) Typeface.DEFAULT_BOLD else Typeface.DEFAULT)
        }
    }

    /** 一頁＝捲動容器裡的一條直欄。 */
    private fun page(build: (LinearLayout) -> Unit): View {
        val col = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL; setPadding(dp(20), dp(12), dp(20), dp(20))
        }
        build(col)
        return ScrollView(this).apply { addView(col) }
    }

    private fun title(): LinearLayout {
        val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        col.addView(TextView(this).apply {
            text = getString(R.string.app_name); textSize = 30f; typeface = Typeface.DEFAULT_BOLD
            maxLines = 1
            val maxPx = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, 30f, resources.displayMetrics).toInt()
            setAutoSizeTextTypeUniformWithConfiguration(dp(18), maxOf(dp(19), maxPx), 1, TypedValue.COMPLEX_UNIT_PX)
            val icon = getDrawable(R.mipmap.ic_launcher)?.apply { setBounds(0, 0, dp(56), dp(56)) }
            setCompoundDrawables(icon, null, null, null); compoundDrawablePadding = dp(14); gravity = Gravity.CENTER_VERTICAL
        })
        col.addView(TextView(this).apply { text = getString(R.string.tagline); textSize = 16f; setPadding(0, dp(4), 0, dp(10)) })
        return col
    }

    // ── 聽寫頁：設定鍵盤的三步驟＋試打框＋使用說明（本機高準確辨識不在本票）──

    private fun buildDictatePage(): View = page { col ->
        col.addView(title())
        fun step(title: Int, button: Int, onClick: () -> Unit): View {
            return LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                addView(TextView(this@MainActivity).apply {
                    text = getString(title)
                    textSize = 17f
                    typeface = Typeface.DEFAULT_BOLD
                    setPadding(0, dp(12), 0, dp(4))
                })
                addView(Button(this@MainActivity).apply {
                    text = getString(button)
                    setOnClickListener { onClick() }
                })
            }.also { col.addView(it) }
        }
        setupSteps = listOf(
            step(R.string.step_mic, R.string.btn_mic) {
                val prefs = getPreferences(MODE_PRIVATE)
                val permission = Manifest.permission.RECORD_AUDIO
                if (prefs.getBoolean("askedForMicrophone", false) && !shouldShowRequestPermissionRationale(permission)) {
                    startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null)))
                } else {
                    prefs.edit().putBoolean("askedForMicrophone", true).apply()
                    requestPermissions(arrayOf(permission), 1)
                }
            },
            step(R.string.step_enable, R.string.btn_enable) {
                startActivity(Intent(Settings.ACTION_INPUT_METHOD_SETTINGS))
            },
            step(R.string.step_switch, R.string.btn_switch) {
                (getSystemService(INPUT_METHOD_SERVICE) as InputMethodManager).showInputMethodPicker()
            }
        )
        col.addView(TextView(this).apply { text = getString(R.string.try_here); textSize = 17f; typeface = Typeface.DEFAULT_BOLD; setPadding(0, dp(10), 0, dp(4)) })
        practiceInstructions = TextView(this).apply {
            text = getString(R.string.try_instructions)
            textSize = 14f
            setPadding(0, 0, 0, dp(6))
        }.also { col.addView(it) }
        practiceField = EditText(this).apply {
            hint = getString(R.string.try_hint)
            minLines = 3
            gravity = Gravity.TOP
            id = R.id.try_field
            contentDescription = "tryField"
            isSaveEnabled = false
        }
        col.addView(practiceField)
        usagePanel.build(col)
        UsageGuide(this).build(col)
    }

    // ── 歷史頁 ──

    private fun buildHistoryPage(): View = page { col ->
        col.addView(title())
        sections.buildHistory(col)
    }

    // ── 設定頁 ──

    private fun buildSettingsPage(): View = page { col ->
        col.addView(title())
        sections.buildInterfaceAndAppearance(col)
        sections.buildFeel(col)
        sections.buildTypingKeyboards(col)
        sections.buildHantInput(col)
        sections.buildLanguages(col)
        sections.buildDictionary(col)
        sections.buildSmart(col)
        sections.buildPacks(col)
        buildCloudKey(col)
        sections.buildStopLatency(col)
        col.addView(Button(this).apply {
            text = getString(R.string.privacy_policy)
            contentDescription = "privacyPolicy"
            setOnClickListener {
                sections.cancelCloudTest()
                val notice = listOf(
                    R.string.privacy_audio, R.string.smart_failover_explain, R.string.smart_context_explain,
                    R.string.cloud_explain, R.string.privacy_storage
                ).joinToString("\n\n") { getString(it) }
                android.app.AlertDialog.Builder(this@MainActivity)
                    .setTitle(R.string.privacy_policy)
                    .setMessage(notice)
                    .setPositiveButton(android.R.string.ok, null)
                    .show()
            }
        })
    }

    // ── 雲端翻譯（選配，同 iOS）：key 只存 Keystore 加密密文、不回顯 ──

    private lateinit var translationStatus: TextView
    private lateinit var translationChoice: android.widget.Switch
    private lateinit var keyStatus: TextView
    private lateinit var keyMessage: TextView
    private lateinit var clearKey: Button

    private fun buildCloudKey(col: LinearLayout) {
        col.addView(TextView(this).apply { text = getString(R.string.cloud_title); textSize = 17f; typeface = Typeface.DEFAULT_BOLD; setPadding(0, dp(32), 0, dp(4)) })
        col.addView(TextView(this).apply { text = getString(R.string.cloud_explain); textSize = 14f; setPadding(0, 0, 0, dp(6)) })
        translationStatus = TextView(this).apply {
            textSize = 14f
            contentDescription = "translationDestination"
        }
        col.addView(translationStatus)
        val field = EditText(this).apply {
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
            isSingleLine = true
            typeface = Typeface.DEFAULT        // 密碼欄預設是等寬字，跟整頁不搭
            contentDescription = "cloudKeyField"
            importantForAutofill = android.view.View.IMPORTANT_FOR_AUTOFILL_NO
        }
        col.addView(field)
        val row = LinearLayout(this)
        val save = Button(this).apply { text = getString(R.string.cloud_save); fitLabel() }
        clearKey = Button(this).apply { text = getString(R.string.cloud_clear); fitLabel() }
        row.addView(save, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        row.addView(clearKey, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        col.addView(row)
        keyStatus = TextView(this).apply { textSize = 13f }
        keyMessage = TextView(this).apply { textSize = 13f }
        col.addView(keyStatus); col.addView(keyMessage)
        translationChoice = android.widget.Switch(this).apply {
            contentDescription = "useDashScopeForTranslation"
            text = getString(R.string.translation_dashscope_choice)
            textSize = 15f
            minimumHeight = dp(48)
            setOnClickListener {
                SecretStore.chooseTranslation(this@MainActivity, isChecked)
                sections.cloudKeyChanged()
                refreshKey(field)
            }
        }
        col.addView(translationChoice)
        save.setOnClickListener {
            val v = field.text.toString().trim()
            if (v.isEmpty()) return@setOnClickListener
            SecretStore.save(this, v)
            sections.cloudKeyChanged()
            field.setText("")
            keyMessage.text = getString(R.string.cloud_saved)
            refreshKey(field)
        }
        clearKey.setOnClickListener {
            SecretStore.delete(this)
            sections.cloudKeyChanged()
            field.setText("")
            keyMessage.text = getString(R.string.cloud_cleared)
            refreshKey(field)
        }
        sections.onProviderChanged = { refreshKey(field) }
        refreshKey(field)
    }

    private fun refreshKey(field: EditText) {
        val provider = Translation.cloudRoute(this)?.first
        translationStatus.text = if (provider == null) getString(R.string.translation_local)
            else getString(R.string.translation_destination, CloudASR.serviceName(this, provider))
        val has = SecretStore.hasKey(this)
        translationChoice.isChecked = SecretStore.translationChosen(this)
        translationChoice.visibility = if (has && SmartCleanup.provider(this) != SmartCleanup.Provider.DASHSCOPE &&
            SmartCleanup.completionRoute(this) == null) View.VISIBLE else View.GONE
        keyStatus.text = getString(if (has) R.string.cloud_has_key else R.string.cloud_no_key)
        field.hint = getString(if (has) R.string.cloud_dashscope_replace_hint else R.string.cloud_field_hint)
        clearKey.isEnabled = has
    }

    @Deprecated("系統檔案選擇器的結果（字典匯出／匯入）")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        sections.onActivityResult(requestCode, resultCode, data)
    }

    override fun onPause() {
        sections.cancelCloudTest()
        sections.hideHistory()
        super.onPause()
    }

    override fun onResume() {
        super.onResume()
        sections.refreshStopLatency()
        refresh()
        sections.refreshHantInput()
        sections.refreshLanguages()
        // 使用數據（usage.json）與歷史（history.json）都要讀檔：丟到背景執行緒，
        // 各自讀完再回主執行緒更新畫面（2026-10-13 修補：以前在主執行緒直接讀）。
        usagePanel.refreshAsync()
        if (pages[1]?.visibility == View.VISIBLE) sections.refreshHistoryAsync()
    }
    override fun onWindowFocusChanged(hasFocus: Boolean) { super.onWindowFocusChanged(hasFocus); if (hasFocus) refresh() }
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults); refresh()
    }

    /** 按系統實際狀態顯示下一步，切到 Type 後就在原頁練習。 */
    private fun refresh() {
        if (!::setupSteps.isInitialized) return
        val imm = getSystemService(INPUT_METHOD_SERVICE) as InputMethodManager
        val ours = imm.enabledInputMethodList.any { it.packageName == packageName }
        val current = Settings.Secure.getString(contentResolver, Settings.Secure.DEFAULT_INPUT_METHOD).orEmpty().startsWith("$packageName/")
        val mic = checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
        val next = listOf(mic, ours, current).indexOfFirst { !it }
        setupSteps.forEachIndexed { index, step ->
            step.visibility = if (index == next) View.VISIBLE else View.GONE
        }
        practiceInstructions.visibility = if (next == -1) View.VISIBLE else View.GONE
    }
}
