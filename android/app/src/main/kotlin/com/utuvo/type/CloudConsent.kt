package com.utuvo.type

import java.util.concurrent.CopyOnWriteArraySet

/**
 * 同一程序內，設定頁和鍵盤共用一份傳送授權。換服務、端點、備援、憑證或撤回同意時
 * 先作廢舊授權，再改設定。即使兩次改動之間沒有任何回呼，舊工作也不會重新獲准。
 * 授權本身不保存憑證、網址、文字或錄音。
 */
internal class CloudConsent private constructor() {
    @Volatile private var revoked = false
    val valid get() = !revoked

    companion object {
        private var current = CloudConsent()
        private val listeners = CopyOnWriteArraySet<() -> Unit>()

        @Synchronized fun capture() = current

        fun change(update: () -> Unit) {
            synchronized(this) {
                current.revoked = true
                try { update() } finally { current = CloudConsent() }
            }
            listeners.forEach { it() }
        }

        fun observe(listener: () -> Unit) { listeners.add(listener) }
        fun remove(listener: () -> Unit) { listeners.remove(listener) }
    }
}
