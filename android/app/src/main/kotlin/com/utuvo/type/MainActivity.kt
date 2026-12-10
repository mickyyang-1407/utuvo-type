package com.utuvo.type

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Typeface
import android.net.Uri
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
class MainActivity : Activity() {
    private lateinit var setupSteps: List<View>
    private lateinit var practiceInstructions: View
    private val sections = MainSections(this)
    private val usagePanel = UsagePanel(this)
    private val pages = mutableMapOf<Int, View>()
    private lateinit var host: FrameLayout
    private fun matchParent() =
        FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT)

    private companion object { val ACCENT = 0xFFE8620C.toInt() }

    private fun dp(v: Int) = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v.toFloat(), resources.displayMetrics).toInt()

    /** android-D：介面語言不是靠 AppCompat，是自己蓋 configuration（MainActivity 繼承平台 Activity）。 */
    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(AppTheme.wrapContext(newBase))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        AppTheme.applySavedSettings(this)
        super.onCreate(savedInstanceState)
        requestWindowFeature(Window.FEATURE_NO_TITLE)   // 大標題自己畫，不要系統標題列
        val root = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        host = FrameLayout(this)
        root.addView(host, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f))
        root.addView(tabBar())
        // Android 15 起強制延伸到螢幕邊緣：自己讓出狀態列／導覽列的高度，標題才不會被蓋住。
        root.setOnApplyWindowInsetsListener { v, insets ->
            val bars = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.ime())
            v.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            insets
        }
        setContentView(root)
        show(0)
    }


    private lateinit var tabButtons: List<Button>

    private fun tabBar(): View {
        val bar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            // 10-10：深色模式原本是白條＋灰按鈕灰字，「歷史」「設定」幾乎看不到。
            setBackgroundColor(if (isNight()) 0xFF1C1C1E.toInt() else 0xFFF2F2F2.toInt())
            setPadding(0, dp(4), 0, dp(4))
        }
        tabButtons = listOf(
            R.string.tab_dictate to 0, R.string.tab_history to 1, R.string.tab_settings to 2
        ).map { (res, index) ->
            Button(this).apply {
                text = getString(res)
                contentDescription = "tab:$index"
                setOnClickListener { show(index) }
            }.also { bar.addView(it, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)) }
        }
        return bar
    }

    private fun isNight() = AppTheme.isDark(this)


    /** 切分頁：第一次進來才把那頁組出來（設定頁最重，不在啟動時組）。 */
    private fun show(index: Int) {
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
            b.setTextColor(if (i == index) ACCENT else if (isNight()) 0xFFE5E5EA.toInt() else 0xFF444444.toInt())
            b.setTypeface(if (i == index) Typeface.DEFAULT_BOLD else Typeface.DEFAULT)
        }
    }

    /** 一頁＝捲動容器裡的一條直欄。 */
    private fun page(build: (LinearLayout) -> Unit): View {
        val col = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL; setPadding(dp(24), dp(20), dp(24), dp(24))
        }
        build(col)
        return ScrollView(this).apply { addView(col) }
    }

    private fun title(): LinearLayout {
        val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        col.addView(TextView(this).apply {
            text = getString(R.string.app_name); textSize = 30f; typeface = Typeface.DEFAULT_BOLD
            val icon = getDrawable(R.mipmap.ic_launcher)?.apply { setBounds(0, 0, dp(56), dp(56)) }
            setCompoundDrawables(icon, null, null, null); compoundDrawablePadding = dp(14); gravity = Gravity.CENTER_VERTICAL
        })
        col.addView(TextView(this).apply { text = getString(R.string.tagline); textSize = 16f; setPadding(0, dp(6), 0, dp(24)) })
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
        col.addView(TextView(this).apply { text = getString(R.string.try_here); textSize = 17f; typeface = Typeface.DEFAULT_BOLD; setPadding(0, dp(24), 0, dp(6)) })
        practiceInstructions = TextView(this).apply {
            text = getString(R.string.try_instructions)
            textSize = 14f
            setPadding(0, 0, 0, dp(8))
        }.also { col.addView(it) }
        col.addView(EditText(this).apply { hint = getString(R.string.try_hint); minLines = 3; gravity = Gravity.TOP; contentDescription = "tryField" })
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
    }


    // ── 雲端翻譯（選配，同 iOS）：key 只存 Keystore 加密密文、不回顯 ──

    private lateinit var keyStatus: TextView
    private lateinit var keyMessage: TextView
    private lateinit var clearKey: Button

    private fun buildCloudKey(col: LinearLayout) {
        col.addView(TextView(this).apply { text = getString(R.string.cloud_title); textSize = 17f; typeface = Typeface.DEFAULT_BOLD; setPadding(0, dp(32), 0, dp(4)) })
        col.addView(TextView(this).apply { text = getString(R.string.cloud_explain); textSize = 14f; setPadding(0, 0, 0, dp(6)) })
        val field = EditText(this).apply {
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
            isSingleLine = true
            typeface = Typeface.DEFAULT        // 密碼欄預設是等寬字，跟整頁不搭
            contentDescription = "cloudKeyField"
            importantForAutofill = android.view.View.IMPORTANT_FOR_AUTOFILL_NO
        }
        col.addView(field)
        val row = LinearLayout(this)
        val save = Button(this).apply { text = getString(R.string.cloud_save) }
        clearKey = Button(this).apply { text = getString(R.string.cloud_clear) }
        row.addView(save, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        row.addView(clearKey, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        col.addView(row)
        keyStatus = TextView(this).apply { textSize = 13f }
        keyMessage = TextView(this).apply { textSize = 13f }
        col.addView(keyStatus); col.addView(keyMessage)
        save.setOnClickListener {
            val v = field.text.toString().trim()
            if (v.isEmpty()) return@setOnClickListener
            SecretStore.save(this, v)
            field.setText("")
            keyMessage.text = getString(R.string.cloud_saved)
            refreshKey(field)
        }
        clearKey.setOnClickListener {
            SecretStore.delete(this)
            field.setText("")
            keyMessage.text = getString(R.string.cloud_cleared)
            refreshKey(field)
        }
        refreshKey(field)
    }

    private fun refreshKey(field: EditText) {
        val has = SecretStore.hasKey(this)
        keyStatus.text = getString(if (has) R.string.cloud_has_key else R.string.cloud_no_key)
        field.hint = getString(if (has) R.string.cloud_replace_hint else R.string.cloud_field_hint)
        clearKey.isEnabled = has
    }

    @Deprecated("系統檔案選擇器的結果（字典匯出／匯入）")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        sections.onActivityResult(requestCode, resultCode, data)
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
        if (pages.containsKey(1)) sections.refreshHistoryAsync()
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
