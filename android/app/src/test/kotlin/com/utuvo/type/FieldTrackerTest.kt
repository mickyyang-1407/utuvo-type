package com.utuvo.type

import android.text.InputType
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/** 沒做成的卡片只回到當初講話的那一欄。順序是在模擬器上記下來的真實順序。 */
class FieldTrackerTest {
    private val text = InputType.TYPE_CLASS_TEXT
    private val message = FieldKey("chat", 0x7f010001, text)
    private val search = FieldKey("chat", 0x7f010002, text)
    private val fields = FieldTracker()
    private var now = 1_000L

    private fun FieldTracker.at(key: FieldKey?, restarting: Boolean = false, secret: Boolean = false, app: String = key?.app ?: "home", passing: Boolean = false) =
        start(app, key, restarting, secret, now, passing)

    @Test fun anotherFieldOrAppIsNotTheSamePlace() {
        fields.at(message); val spoken = fields.here
        fields.at(search)
        assertNotSame(spoken, fields.here); assertFalse(fields.mayReturn(spoken))
        fields.at(message)
        assertNotSame("換走又換回來，也可能已經是另一個聊天室", spoken, fields.here)
        fields.at(null); fields.at(message.copy(app = "mail"))
        assertFalse(fields.mayReturn(spoken))
    }

    @Test fun rotationComesBackToTheSameField() {
        fields.at(message); val spoken = fields.here
        repeat(3) { now += 60_000; fields.rebuilding(now); now += 200; fields.at(message); assertSame(spoken, fields.here) }
        // 重建之後焦點晚一點才回來
        fields.rebuilding(now); now += 100; fields.at(null, app = "chat"); assertTrue(fields.mayReturn(spoken))
        now += 300; fields.at(message); assertSame(spoken, fields.here)
    }

    @Test fun rotationDoesNotExcuseALaterChange() {
        fields.at(message); val spoken = fields.here
        fields.rebuilding(now); now += 200; fields.at(message); assertSame(spoken, fields.here)
        now += 200; fields.at(message)
        assertNotSame("重建完又換了一次，是另一個聊天室", spoken, fields.here)

        val again = fields.here
        now += 60_000; fields.rebuilding(now); now += 20_000; fields.at(message)
        assertNotSame("App自己處理轉向，過很久才換的不算", again, fields.here)

        val third = fields.here
        fields.rebuilding(now); fields.at(null, app = "home"); fields.at(message)
        assertNotSame("轉向時去了別的App", third, fields.here)

        val fourth = fields.here
        fields.rebuilding(now); fields.at(search); fields.at(message)
        assertNotSame("轉向時去了別的欄", fourth, fields.here)
    }

    @Test fun screenOffComesBackAfterTheLockScreen() {
        fields.at(message); val spoken = fields.here
        fields.screenOff(); now += 3_600_000
        fields.at(null, app = "com.android.systemui", passing = true)
        fields.at(FieldKey("com.android.systemui", 0x7f020001, text or InputType.TYPE_TEXT_VARIATION_PASSWORD), secret = true, passing = true)
        assertNotSame("鎖定畫面的密碼欄不能出現卡片", spoken, fields.here); assertTrue(fields.mayReturn(spoken))
        now += 1_000; fields.at(message); assertSame(spoken, fields.here)

        fields.screenOff(); now += 60_000; fields.at(null, app = "home"); fields.at(message)
        assertNotSame("解鎖後先回桌面，再打開的可能是別的聊天室", spoken, fields.here)
    }

    @Test fun fieldsThatCannotBeToldApartAreTreatedAsDifferent() {
        val web = text or InputType.TYPE_TEXT_VARIATION_WEB_EDIT_TEXT
        for (key in listOf(message.copy(id = 0), message.copy(id = -1), message.copy(id = 77), message.copy(inputType = web),
            message.copy(inputType = text or InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD), message.copy(inputType = text or InputType.TYPE_TEXT_VARIATION_WEB_EMAIL_ADDRESS),
            message.copy(inputType = text or InputType.TYPE_TEXT_VARIATION_URI), message.copy(inputType = InputType.TYPE_CLASS_NUMBER), message.copy(inputType = InputType.TYPE_CLASS_PHONE))) {
            fields.at(key); val spoken = fields.here
            fields.at(key, restarting = true); assertNotSame("$key", spoken, fields.here)
            val second = fields.here
            fields.rebuilding(now); fields.at(key); assertNotSame("$key", second, fields.here)
        }
        // 一個畫面元件裡自己畫很多格：換一格，連編號都一樣。這種元件不會報提示文字，一般輸入框才會。
        fields.at(message); val drawn = fields.here
        fields.at(message, restarting = true); assertNotSame("同一個元件裡換了一格", drawn, fields.here)
        val hinted = message.copy(hint = "訊息")
        fields.at(hinted); val spoken = fields.here
        fields.at(hinted, restarting = true); assertSame("App重設同一欄的內容", spoken, fields.here)
        fields.at(hinted.copy(inputType = text or InputType.TYPE_TEXT_VARIATION_PASSWORD), restarting = true, secret = true)
        assertNotSame("同一格改成密碼", spoken, fields.here)
    }

    @Test fun secretFieldsDoNotComeBack() {
        val password = message.copy(inputType = text or InputType.TYPE_TEXT_VARIATION_PASSWORD)
        fields.at(password, secret = true); val spoken = fields.here
        assertTrue(fields.mayReturn(spoken))
        fields.rebuilding(now); fields.at(null, app = "chat")
        assertFalse(fields.mayReturn(spoken))
    }
}
