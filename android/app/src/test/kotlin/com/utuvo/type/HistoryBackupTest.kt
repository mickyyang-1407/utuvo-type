package com.utuvo.type

import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

class HistoryBackupTest {
    @Test fun neitherBackupNorDeviceTransferCanRestoreExpiredDictation() {
        val rules = File("src/main/res/xml/data_extraction_rules.xml")
        val xml = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(rules)
        for (mode in listOf("cloud-backup", "device-transfer")) {
            val excluded = (xml.getElementsByTagName(mode).item(0) as Element).getElementsByTagName("exclude")
            val blocked = (0 until excluded.length).map { index ->
                val rule = excluded.item(index) as Element
                rule.getAttribute("domain") to rule.getAttribute("path")
            }
            assertTrue("${mode}不得帶出逐字稿", ("file" to "history.json") in blocked)
            assertTrue(("sharedpref" to "secret.xml") in blocked)
            assertTrue(("sharedpref" to "smart.xml") in blocked)
        }
    }
}
