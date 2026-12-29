package com.local.kinostream.data

import org.json.JSONObject

fun JSONObject.optCleanString(key: String): String {
    if (!has(key) || isNull(key)) return ""
    val value = optString(key, "").trim()
    return if (value.equals("null", ignoreCase = true)) "" else value
}

fun JSONObject.optNullableString(key: String): String? =
    optCleanString(key).ifEmpty { null }

fun JSONObject.optSafeDouble(key: String, fallback: Double): Double {
    if (!has(key) || isNull(key)) return fallback
    val value = optDouble(key, fallback)
    return if (value.isNaN() || value.isInfinite()) fallback else value
}

private val kpPosterIdRegex = Regex("""/kp/(\d+)\.(?:jpg|jpeg|png|webp)""", RegexOption.IGNORE_CASE)

private val knownKpIdsByKey: Map<String, Int> = mapOf(
    "builtin_s279" to 4324441
)

fun extractKinopoiskId(normalizedKey: String, posterURL: String?): Int? {
    knownKpIdsByKey[normalizedKey]?.let { return it }
    if (normalizedKey.startsWith("kp_")) {
        normalizedKey.removePrefix("kp_").toIntOrNull()?.let { return it }
    }
    if (!posterURL.isNullOrEmpty()) {
        val match = kpPosterIdRegex.find(posterURL)
        match?.groupValues?.getOrNull(1)?.toIntOrNull()?.let { return it }
    }
    return null
}
