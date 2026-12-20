@file:OptIn(ExperimentalMaterial3Api::class)

package no.steinar.mailpulse

import android.annotation.SuppressLint
import android.content.Intent
import android.net.Uri
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.Forward
import androidx.compose.material.icons.automirrored.filled.Reply
import androidx.compose.material.icons.automirrored.filled.ReplyAll
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.outlined.Archive
import androidx.compose.material.icons.outlined.AttachFile
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Image
import androidx.compose.material.icons.outlined.MarkEmailUnread
import androidx.compose.material.icons.outlined.StarBorder
import androidx.compose.material.icons.outlined.Verified
import androidx.compose.material.icons.outlined.Warning
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.AssistChip
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.FileProvider
import java.io.File

@Composable
fun ReadScreen(vm: MailViewModel, screen: Screen.Read) {
    val m = screen.message
    val path = screen.folder
    val context = LocalContext.current
    val snacks = rememberSnacks(vm)
    val folderKind = vm.folders.firstOrNull { it.path == path }?.kind
    var more by remember { mutableStateOf(false) }
    var moveDialog by remember { mutableStateOf(false) }
    var pendingLink by remember { mutableStateOf<Uri?>(null) }
    var showImages by remember { mutableStateOf(vm.imagesAllowed(m.fromAddress)) }
    var saving by remember { mutableStateOf<Attachment?>(null) }
    val body = vm.body?.takeIf { it.uid == m.uid }

    val saveLauncher = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/octet-stream")) { uri ->
        val a = saving
        if (uri != null && a != null) {
            runCatching { context.contentResolver.openOutputStream(uri)?.use { it.write(a.data) } }
                .onSuccess { Toast.makeText(context, "Lagret ${a.name}", Toast.LENGTH_SHORT).show() }
                .onFailure { Toast.makeText(context, "Kunne ikke lagre vedlegget.", Toast.LENGTH_LONG).show() }
        }
        saving = null
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = {},
                navigationIcon = { IconButton(onClick = { vm.back() }) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Tilbake") } },
                actions = {
                    IconButton(onClick = { vm.archive(m, path) }) { Icon(Icons.Outlined.Archive, "Arkiver") }
                    IconButton(onClick = { vm.delete(m, path) }) { Icon(Icons.Outlined.Delete, "Slett") }
                    IconButton(onClick = { vm.setSeen(m, false, path); vm.back() }) { Icon(Icons.Outlined.MarkEmailUnread, "Merk som ulest") }
                    Box {
                        IconButton(onClick = { more = true }) { Icon(Icons.Filled.MoreVert, "Mer") }
                        DropdownMenu(expanded = more, onDismissRequest = { more = false }) {
                            DropdownMenuItem(
                                text = { Text(if (m.flagged) "Fjern stjerne" else "Gi stjerne") },
                                leadingIcon = { Icon(if (m.flagged) Icons.Filled.Star else Icons.Outlined.StarBorder, null) },
                                onClick = { more = false; vm.setFlagged(m, !m.flagged, path) },
                            )
                            DropdownMenuItem(text = { Text("Flytt til …") }, onClick = { more = false; moveDialog = true })
                            if (folderKind == FolderKind.JUNK) {
                                DropdownMenuItem(text = { Text("Ikke spam") }, onClick = { more = false; vm.notSpam(m, path) })
                            } else {
                                DropdownMenuItem(text = { Text("Merk som spam") }, onClick = { more = false; vm.markSpam(m, path) })
                            }
                        }
                    }
                },
            )
        },
        bottomBar = {
            Surface(tonalElevation = 2.dp) {
                Row(
                    Modifier.fillMaxWidth().navigationBarsPadding().padding(horizontal = 12.dp, vertical = 8.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    OutlinedButton(onClick = { vm.reply(m, path, all = false) }, Modifier.weight(1f)) {
                        Icon(Icons.AutoMirrored.Filled.Reply, null, Modifier.size(18.dp)); Spacer(Modifier.width(6.dp)); Text("Svar")
                    }
                    OutlinedButton(onClick = { vm.reply(m, path, all = true) }, Modifier.weight(1f)) {
                        Icon(Icons.AutoMirrored.Filled.ReplyAll, null, Modifier.size(18.dp)); Spacer(Modifier.width(6.dp)); Text("Alle")
                    }
                    OutlinedButton(onClick = { vm.forward(m) }, Modifier.weight(1f)) {
                        Icon(Icons.AutoMirrored.Filled.Forward, null, Modifier.size(18.dp)); Spacer(Modifier.width(6.dp)); Text("Videre")
                    }
                }
            }
        },
        snackbarHost = { SnackbarHost(snacks) },
    ) { pad ->
        Column(Modifier.padding(pad).fillMaxSize()) {
            Header(vm, m, body, folderKind, path)
            when {
                body == null && vm.bodyError != null -> Text(vm.bodyError!!, Modifier.padding(16.dp), color = MaterialTheme.colorScheme.error)
                body == null -> Box(Modifier.fillMaxWidth().padding(32.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
                else -> {
                    if (body.attachments.isNotEmpty()) {
                        LazyRow(
                            Modifier.fillMaxWidth().padding(vertical = 4.dp),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            contentPadding = androidx.compose.foundation.layout.PaddingValues(horizontal = 16.dp),
                        ) {
                            items(body.attachments) { a ->
                                AttachmentChip(a, onOpen = { openAttachment(context, a) }, onSave = { saving = a; saveLauncher.launch(a.name) })
                            }
                        }
                    }
                    val html = body.html
                    if (html != null) {
                        if (!showImages && hasRemoteContent(html)) {
                            Row(
                                Modifier.fillMaxWidth().background(MaterialTheme.colorScheme.surfaceVariant).padding(horizontal = 16.dp, vertical = 4.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Icon(Icons.Outlined.Image, null, Modifier.size(18.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
                                Spacer(Modifier.width(8.dp))
                                Text("Bilder er ikke lastet ned", Modifier.weight(1f), style = Typo.bodySmall)
                                TextButton(onClick = { showImages = true }) { Text("Vis") }
                                TextButton(onClick = { vm.allowImages(m.fromAddress); showImages = true }) { Text("Alltid") }
                            }
                        }
                        SafeHtml(html, showImages, onLink = { u ->
                            if (u.scheme == "mailto") vm.compose(to = Uri.decode(u.schemeSpecificPart.substringBefore('?')))
                            else if (u.scheme == "tel") openUrl(context, u.toString())
                            else pendingLink = u
                        }, modifier = Modifier.fillMaxWidth().weight(1f))
                    } else {
                        SelectionContainer(Modifier.weight(1f).verticalScroll(rememberScrollState())) {
                            Text(body.text.ifBlank { "(Ingen tekst)" }, Modifier.padding(16.dp), style = Typo.bodyLarge)
                        }
                    }
                }
            }
        }
    }

    pendingLink?.let { uri ->
        AlertDialog(
            onDismissRequest = { pendingLink = null },
            title = { Text("Åpne lenke?") },
            text = {
                Column {
                    Text("Lenken går til:")
                    Spacer(Modifier.height(6.dp))
                    Text(uri.host ?: uri.toString(), fontWeight = FontWeight.Bold)
                    linkWarnings(uri).forEach { w ->
                        Spacer(Modifier.height(6.dp))
                        Text("⚠️ $w", color = androidx.compose.ui.graphics.Color(0xFFB42318), style = Typo.bodySmall)
                    }
                    Spacer(Modifier.height(6.dp))
                    Text(uri.toString(), style = Typo.bodySmall, maxLines = 4, overflow = TextOverflow.Ellipsis)
                }
            },
            confirmButton = { TextButton(onClick = { pendingLink = null; openUrl(context, uri.toString()) }) { Text("Åpne") } },
            dismissButton = { TextButton(onClick = { pendingLink = null }) { Text("Avbryt") } },
        )
    }

    if (moveDialog) {
        AlertDialog(
            onDismissRequest = { moveDialog = false },
            title = { Text("Flytt til") },
            text = {
                LazyColumn(Modifier.heightIn(max = 400.dp)) {
                    items(vm.folders.filter { it.path != path }) { f ->
                        Row(
                            Modifier.fillMaxWidth()
                                .padding(start = (f.depth * 16).dp)
                                .clickable { moveDialog = false; vm.moveTo(m, f.path, path) }
                                .padding(vertical = 12.dp, horizontal = 8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Icon(folderIcon(f.kind), null, tint = MP.folderColor(f.kind))
                            Spacer(Modifier.width(12.dp))
                            Text(f.name)
                        }
                    }
                }
            },
            confirmButton = {},
            dismissButton = { TextButton(onClick = { moveDialog = false }) { Text("Avbryt") } },
        )
    }
}


@Composable
private fun Header(vm: MailViewModel, m: MessageSummary, body: MessageBody?, kind: FolderKind?, path: String) {
    val auth = Safety.authStatus(m.authResults, Safety.domain(m.fromAddress))
    val warnings = remember(m.uid) { Safety.warnings(m, vm.known) }
    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
        Text(m.subject, style = Typo.titleLarge, fontWeight = FontWeight.SemiBold)
        Spacer(Modifier.height(12.dp))
        Row(verticalAlignment = Alignment.CenterVertically) {
            Avatar(m.displayFrom, 40.dp)
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(m.displayFrom, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                    if (auth == AuthStatus.PASS) {
                        Spacer(Modifier.width(4.dp))
                        Icon(Icons.Outlined.Verified, "Bekreftet avsender", Modifier.size(16.dp), tint = MP.good)
                    }
                }
                Text(m.fromAddress, style = Typo.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                body?.to?.takeIf { it.isNotBlank() }?.let {
                    Text("Til: $it", style = Typo.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
        }
        Text(MP.longDate(m.date), style = Typo.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(top = 6.dp))
        if (kind == FolderKind.JUNK) {
            Notice("Denne ligger i søppelpost. Er den ikke spam, trykk «Ikke spam», så lærer filteret av det.", "Ikke spam") { vm.notSpam(m, path) }
        }
        if (warnings.isNotEmpty()) {
            Notice(warnings.joinToString("\n"), null, null)
        }
        Spacer(Modifier.height(8.dp))
    }
    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
}

@Composable
private fun Notice(text: String, action: String?, onAction: (() -> Unit)?) {
    Row(
        Modifier.fillMaxWidth().padding(top = 10.dp).background(MP.warnSoft, RoundedCornerShape(10.dp)).padding(10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(Icons.Outlined.Warning, null, tint = MP.warn, modifier = Modifier.size(20.dp))
        Spacer(Modifier.width(8.dp))
        Text(text, Modifier.weight(1f), style = Typo.bodySmall, color = MP.warnText)
        if (action != null && onAction != null) TextButton(onClick = onAction) { Text(action) }
    }
}

@Composable
private fun AttachmentChip(a: Attachment, onOpen: () -> Unit, onSave: () -> Unit) {
    var menu by remember { mutableStateOf(false) }
    Box {
        AssistChip(
            onClick = { menu = true },
            label = { Text("${a.name} · ${sizeText(a.data.size)}", maxLines = 1, overflow = TextOverflow.Ellipsis) },
            leadingIcon = { Icon(Icons.Outlined.AttachFile, null, Modifier.size(16.dp)) },
        )
        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
            DropdownMenuItem(text = { Text("Åpne") }, onClick = { menu = false; onOpen() })
            DropdownMenuItem(text = { Text("Lagre …") }, onClick = { menu = false; onSave() })
        }
    }
}

private val dangerous = setOf("apk", "xapk", "apks", "apkm", "aab", "dex", "exe", "bat", "cmd", "com", "js", "vbs", "jar",
    "scr", "msi", "ps1", "sh", "hta", "lnk", "html", "htm", "shtml", "xhtml", "mht", "mhtml", "svg")

private fun openAttachment(context: android.content.Context, a: Attachment) {
    val ext = a.name.substringAfterLast('.', "").lowercase()
    if (ext in dangerous) {
        Toast.makeText(context, "Av sikkerhetshensyn åpnes ikke programfiler. Lagre den hvis du stoler på avsenderen.", Toast.LENGTH_LONG).show()
        return
    }
    runCatching {
        val dir = File(context.cacheDir, "vedlegg").apply { mkdirs() }
        dir.listFiles()?.forEach { it.delete() }
        val safeName = a.name.replace(Regex("[/\\\\:*?\"<>|]"), "_").ifBlank { "vedlegg" }
        val f = File(dir, safeName)
        f.writeBytes(a.data)
        val uri = FileProvider.getUriForFile(context, context.packageName + ".files", f)
        val type = a.mime.takeIf { it != "application/octet-stream" }
            ?: android.webkit.MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext) ?: "*/*"
        val intent = Intent(Intent.ACTION_VIEW).setDataAndType(uri, type).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        context.startActivity(Intent.createChooser(intent, "Åpne ${a.name}"))
    }.onFailure { Toast.makeText(context, "Fant ingen app som kan åpne vedlegget.", Toast.LENGTH_LONG).show() }
}

private val remoteRegex = Regex("""(src|background|srcset)\s*=\s*["']?\s*(https?:)?//|url\(\s*["']?\s*(https?:)?//""", RegexOption.IGNORE_CASE)
fun hasRemoteContent(html: String) = remoteRegex.containsMatchIn(html)

private fun wrapHtml(html: String, allowImages: Boolean): String {
    val clean = html
        .replace(Regex("<script[\\s\\S]*?</script>", RegexOption.IGNORE_CASE), "")
        .replace(Regex("<meta[^>]+http-equiv\\s*=\\s*[\"']?refresh[^>]*>", RegexOption.IGNORE_CASE), "")
    val remote = if (allowImages) " https: http:" else ""
    val csp = "default-src 'none'; img-src data:$remote; style-src 'unsafe-inline'$remote; font-src data:$remote; media-src 'none'; frame-src 'none'; form-action 'none'"
    return """<!DOCTYPE html><html><head><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="$csp">
<meta name="viewport" content="width=device-width, initial-scale=1">
<style>
html,body{margin:0;padding:0;background:#fff;color:#1f1f1f}
body{padding:12px 16px;font-family:sans-serif;font-size:15px;line-height:1.45;overflow-wrap:anywhere;word-wrap:break-word}
img{max-width:100%!important;height:auto!important}
pre{white-space:pre-wrap}
blockquote{margin-left:0;padding-left:10px;border-left:3px solid #d0d7e2;color:#555}
a{color:#2563EB}
</style></head><body>$clean</body></html>"""
}

@SuppressLint("SetJavaScriptEnabled")
@Composable
fun SafeHtml(html: String, allowImages: Boolean, onLink: (Uri) -> Unit, modifier: Modifier = Modifier) {
    val link by rememberUpdatedState(onLink)
    val doc = remember(html, allowImages) { wrapHtml(html, allowImages) }
    AndroidView(
        modifier = modifier,
        factory = { c ->
            WebView(c).apply {
                settings.javaScriptEnabled = false
                settings.allowFileAccess = false
                settings.allowContentAccess = false
                settings.domStorageEnabled = false
                settings.javaScriptCanOpenWindowsAutomatically = false
                settings.setSupportMultipleWindows(false)
                settings.setSupportZoom(true)
                settings.builtInZoomControls = true
                settings.displayZoomControls = false
                settings.loadWithOverviewMode = true
                settings.useWideViewPort = true
                settings.saveFormData = false
                setBackgroundColor(android.graphics.Color.WHITE)
                webViewClient = object : WebViewClient() {
                    override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                        val u = request.url
                        if (u.scheme == "http" || u.scheme == "https" || u.scheme == "mailto" || u.scheme == "tel") link(u)
                        return true
                    }
                }
            }
        },
        update = { wv ->
            if (wv.tag != doc) {
                wv.tag = doc
                wv.settings.blockNetworkImage = !allowImages
                wv.settings.blockNetworkLoads = !allowImages
                wv.loadDataWithBaseURL(null, doc, "text/html", "utf-8", null)
            }
        },
    )
}

/** Kjennetegn på lenker som ofte brukes i svindel (phishing). */
fun linkWarnings(uri: Uri): List<String> {
    val w = mutableListOf<String>()
    if (uri.scheme == "http") w += "Lenken er ikke kryptert (http)."
    if (uri.userInfo != null) w += "Adressen inneholder «@». Alt før @ er pynt, du havner egentlig på ${uri.host}."
    val host = (uri.host ?: "").lowercase()
    if (host.split('.').any { it.startsWith("xn--") } || host.any { it.code > 127 })
        w += "Nettstedsnavnet har spesielle bokstaver som kan ligne på et kjent navn."
    if (host.matches(Regex("[0-9.]+")) || host.contains(':')) w += "Lenken går til en IP-adresse (bare tall), ikke et vanlig nettstedsnavn."
    if (host in setOf("bit.ly", "tinyurl.com", "t.co", "goo.gl", "ow.ly", "is.gd", "buff.ly", "rebrand.ly", "cutt.ly", "shorturl.at", "rb.gy"))
        w += "Dette er en forkortet lenke. Du ser ikke hvor den egentlig ender."
    return w
}
