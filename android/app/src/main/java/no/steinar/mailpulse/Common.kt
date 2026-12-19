package no.steinar.mailpulse

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.widget.Toast
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Send
import androidx.compose.material.icons.outlined.AllInbox
import androidx.compose.material.icons.outlined.Archive
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Drafts
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material.icons.outlined.Inbox
import androidx.compose.material.icons.outlined.Report
import androidx.compose.material.icons.outlined.StarBorder
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.SnackbarResult
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

@Composable
fun Avatar(name: String, size: Dp = 42.dp) {
    Box(
        Modifier.size(size).background(MP.avatarColor(name), CircleShape),
        contentAlignment = Alignment.Center,
    ) {
        Text(MP.initials(name), color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = (size.value * 0.38f).sp)
    }
}

fun folderIcon(kind: FolderKind): ImageVector = when (kind) {
    FolderKind.INBOX -> Icons.Outlined.Inbox
    FolderKind.DRAFTS -> Icons.Outlined.Drafts
    FolderKind.SENT -> Icons.AutoMirrored.Outlined.Send
    FolderKind.FLAGGED -> Icons.Outlined.StarBorder
    FolderKind.ARCHIVE -> Icons.Outlined.Archive
    FolderKind.ALL -> Icons.Outlined.AllInbox
    FolderKind.JUNK -> Icons.Outlined.Report
    FolderKind.TRASH -> Icons.Outlined.Delete
    FolderKind.OTHER -> Icons.Outlined.Folder
}

fun openUrl(context: Context, url: String) {
    try {
        context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    } catch (e: ActivityNotFoundException) {
        Toast.makeText(context, "Fant ingen app som kan åpne lenken.", Toast.LENGTH_LONG).show()
    }
}

fun sizeText(bytes: Int): String = when {
    bytes < 1024 -> "$bytes B"
    bytes < 1024 * 1024 -> "${bytes / 1024} kB"
    else -> String.format(java.util.Locale("nb", "NO"), "%.1f MB", bytes / 1048576.0)
}

/** Viser beskjeder og feil fra appen nederst på skjermen. */
@Composable
fun rememberSnacks(vm: MailViewModel): SnackbarHostState {
    val host = remember { SnackbarHostState() }
    val s = vm.snack
    LaunchedEffect(s) {
        if (s != null) {
            val r = host.showSnackbar(
                s.text, s.actionLabel,
                duration = if (s.actionLabel != null) SnackbarDuration.Long else SnackbarDuration.Short,
            )
            if (r == SnackbarResult.ActionPerformed) s.action?.invoke()
            if (vm.snack === s) vm.snack = null
        }
    }
    val e = vm.error
    LaunchedEffect(e) {
        if (e != null) {
            host.showSnackbar(e, withDismissAction = true, duration = SnackbarDuration.Long)
            if (vm.error == e) vm.error = null
        }
    }
    return host
}

val Typo @Composable get() = MaterialTheme.typography
