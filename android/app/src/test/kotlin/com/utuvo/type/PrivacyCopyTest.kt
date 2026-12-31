package com.utuvo.type

import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertTrue
import org.junit.Test

/** 對照三份使用者真正讀到的說明。 */
class PrivacyCopyTest {
    private fun checkText(id: String, tw: List<String>, en: List<String>, cn: List<String>) {
        for ((dir, words) in listOf("values" to tw, "values-en" to en, "values-zh-rCN" to cn)) {
            val file = File("src/main/res/$dir/strings.xml")
            val nodes = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(file).getElementsByTagName("string")
            val text = (0 until nodes.length).map(nodes::item).single {
                it.attributes.getNamedItem("name").nodeValue == id
            }.textContent
            for (word in words) assertTrue("$dir/$id 缺少 $word", text.contains(word, ignoreCase = true))
        }
    }

    @Test fun fieldLimitsAndBackupExclusion() {
        val limits = listOf("500", "200", "120")
        checkText("smart_context_explain", limits + listOf("游標後", "提示", "不會傳給備援"),
            limits + listOf("after", "hint", "never sent to the backup"),
            limits + listOf("光标后", "提示", "不会发给备用"))
    }

    @Test fun translationFollowsSelectionAndHasLocalFallback() {
        checkText("cloud_explain", listOf("智慧整理", "選的服務", "手機", "百鍊"),
            listOf("Smart Refine", "selected", "on-device", "DashScope"),
            listOf("智能整理", "选择的服务", "手机", "百炼"))
    }

    @Test fun explainsLiveUploadAndCancellation() {
        for (id in listOf("smart_cloud_asr_explain", "guide_accuracy_3_detail")) {
            checkText(id, listOf("錄音中", "分段", "取消", "已送出"),
                listOf("while you record", "segments", "cancel", "already sent"),
                listOf("录音时", "分段", "取消", "已发送"))
        }
    }

    @Test fun toneProfilesDiscloseTheSameProviderBoundary() {
        checkText("smart_app_profile_privacy", listOf("選的服務", "不會傳給備援"),
            listOf("selected provider", "never to a backup"),
            listOf("选择的服务", "不会发给备用"))
    }

    @Test fun retentionExplainsDelayedDeletionAndAutomaticCleanup() {
        checkText("history_explain", listOf("500", "自動", "延後"),
            listOf("500", "automatically", "delays"), listOf("500", "自动", "延迟"))
    }

    @Test fun cloudKeyHintRequiresAnExplicitChoiceForOneTurn() {
        checkText("smart_cloud_asr_blocked_key",
            listOf("繁中", "不會自動", "這次用手機語音", "可能連網"),
            listOf("Traditional Chinese", "does not automatically", "Use phone once", "may go online"),
            listOf("繁体中文", "不会自动", "本次用手机语音", "可能联网"))
    }

    @Test fun unavailableRoutesLeaveSystemNetworkUseUpToAndroid() {
        for (id in listOf("cloud_no_key", "smart_cloud_asr_blocked_speech", "smart_cloud_asr_blocked_key",
                "smart_cloud_asr_blocked_backup")) {
            checkText(id, listOf("系統", "可能連網"), listOf("system", "may go online"), listOf("系统", "可能联网"))
        }
    }

    @Test fun backupTriggersMatchTheRequestPolicy() {
        val statuses = listOf("401", "403", "408", "429", "5xx")
        checkText("smart_failover_explain", statuses + "連線", statuses + "connection", statuses + "连接")
    }
}
