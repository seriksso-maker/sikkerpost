package no.steinar.mailpulse

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

/** MailPulse-fargene: hvitt arbeidsområde, lysegrått sidepanel, blå aksent og grønt for «trygt». */
object MP {
    val accent = Color(0xFF2563EB)
    val accentDark = Color(0xFF60A5FA)
    val good = Color(0xFF15803D)
    val warn = Color(0xFFC2410C)
    val warnSoft = Color(0xFFFFF5DB)
    val warnText = Color(0xFF5C3D00)
    val avatarColors = listOf(0xFFC026D3, 0xFF4F46E5, 0xFF0284C7, 0xFF059669, 0xFFD97706, 0xFFDC2626, 0xFF7C3AED, 0xFF0D9488).map { Color(it) }

    fun avatarColor(name: String): Color {
        var sum = 0
        for (c in name) sum = (sum * 31 + c.code) and 0xFFFF
        return avatarColors[sum % avatarColors.size]
    }

    fun initials(name: String): String {
        val parts = name.replace(Regex("[<>\"]"), " ").split(Regex("[\\s@._-]+")).filter { it.isNotBlank() && it[0].isLetterOrDigit() }
        return when {
            parts.isEmpty() -> "?"
            parts.size == 1 -> parts[0].take(1).uppercase()
            else -> (parts[0].take(1) + parts[1].take(1)).uppercase()
        }
    }

    fun folderColor(kind: FolderKind) = when (kind) {
        FolderKind.INBOX -> accent
        FolderKind.DRAFTS -> Color(0xFF64748B)
        FolderKind.SENT -> Color(0xFF0284C7)
        FolderKind.FLAGGED -> Color(0xFFD97706)
        FolderKind.ARCHIVE, FolderKind.ALL -> Color(0xFF0D9488)
        FolderKind.JUNK -> Color(0xFFEA580C)
        FolderKind.TRASH -> Color(0xFFDC2626)
        FolderKind.OTHER -> Color(0xFF7C3AED)
    }

    private val nb = Locale("nb", "NO")
    private val time = DateTimeFormatter.ofPattern("HH:mm", nb)
    private val weekday = DateTimeFormatter.ofPattern("EEE", nb)
    private val dayMonth = DateTimeFormatter.ofPattern("d. MMM", nb)
    private val full = DateTimeFormatter.ofPattern("d. MMM yyyy", nb)
    private val long = DateTimeFormatter.ofPattern("EEEE d. MMMM yyyy 'kl.' HH:mm", nb)

    fun shortDate(ms: Long): String {
        if (ms <= 0) return ""
        val dt = Instant.ofEpochMilli(ms).atZone(ZoneId.systemDefault())
        val today = LocalDate.now()
        val d = dt.toLocalDate()
        return when {
            d == today -> dt.format(time)
            d.isAfter(today.minusDays(6)) -> dt.format(weekday)
            d.year == today.year -> dt.format(dayMonth)
            else -> dt.format(full)
        }
    }

    fun longDate(ms: Long): String =
        if (ms <= 0) "" else Instant.ofEpochMilli(ms).atZone(ZoneId.systemDefault()).format(long).replaceFirstChar { it.uppercase() }
}

@Composable
fun MailPulseTheme(content: @Composable () -> Unit) {
    val dark = isSystemInDarkTheme()
    val colors = if (dark) darkColorScheme(
        primary = MP.accentDark,
        onPrimary = Color(0xFF0B1F44),
        primaryContainer = Color(0xFF1E3354),
        onPrimaryContainer = Color(0xFFDCE8FF),
        secondaryContainer = Color(0xFF263C5C),
        background = Color(0xFF1E1E1E),
        surface = Color(0xFF1E1E1E),
        surfaceContainerLow = Color(0xFF232323),
        surfaceContainer = Color(0xFF262626),
        surfaceVariant = Color(0xFF2E2E2E),
        outlineVariant = Color(0xFF383838),
    ) else lightColorScheme(
        primary = MP.accent,
        onPrimary = Color.White,
        primaryContainer = Color(0xFFE8F1FD),
        onPrimaryContainer = Color(0xFF1D4ED8),
        secondaryContainer = Color(0xFFE3EDFB),
        background = Color.White,
        surface = Color.White,
        surfaceContainerLow = Color(0xFFF7F7F5),
        surfaceContainer = Color(0xFFF7F7F5),
        surfaceVariant = Color(0xFFF1F1EF),
        outlineVariant = Color(0xFFE7E7E4),
    )
    MaterialTheme(colorScheme = colors, content = content)
}
