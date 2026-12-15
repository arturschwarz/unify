package de.arturschwarz.unify.ui

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import de.arturschwarz.unify.core.Prefs
import de.arturschwarz.unify.core.Preferences

/**
 * Unify's Material 3 colour schemes ("Acid Lime"), tonal palettes around the lime #E3FF77: the dark
 * scheme keeps the lime as its primary on the #131313 ground, the light one an olive of the same hue
 * on #F5F5F5 with the lime as its primary container. Every colour role is set, so the components'
 * own defaults (the navigation bar's indicator, switches, chips, sliders) follow the scheme.
 */
private val DarkScheme = darkColorScheme(
    primary = Color(0xFFE3FF77), onPrimary = Color(0xFF283500),
    primaryContainer = Color(0xFF3D4C00), onPrimaryContainer = Color(0xFFE3FF77),
    inversePrimary = Color(0xFF546600),
    secondary = Color(0xFFC3CAA5), onSecondary = Color(0xFF2D3317),
    secondaryContainer = Color(0xFF434A2B), onSecondaryContainer = Color(0xFFDFE6C0),
    tertiary = Color(0xFFA0D0C7), onTertiary = Color(0xFF003731),
    tertiaryContainer = Color(0xFF1F4E48), onTertiaryContainer = Color(0xFFBCECE3),
    background = Color(0xFF131313), onBackground = Color(0xFFF5F5F5),
    surface = Color(0xFF131313), onSurface = Color(0xFFF5F5F5),
    surfaceVariant = Color(0xFF45483B), onSurfaceVariant = Color(0xFFC6C8B6),
    surfaceTint = Color(0xFFE3FF77),
    inverseSurface = Color(0xFFE5E2E1), inverseOnSurface = Color(0xFF313030),
    error = Color(0xFFFFB4AB), onError = Color(0xFF690005),
    errorContainer = Color(0xFF93000A), onErrorContainer = Color(0xFFFFDAD6),
    outline = Color(0xFF909282), outlineVariant = Color(0xFF45483B),
    scrim = Color(0xFF000000),
    surfaceBright = Color(0xFF393939), surfaceDim = Color(0xFF131313),
    surfaceContainerLowest = Color(0xFF0E0E0E), surfaceContainerLow = Color(0xFF1B1B1B),
    surfaceContainer = Color(0xFF1F1F1F), surfaceContainerHigh = Color(0xFF2A2A2A),
    surfaceContainerHighest = Color(0xFF353535),
)

private val LightScheme = lightColorScheme(
    primary = Color(0xFF546600), onPrimary = Color(0xFFFFFFFF),
    primaryContainer = Color(0xFFE3FF77), onPrimaryContainer = Color(0xFF181E00),
    inversePrimary = Color(0xFFB9D45A),
    secondary = Color(0xFF5B6145), onSecondary = Color(0xFFFFFFFF),
    secondaryContainer = Color(0xFFE0E6C2), onSecondaryContainer = Color(0xFF191E08),
    tertiary = Color(0xFF39665F), onTertiary = Color(0xFFFFFFFF),
    tertiaryContainer = Color(0xFFBCECE3), onTertiaryContainer = Color(0xFF00201C),
    background = Color(0xFFF5F5F5), onBackground = Color(0xFF131313),
    surface = Color(0xFFF5F5F5), onSurface = Color(0xFF131313),
    surfaceVariant = Color(0xFFE2E4D0), onSurfaceVariant = Color(0xFF46483B),
    surfaceTint = Color(0xFF546600),
    inverseSurface = Color(0xFF313030), inverseOnSurface = Color(0xFFF3F0EF),
    error = Color(0xFFBA1A1A), onError = Color(0xFFFFFFFF),
    errorContainer = Color(0xFFFFDAD6), onErrorContainer = Color(0xFF410002),
    outline = Color(0xFF767869), outlineVariant = Color(0xFFC6C8B6),
    scrim = Color(0xFF000000),
    surfaceBright = Color(0xFFF5F5F5), surfaceDim = Color(0xFFDADADA),
    surfaceContainerLowest = Color(0xFFFFFFFF), surfaceContainerLow = Color(0xFFF0F0F0),
    surfaceContainer = Color(0xFFEBEBEB), surfaceContainerHigh = Color(0xFFE5E5E5),
    surfaceContainerHighest = Color(0xFFDFDFDF),
)

/** The Material 3 shape scale. */
private val UnifyShapes = Shapes(
    extraSmall = RoundedCornerShape(4.dp),
    small = RoundedCornerShape(8.dp),
    medium = RoundedCornerShape(12.dp),
    large = RoundedCornerShape(16.dp),
    extraLarge = RoundedCornerShape(28.dp),
)

/**
 * The scheme's roles under the names the screens use: the ground and its text, the primary as text
 * and symbols ([ink]) and as a filled control ([accent]), and the surface containers.
 */
data class Palette(val scheme: ColorScheme, val dark: Boolean) {
    val background: Color get() = scheme.surface
    val text: Color get() = scheme.onSurface
    val ink: Color get() = scheme.primary
    val raised: Color get() = scheme.surfaceContainer
    val accent: Color get() = scheme.primary
    val onAccent: Color get() = scheme.onPrimary
    val accentDeep: Color get() = scheme.primaryContainer
    val onAccentDeep: Color get() = scheme.onPrimaryContainer
    val card: Color get() = scheme.surfaceContainerHigh
    val secondary: Color get() = scheme.onSurfaceVariant
    val separator: Color get() = scheme.outlineVariant
}

val DarkPalette = Palette(DarkScheme, true)
val LightPalette = Palette(LightScheme, false)

val LocalPalette = staticCompositionLocalOf { DarkPalette }

object Theme {
    val palette: Palette @Composable get() = LocalPalette.current
}

/** Whether the app is light or dark: as the system is set, or always one of them. */
enum class AppearanceMode(val label: String) {
    system("System"), light("Light"), dark("Dark");

    companion object {
        var current by mutableStateOf(saved())
            private set

        private fun saved(): AppearanceMode = runCatching { valueOf(Prefs.string(Preferences.APPEARANCE) ?: "system") }.getOrDefault(system)

        fun set(mode: AppearanceMode) {
            current = mode
            Prefs.setString(Preferences.APPEARANCE, mode.name)
        }
    }
}

@Composable
fun UnifyTheme(content: @Composable () -> Unit) {
    val dark = when (AppearanceMode.current) {
        AppearanceMode.system -> isSystemInDarkTheme()
        AppearanceMode.light -> false
        AppearanceMode.dark -> true
    }
    val palette = if (dark) DarkPalette else LightPalette
    CompositionLocalProvider(LocalPalette provides palette) {
        MaterialTheme(colorScheme = palette.scheme, shapes = UnifyShapes) {
            // Text outside a surface (the introduction, the large player) takes the ground's text colour.
            CompositionLocalProvider(LocalContentColor provides palette.text, content = content)
        }
    }
}
