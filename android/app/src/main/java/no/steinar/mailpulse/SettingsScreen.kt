@file:OptIn(ExperimentalMaterial3Api::class)

package no.steinar.mailpulse

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.PersonAdd
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp

@Composable
fun SettingsScreen(vm: MailViewModel) {
    val context = LocalContext.current
    var removing by remember { mutableStateOf<Account?>(null) }
    var resetSpam by remember { mutableStateOf(false) }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Innstillinger") },
                navigationIcon = { IconButton(onClick = { vm.back() }) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Tilbake") } },
            )
        },
    ) { pad ->
        Column(Modifier.padding(pad).fillMaxSize().verticalScroll(rememberScrollState())) {
            Section("Kontoer")
            vm.accounts.forEach { a ->
                ListItem(
                    headlineContent = { Text(a.name.ifBlank { a.email }) },
                    supportingContent = { Text("${a.email}\n${a.imapHost}") },
                    leadingContent = { Avatar(a.name.ifBlank { a.email }, 36.dp) },
                    trailingContent = { IconButton(onClick = { removing = a }) { Icon(Icons.Outlined.Delete, "Fjern konto") } },
                )
            }
            ListItem(
                headlineContent = { Text("Legg til konto") },
                leadingContent = { Icon(Icons.Outlined.PersonAdd, null) },
                modifier = Modifier.clickableItem { vm.push(Screen.Setup) },
            )
            HorizontalDivider()

            Section("Spamfilter")
            ListItem(
                headlineContent = { Text("Flytt spam til søppelpost automatisk") },
                supportingContent = { Text("Filteret lærer av det du merker som spam og «Ikke spam». Alt skjer på telefonen.") },
                trailingContent = { Switch(checked = vm.spam.autoMove, onCheckedChange = { vm.spam.autoMove = it }) },
            )
            Text("Hvor lett skal filteret slå til?", Modifier.padding(horizontal = 16.dp), style = Typo.bodyMedium)
            SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(16.dp)) {
                val all = SpamFilter.Strength.entries
                all.forEachIndexed { i, s ->
                    SegmentedButton(
                        selected = vm.spam.strength == s,
                        onClick = { vm.spam.strength = s },
                        shape = SegmentedButtonDefaults.itemShape(i, all.size),
                    ) { Text(s.label) }
                }
            }
            val learned = "Har lært av ${vm.spam.spamCount.intValue} spam og ${vm.spam.hamCount.intValue} vanlige e-poster." +
                if (!vm.spam.isTrained) " Ordfilteret starter når det har sett minst ${SpamFilter.MIN} av hver." else ""
            Text(learned, Modifier.padding(horizontal = 16.dp), style = Typo.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            TextButton(onClick = { resetSpam = true }, Modifier.padding(horizontal = 8.dp)) { Text("Nullstill spamfilteret") }
            HorizontalDivider()

            Section("Lesing")
            ListItem(
                headlineContent = { Text("Last alltid ned bilder") },
                supportingContent = { Text("Av som standard. Bilder fra nettet kan avsløre at du har åpnet e-posten.") },
                trailingContent = { Switch(checked = vm.alwaysLoadImages, onCheckedChange = { vm.alwaysLoadImages = it }) },
            )
            HorizontalDivider()

            Section("Om SentIQ")
            ListItem(
                headlineContent = { Text("Hjelp") },
                supportingContent = { Text("Slik bruker du SentIQ") },
                modifier = Modifier.clickableItem { vm.push(Screen.Help("hjelp")) },
            )
            ListItem(
                headlineContent = { Text("Personvernerklæring") },
                supportingContent = { Text("SentIQ sender ingenting til oss. Alt lagres på telefonen.") },
                modifier = Modifier.clickableItem { vm.push(Screen.Help("personvern")) },
            )
            ListItem(
                headlineContent = { Text("Kontakt oss") },
                supportingContent = { Text("steinar@eriksson.no") },
                modifier = Modifier.clickableItem { openUrl(context, "mailto:steinar@eriksson.no?subject=SentIQ") },
            )
            ListItem(
                headlineContent = { Text("Versjon ${BuildConfig.VERSION_NAME} (bygg ${BuildConfig.VERSION_CODE})") },
                supportingContent = { Text("Utviklet av Grøtbekklia AS") },
            )
            ListItem(
                headlineContent = { Text(if (vm.updateAvailable != null) "Last ned ny versjon (bygg ${vm.updateAvailable})" else "Last ned nyeste versjon") },
                supportingContent = { Text("Åpner nedlastingen i nettleseren. Installer over den gamle, så beholdes kontoene.") },
                modifier = Modifier.clickableItem { openUrl(context, MailViewModel.APK_URL) },
            )
            Spacer(Modifier.height(32.dp))
        }
    }

    removing?.let { a ->
        AlertDialog(
            onDismissRequest = { removing = null },
            title = { Text("Fjerne ${a.email}?") },
            text = { Text("Kontoen og passordet fjernes fra telefonen. E-posten på serveren røres ikke.") },
            confirmButton = { TextButton(onClick = { removing = null; vm.removeAccount(a.email) }) { Text("Fjern") } },
            dismissButton = { TextButton(onClick = { removing = null }) { Text("Avbryt") } },
        )
    }
    if (resetSpam) {
        AlertDialog(
            onDismissRequest = { resetSpam = false },
            title = { Text("Nullstille spamfilteret?") },
            text = { Text("Alt filteret har lært, slettes. Det begynner å lære på nytt neste gang innboksen hentes.") },
            confirmButton = { TextButton(onClick = { resetSpam = false; vm.spam.reset() }) { Text("Nullstill") } },
            dismissButton = { TextButton(onClick = { resetSpam = false }) { Text("Avbryt") } },
        )
    }
}

@Composable
private fun Section(title: String) {
    Text(
        title,
        Modifier.padding(start = 16.dp, top = 20.dp, bottom = 4.dp),
        style = Typo.titleSmall,
        fontWeight = FontWeight.SemiBold,
        color = MaterialTheme.colorScheme.primary,
    )
}

private fun Modifier.clickableItem(onClick: () -> Unit): Modifier = this.clickable(onClick = onClick)
