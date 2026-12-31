package sport.app.ui

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color

// 固定配色，不跟随壁纸取色：这样每台手机、每次截图看到的颜色都一样。
private val Light = lightColorScheme(
    primary = Color(0xFF0B6B4F),
    onPrimary = Color(0xFFFFFFFF),
    primaryContainer = Color(0xFFC9EBDD),
    onPrimaryContainer = Color(0xFF00201A),
    secondary = Color(0xFF4A635A),
    onSecondary = Color(0xFFFFFFFF),
    secondaryContainer = Color(0xFFDCE8E1),
    onSecondaryContainer = Color(0xFF07201A),
    error = Color(0xFFB3261E),
    onError = Color(0xFFFFFFFF),
    errorContainer = Color(0xFFF9DEDC),
    onErrorContainer = Color(0xFF410E0B),
    background = Color(0xFFF7FAF8),
    onBackground = Color(0xFF191C1B),
    surface = Color(0xFFF7FAF8),
    onSurface = Color(0xFF191C1B),
    surfaceVariant = Color(0xFFE3E9E6),
    onSurfaceVariant = Color(0xFF404945),
    outline = Color(0xFF707975),
    surfaceContainerLowest = Color(0xFFFFFFFF),
    surfaceContainerLow = Color(0xFFF1F5F2),
    surfaceContainer = Color(0xFFEBEFEC),
    surfaceContainerHigh = Color(0xFFE5E9E6),
    surfaceContainerHighest = Color(0xFFDFE4E1),
)

private val Dark = darkColorScheme(
    primary = Color(0xFF7FD8B8),
    onPrimary = Color(0xFF00382B),
    primaryContainer = Color(0xFF00513F),
    onPrimaryContainer = Color(0xFFC9EBDD),
    secondary = Color(0xFFB1CCC1),
    onSecondary = Color(0xFF1C352D),
    secondaryContainer = Color(0xFF334B43),
    onSecondaryContainer = Color(0xFFDCE8E1),
    error = Color(0xFFF2B8B5),
    onError = Color(0xFF601410),
    errorContainer = Color(0xFF8C1D18),
    onErrorContainer = Color(0xFFF9DEDC),
    background = Color(0xFF111413),
    onBackground = Color(0xFFE1E3E1),
    surface = Color(0xFF111413),
    onSurface = Color(0xFFE1E3E1),
    surfaceVariant = Color(0xFF404945),
    onSurfaceVariant = Color(0xFFC0C9C4),
    outline = Color(0xFF8A938F),
    surfaceContainerLowest = Color(0xFF0B0F0E),
    surfaceContainerLow = Color(0xFF191C1B),
    surfaceContainer = Color(0xFF1D201F),
    surfaceContainerHigh = Color(0xFF272B29),
    surfaceContainerHighest = Color(0xFF323634),
)

@Composable
fun SportTheme(content: @Composable () -> Unit) {
    MaterialTheme(colorScheme = if (isSystemInDarkTheme()) Dark else Light, content = content)
}
