package com.utuvo.type

import com.utuvo.type.SmartCleanup.Provider
import java.net.URI
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * 翻譯、改寫、問問題的文字送到哪一家（同 iPhone 0.3.18 起的 `completionRoute`）：只用使用者選的那家，
 * 不看備援、不拿別家存著的 key。用假的服務收下請求、記下網址，不打真網路。
 */
class TextRouteTest {
    private val prompts = mapOf(
        "翻譯" to (Assistant.translateSystem("日文", "Japanese", "ja") to Assistant.translateUser("明天下午三點開會")),
        "改寫" to (Assistant.EDIT_SYSTEM to Assistant.editUser("明天開會", "改得客氣一點")),
        "問問題" to ("回答問題" to "台北到東京飛多久"))

    /** 鍵盤送出前做的同一件事：選一家，有才送。回傳每一次請求到的主機。 */
    private fun destinations(selected: Provider, keys: Set<Provider>, code: Int = 200): Map<String, List<String>> = prompts.mapValues { (_, prompt) ->
        val visited = ArrayList<String>()
        val route = AssistantRoutes.pick(selected, key = { if (it in keys) "key-${it.id}" else null },
            endpoint = { if (it == Provider.CUSTOM) "https://my.example/v1/chat/completions" else it.endpoint }, model = { it.model.ifEmpty { "my-model" } })
        if (route != null) runCatching {
            SmartCleanup.complete(if (route.first == Provider.CUSTOM) "https://my.example/v1/chat/completions" else route.first.endpoint,
                route.first.model.ifEmpty { "my-model" }, route.first, route.second, prompt.first, prompt.second, 1_000L) { endpoint, _, _, _, _ ->
                visited += URI(endpoint).host
                if (code != 200) throw CloudLlm.HttpError(code)
                "好"
            }
        }
        visited.distinct()
    }

    private fun all(host: String?) = prompts.mapValues { listOfNotNull(host) }

    @Test fun onlyTheChosenServiceGetsTheText() {
        val everyone = Provider.entries.toSet()
        for (p in Provider.entries) assertEquals(p.id, all(if (p == Provider.CUSTOM) "my.example" else URI(p.endpoint).host), destinations(p, everyone))
    }

    @Test fun aMissingKeySendsTheTextNowhere() {
        for (p in Provider.entries) assertEquals(p.id, all(null), destinations(p, Provider.entries.toSet() - p))
    }

    @Test fun aBusyOrBrokenServiceIsNotReplaced() {
        for (code in listOf(400, 401, 429, 500)) assertEquals("$code", all("api.groq.com"), destinations(Provider.GROQ, Provider.entries.toSet(), code))
    }

    /** 還在排隊就按了✕：一個字都不送；送出後服務回 400、這時按了✕：不再重送。 */
    @Test fun aCancelledRequestIsNotSentOrRepeated() {
        for (liveFor in listOf(0, 1)) {
            var asked = 0; var sent = 0
            runCatching {
                SmartCleanup.complete(Provider.GROQ.endpoint, Provider.GROQ.model, Provider.GROQ, "k", "s", "u", 1_000L, allowed = { asked++ < liveFor }) { _, _, _, _, _ ->
                    sent++; throw CloudLlm.HttpError(400)
                }
            }
            assertEquals(liveFor, sent)
        }
    }
}
