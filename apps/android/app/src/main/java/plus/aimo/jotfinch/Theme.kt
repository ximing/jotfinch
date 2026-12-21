package plus.aimo.jotfinch

import android.app.Activity
import android.content.Context
import android.content.res.Configuration
import androidx.core.view.WindowCompat

private const val APPEARANCE_PREFS = "appearance"
private const val THEME_KEY = "theme"

enum class ThemeMode(val key: String, val label: String) {
    SYSTEM("system", "跟随系统"),
    LIGHT("light", "浅色"),
    DARK("dark", "深色");

    companion object {
        fun fromKey(key: String?): ThemeMode =
            entries.firstOrNull { it.key == key } ?: SYSTEM
    }
}

fun overrideUiMode(currentUiMode: Int, mode: ThemeMode): Int = when (mode) {
    ThemeMode.SYSTEM -> currentUiMode
    ThemeMode.LIGHT -> (currentUiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or Configuration.UI_MODE_NIGHT_NO
    ThemeMode.DARK -> (currentUiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or Configuration.UI_MODE_NIGHT_YES
}

fun Context.themeMode(): ThemeMode =
    ThemeMode.fromKey(getSharedPreferences(APPEARANCE_PREFS, Context.MODE_PRIVATE).getString(THEME_KEY, null))

fun Context.setThemeMode(mode: ThemeMode) {
    getSharedPreferences(APPEARANCE_PREFS, Context.MODE_PRIVATE).edit().putString(THEME_KEY, mode.key).apply()
}

fun Context.withThemeMode(): Context {
    val mode = themeMode()
    if (mode == ThemeMode.SYSTEM) return this
    val config = Configuration(resources.configuration)
    config.uiMode = overrideUiMode(config.uiMode, mode)
    return createConfigurationContext(config)
}

fun Activity.applyActivityTheme() {
    setTheme(if (dark) R.style.AppTheme_Dark else R.style.AppTheme_Light)
}

fun Activity.applySystemBars() {
    @Suppress("DEPRECATION")
    run {
        window.statusBarColor = paper
        window.navigationBarColor = paper
    }
    WindowCompat.getInsetsController(window, window.decorView).apply {
        isAppearanceLightStatusBars = !dark
        isAppearanceLightNavigationBars = !dark
    }
}
