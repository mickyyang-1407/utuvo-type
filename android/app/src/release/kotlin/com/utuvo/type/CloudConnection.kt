package com.utuvo.type

import java.net.HttpURLConnection
import java.net.URL

internal fun openCloudConnection(url: URL) = url.openConnection() as HttpURLConnection
