@file:OptIn(ExperimentalMaterial3Api::class)

package no.steinar.mailpulse

import android.net.Uri
import android.provider.OpenableColumns
import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.Send
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.outlined.AttachFile
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.InputChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp

private const val MAX_ATTACHMENTS = 20 * 1024 * 1024

@Composable
fun ComposeScreen(vm: MailViewModel, draft: Draft) {
    val context = LocalContext.current
    var from by remember { mutableStateOf(draft.fromEmail) }
    var to by remember { mutableStateOf(draft.to) }
    var cc by remember { mutableStateOf(draft.cc) }
    var showCc by remember { mutableStateOf(draft.cc.isNotBlank()) }
    var subject by remember { mutableStateOf(draft.subject) }
    var body by remember { mutableStateOf(draft.body) }
    val attachments = remember { mutableStateListOf<OutAttachment>().apply { addAll(draft.attachments) } }
    var sending by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<String?>(null) }
    var confirmDiscard by remember { mutableStateOf(false) }
    var fromMenu by remember { mutableStateOf(false) }

    val changed = to != draft.to || subject != draft.subject || body != draft.body || attachments.size != draft.attachments.size
    fun close() { if (changed && !sending) confirmDiscard = true else vm.back() }
    BackHandler { close() }

    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris: List<Uri> ->
        for (uri in uris) {
            runCatching {
                var name = "vedlegg"
                context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                    if (c.moveToFirst()) c.getString(0)?.let { name = it }
                }
                val bytes = context.contentResolver.openInputStream(uri)?.use { it.readBytes() } ?: return@runCatching
                if (attachments.sumOf { it.data.size } + bytes.size > MAX_ATTACHMENTS) {
                    Toast.makeText(context, "Vedleggene kan til sammen være høyst 20 MB.", Toast.LENGTH_LONG).show()
                    return@runCatching
                }
                val mime = context.contentResolver.getType(uri) ?: "application/octet-stream"
                attachments += OutAttachment(name, mime, bytes)
            }.onFailure { Toast.makeText(context, "Kunne ikke legge ved filen.", Toast.LENGTH_LONG).show() }
        }
    }

    fun send() {
        if (to.isBlank()) { problem = "Skriv inn minst én mottaker."; return }
        val bad = to.split(',', ';').map { it.trim() }.filter { it.isNotEmpty() }
            .filter { Safety.emailAddresses(it).isEmpty() }
        if (bad.isNotEmpty()) { problem = "Dette ser ikke ut som en e-postadresse: ${bad.first()}"; return }
        sending = true
        vm.send(
            draft.copy(fromEmail = from, to = to.trim(), cc = if (showCc) cc.trim() else "", subject = subject, body = body, attachments = attachments.toList())
        ) { err ->
            sending = false
            problem = err
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(if (draft.answering != null) "Svar" else "Ny e-post") },
                navigationIcon = { IconButton(onClick = { close() }) { Icon(Icons.Filled.Close, "Lukk") } },
                actions = {
                    IconButton(onClick = { picker.launch(arrayOf("*/*")) }) { Icon(Icons.Outlined.AttachFile, "Legg ved") }
                    if (sending) {
                        Box(Modifier.size(48.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator(Modifier.size(22.dp), strokeWidth = 2.dp) }
                    } else {
                        IconButton(onClick = { send() }) { Icon(Icons.AutoMirrored.Filled.Send, "Send", tint = MaterialTheme.colorScheme.primary) }
                    }
                },
            )
        },
    ) { pad ->
        Column(Modifier.padding(pad).fillMaxSize().imePadding().verticalScroll(rememberScrollState())) {
            if (vm.accounts.size > 1) {
                Box {
                    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text("Fra: ", color = MaterialTheme.colorScheme.onSurfaceVariant)
                        TextButton(onClick = { fromMenu = true }) { Text(from, maxLines = 1, overflow = TextOverflow.Ellipsis) }
                    }
                    DropdownMenu(expanded = fromMenu, onDismissRequest = { fromMenu = false }) {
                        vm.accounts.forEach { a -> DropdownMenuItem(text = { Text(a.email) }, onClick = { from = a.email; fromMenu = false }) }
                    }
                }
                HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
            }
            Field("Til", to, { to = it }, KeyboardType.Email, trailing = {
                if (!showCc) TextButton(onClick = { showCc = true }) { Text("Kopi") }
            })
            if (showCc) Field("Kopi", cc, { cc = it }, KeyboardType.Email)
            Field("Emne", subject, { subject = it }, KeyboardType.Text)
            if (attachments.isNotEmpty()) {
                Row(
                    Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp, vertical = 4.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    attachments.toList().forEach { a ->
                        InputChip(
                            selected = false,
                            onClick = { attachments.remove(a) },
                            label = { Text("${a.name} · ${sizeText(a.data.size)}", maxLines = 1) },
                            trailingIcon = { Icon(Icons.Filled.Close, "Fjern", Modifier.size(16.dp)) },
                        )
                    }
                }
                HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
            }
            TextField(
                value = body,
                onValueChange = { body = it },
                placeholder = { Text("Skriv e-posten her") },
                minLines = 12,
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
                colors = transparentField(),
                modifier = Modifier.fillMaxWidth(),
            )
        }
    }

    problem?.let {
        AlertDialog(
            onDismissRequest = { problem = null },
            title = { Text("Kunne ikke sende") },
            text = { Text(it) },
            confirmButton = { TextButton(onClick = { problem = null }) { Text("OK") } },
        )
    }
    if (confirmDiscard) {
        AlertDialog(
            onDismissRequest = { confirmDiscard = false },
            title = { Text("Forkaste e-posten?") },
            text = { Text("Det du har skrevet blir ikke lagret.") },
            confirmButton = { TextButton(onClick = { confirmDiscard = false; vm.back() }) { Text("Forkast") } },
            dismissButton = { TextButton(onClick = { confirmDiscard = false }) { Text("Fortsett å skrive") } },
        )
    }
}

@Composable
fun transparentField() = TextFieldDefaults.colors(
    focusedContainerColor = Color.Transparent,
    unfocusedContainerColor = Color.Transparent,
    disabledContainerColor = Color.Transparent,
    focusedIndicatorColor = Color.Transparent,
    unfocusedIndicatorColor = Color.Transparent,
)

@Composable
private fun Field(
    label: String,
    value: String,
    onChange: (String) -> Unit,
    type: KeyboardType,
    trailing: @Composable (() -> Unit)? = null,
) {
    TextField(
        value = value,
        onValueChange = onChange,
        prefix = { Text("$label: ", color = MaterialTheme.colorScheme.onSurfaceVariant) },
        singleLine = true,
        keyboardOptions = KeyboardOptions(
            keyboardType = type,
            capitalization = if (type == KeyboardType.Text) KeyboardCapitalization.Sentences else KeyboardCapitalization.None,
        ),
        trailingIcon = trailing,
        colors = transparentField(),
        modifier = Modifier.fillMaxWidth(),
    )
    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
}
