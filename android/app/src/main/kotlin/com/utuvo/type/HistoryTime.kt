package com.utuvo.type

import android.content.Context
import android.os.SystemClock
import android.provider.Settings
import com.utuvo.type.core.HistoryCodec.Stamp

/** 同一次開機看含休眠的elapsedRealtime。跨次開機才用日期估算關機期間，避免回撥抵銷已經過的時間。 */
internal data class HistoryTime(val wall: Long, val elapsed: Long, val boot: Int) {
    fun age(time: Long, stamp: Stamp?): Long {
        if (stamp == null) return (wall - time.coerceAtLeast(0)).coerceAtLeast(0)
        val delta = when {
            boot >= 0 && boot == stamp.boot && elapsed >= stamp.elapsed -> elapsed - stamp.elapsed
            boot >= 0 && stamp.boot >= 0 && boot != stamp.boot -> maxOf(elapsed, wall - stamp.wall)
            else -> maxOf(0, elapsed - stamp.elapsed, wall - stamp.wall)
        }
        return stamp.age.coerceAtMost(Long.MAX_VALUE - delta) + delta
    }

    fun calibrate(time: Long, stamp: Stamp?) = Stamp(boot, elapsed, wall, age(time, stamp))

    /** 第一次讀到舊檔、重開機或手動調整時鐘，才需要寫回新的換算起點。 */
    fun needsCalibration(stamp: Stamp?): Boolean = stamp == null || boot != stamp.boot ||
        elapsed < stamp.elapsed || kotlin.math.abs((wall - stamp.wall) - (elapsed - stamp.elapsed)) > 60_000

    companion object {
        fun now(c: Context) = HistoryTime(
            System.currentTimeMillis(), SystemClock.elapsedRealtime(),
            runCatching { Settings.Global.getInt(c.contentResolver, Settings.Global.BOOT_COUNT, -1) }.getOrDefault(-1)
        )
    }
}
