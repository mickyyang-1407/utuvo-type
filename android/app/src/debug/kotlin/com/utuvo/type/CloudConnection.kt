package com.utuvo.type

import java.net.HttpURLConnection
import java.net.URL

/** 只有開發版可替換連線。測試仍須走正式的排隊、授權、序列化和寫入。 */
@Volatile internal var testConnection: ((URL) -> HttpURLConnection)? = null

internal fun openCloudConnection(url: URL) = testConnection?.invoke(url) ?: url.openConnection() as HttpURLConnection
