package com.utuvo.type

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * 雲端翻譯 key（選配，對應 iOS IOSSecretStore）：只存 Android Keystore 加密過的密文，不回顯、不寫 log。
 * 加密金鑰在 Keystore 裡、不可匯出；app 移除時一起消失。
 */
object SecretStore {
    private const val ALIAS = "utuvo.type.cloudKey"
    private const val PREF = "secret"
    private const val FIELD = "dashscope"

    private fun prefs(c: Context) = c.getSharedPreferences(PREF, Context.MODE_PRIVATE)

    private fun key(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
            init(KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build())
        }.generateKey()
    }

    /** field：每個服務一把（預設 dashscope＝翻譯與智慧整理的百鍊共用同一把）。 */
    private const val CUSTOM_REVISION = "customRevision"
    private const val TRANSLATION_CHOICE = "dashscopeTranslationChosenFor"

    // 只在使用者另外指定時啟用。舊版僅存有金鑰不等於同意當翻譯接收者。
    internal fun translationChosen(c: Context): Boolean =
        prefs(c).getString(TRANSLATION_CHOICE, null) == SmartCleanup.provider(c).secretField && hasKey(c)

    internal fun chooseTranslation(c: Context, enabled: Boolean) = CloudConsent.change {
        val recipient = SmartCleanup.provider(c)
        val use = enabled && recipient != SmartCleanup.Provider.DASHSCOPE && hasKey(c) &&
            SmartCleanup.completionRoute(c) == null
        prefs(c).edit().putString(TRANSLATION_CHOICE, if (use) recipient.secretField else null).apply()
    }

    /** 呼叫端已先撤銷本輪的雲端授權。 */
    internal fun forgetTranslationChoice(c: Context) {
        prefs(c).edit().remove(TRANSLATION_CHOICE).apply()
    }

    fun isStored(c: Context, field: String) = prefs(c).contains(field)

    fun hasKey(c: Context, field: String = FIELD): Boolean {
        if (!isStored(c, field)) return false
        if (field != SmartCleanup.Provider.CUSTOM.secretField) return true
        // 舊版按測試也能改寫正式網址。沒有綁定資料時，無從確認原憑證同意的目的地。
        return prefs(c).getLong(CUSTOM_REVISION, -1) == SmartCleanup.customRevision(c)
    }

    fun save(c: Context, value: String, field: String = FIELD) {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key()) }
        val sealed = cipher.iv + cipher.doFinal(value.trim().toByteArray())
        CloudConsent.change {
            val edit = prefs(c).edit().putString(field, Base64.encodeToString(sealed, Base64.NO_WRAP))
            if (field == FIELD || field == prefs(c).getString(TRANSLATION_CHOICE, null)) edit.remove(TRANSLATION_CHOICE)
            if (field == SmartCleanup.Provider.CUSTOM.secretField) {
                edit.putLong(CUSTOM_REVISION, SmartCleanup.customRevision(c))
            }
            edit.apply()
        }
    }

    fun delete(c: Context, field: String = FIELD) {
        if (prefs(c).contains(field)) CloudConsent.change {
            val edit = prefs(c).edit().remove(field)
            if (field == FIELD || field == prefs(c).getString(TRANSLATION_CHOICE, null)) edit.remove(TRANSLATION_CHOICE)
            if (field == SmartCleanup.Provider.CUSTOM.secretField) edit.remove(CUSTOM_REVISION)
            edit.apply()
        }
    }

    /** 解不開（例如還原備份到另一台手機、Keystore 金鑰不在了）就當作沒設定，並清掉壞掉的密文。 */
    fun apiKey(c: Context, field: String = FIELD): String? {
        if (!hasKey(c, field)) return null
        val stored = prefs(c).getString(field, null) ?: return null
        return runCatching {
            val sealed = Base64.decode(stored, Base64.NO_WRAP)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, sealed, 0, 12))
            String(cipher.doFinal(sealed, 12, sealed.size - 12))
        }.getOrElse { delete(c, field); null }?.takeIf { it.isNotEmpty() }
    }
}
