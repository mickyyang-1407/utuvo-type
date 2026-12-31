package com.utuvo.type

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import com.utuvo.type.core.HistoryRetention

/** 只排下一筆到期，不輪詢、不喚醒手機，也不要求精準鬧鐘權限。 */
class HistoryExpiry : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val pending = goAsync()
        val app = context.applicationContext
        Thread({
            try {
                HistoryStore.reconcile(app)
            } finally {
                pending.finish()
            }
        }, "history-expiry").start()
    }

    companion object {
        /** 系統會延後鬧鐘或在重新開機時清掉。主程式與鍵盤都要補清、重排。 */
        internal fun onOpen(context: Context) {
            val app = context.applicationContext
            Thread({
                CloudAudioEncoder.removeOrphans(app.cacheDir)
                HistoryStore.reconcile(app)
            }, "type-housekeeping").start()
        }

        internal fun next(records: List<HistoryStore.Record>, retention: HistoryRetention, now: HistoryTime): Long? {
            val offset = HistoryRetention.cutoffMillis(retention, 0L) ?: return null
            val age = records.maxOfOrNull { now.age(it.time, it.stamp) } ?: return null
            // 保留期限含門檻本身，下一毫秒才過期。
            return now.elapsed + (1L - offset - age).coerceAtLeast(1)
        }

        /** 呼叫端持有HistoryStore的鎖。寫入失敗先排重試，不能等到下一筆也過期。 */
        internal fun schedule(context: Context, records: List<HistoryStore.Record>, retention: HistoryRetention,
                              retry: Boolean = false, now: HistoryTime = HistoryTime.now(context)) {
            val expiry = next(records, retention, now)
            val due = if (retry) minOf(expiry ?: Long.MAX_VALUE, now.elapsed + 60_000L) else expiry
            val alarm = context.getSystemService(AlarmManager::class.java) ?: return
            val intent = Intent(context, HistoryExpiry::class.java)
            val flags = PendingIntent.FLAG_IMMUTABLE or if (due == null) PendingIntent.FLAG_NO_CREATE else 0
            val action = PendingIntent.getBroadcast(context, 0, intent, flags) ?: return
            if (due == null) {
                alarm.cancel(action)
                action.cancel()
            } else {
                alarm.set(AlarmManager.ELAPSED_REALTIME, due, action)
            }
        }
    }
}
