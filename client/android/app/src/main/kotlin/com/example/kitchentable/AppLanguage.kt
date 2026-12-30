package com.example.kitchentable

import android.content.Context

private fun Context.languagePreferences() =
    getSharedPreferences("kitchentable_language", Context.MODE_PRIVATE)

internal fun Context.appLanguage() =
    if (languagePreferences().getString("locale", null) == "en") "en" else "ru"

internal fun Context.selectLanguage(code: String): Boolean {
    if (appLanguage() == code) return false
    languagePreferences().edit().putString("locale", code).apply()
    return true
}

internal fun Context.localized(ru: String, en: String) = if (appLanguage() == "en") en else ru
