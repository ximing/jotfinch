package plus.aimo.jotfinch

import android.content.res.Configuration
import org.junit.Assert.assertEquals
import org.junit.Test

class ThemeTest {
    @Test fun fromKeyResolvesValidAndFallbackValues() {
        assertEquals(ThemeMode.SYSTEM, ThemeMode.fromKey("system"))
        assertEquals(ThemeMode.LIGHT, ThemeMode.fromKey("light"))
        assertEquals(ThemeMode.DARK, ThemeMode.fromKey("dark"))
        assertEquals(ThemeMode.SYSTEM, ThemeMode.fromKey(null))
        assertEquals(ThemeMode.SYSTEM, ThemeMode.fromKey(""))
        assertEquals(ThemeMode.SYSTEM, ThemeMode.fromKey("LIGHT"))
        assertEquals(ThemeMode.SYSTEM, ThemeMode.fromKey("unknown"))
    }

    @Test fun overrideUiModeSetsNightBitsWhilePreservingOtherBits() {
        val baseType = Configuration.UI_MODE_TYPE_NORMAL
        val carType = Configuration.UI_MODE_TYPE_CAR
        val nightYes = baseType or Configuration.UI_MODE_NIGHT_YES
        val nightNo = carType or Configuration.UI_MODE_NIGHT_NO
        val nightUndefined = carType or Configuration.UI_MODE_NIGHT_UNDEFINED

        // SYSTEM leaves all bits untouched.
        assertEquals(nightYes, overrideUiMode(nightYes, ThemeMode.SYSTEM))
        assertEquals(nightNo, overrideUiMode(nightNo, ThemeMode.SYSTEM))
        assertEquals(nightUndefined, overrideUiMode(nightUndefined, ThemeMode.SYSTEM))

        // LIGHT forces UI_MODE_NIGHT_NO while preserving UI mode type bits.
        val lightFromDark = overrideUiMode(nightYes, ThemeMode.LIGHT)
        assertEquals(Configuration.UI_MODE_NIGHT_NO, lightFromDark and Configuration.UI_MODE_NIGHT_MASK)
        assertEquals(baseType, lightFromDark and Configuration.UI_MODE_TYPE_MASK)

        val lightFromUndefined = overrideUiMode(nightUndefined, ThemeMode.LIGHT)
        assertEquals(Configuration.UI_MODE_NIGHT_NO, lightFromUndefined and Configuration.UI_MODE_NIGHT_MASK)
        assertEquals(carType, lightFromUndefined and Configuration.UI_MODE_TYPE_MASK)

        // DARK forces UI_MODE_NIGHT_YES while preserving UI mode type bits.
        val darkFromLight = overrideUiMode(nightNo, ThemeMode.DARK)
        assertEquals(Configuration.UI_MODE_NIGHT_YES, darkFromLight and Configuration.UI_MODE_NIGHT_MASK)
        assertEquals(carType, darkFromLight and Configuration.UI_MODE_TYPE_MASK)

        val darkFromUndefined = overrideUiMode(nightUndefined, ThemeMode.DARK)
        assertEquals(Configuration.UI_MODE_NIGHT_YES, darkFromUndefined and Configuration.UI_MODE_NIGHT_MASK)
        assertEquals(carType, darkFromUndefined and Configuration.UI_MODE_TYPE_MASK)
    }
}
