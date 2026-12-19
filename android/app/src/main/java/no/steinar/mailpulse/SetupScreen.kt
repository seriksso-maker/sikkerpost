@file:OptIn(ExperimentalMaterial3Api::class)

package no.steinar.mailpulse

import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.outlined.Lock
import androidx.compose.material.icons.outlined.Visibility
import androidx.compose.material.icons.outlined.VisibilityOff
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp

@Composable
fun SetupScreen(vm: MailViewModel) {
    val context = LocalContext.current
    var provider by remember { mutableStateOf(Provider.GMAIL) }
    var name by remember { mutableStateOf("") }
    var email by remember { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    var showPassword by remember { mutableStateOf(false) }
    var advanced by remember { mutableStateOf(false) }
    var imapHost by remember { mutableStateOf(Provider.GMAIL.imapHost) }
    var imapPort by remember { mutableStateOf("993") }
    var smtpHost by remember { mutableStateOf(Provider.GMAIL.smtpHost) }
    var smtpPort by remember { mutableStateOf(Provider.GMAIL.smtpPort.toString()) }
    var username by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<String?>(null) }

    fun applyProvider(p: Provider, mail: String) {
        val domain = mail.substringAfter('@', "").trim().lowercase()
        if (p == Provider.OTHER) {
            imapHost = if (domain.isNotEmpty()) "imap.$domain" else ""
            smtpHost = if (domain.isNotEmpty()) "smtp.$domain" else ""
        } else {
            imapHost = p.imapHost
            smtpHost = p.smtpHost
        }
        imapPort = "993"
        smtpPort = p.smtpPort.toString()
    }

    fun guessProvider(mail: String): Provider? {
        val d = mail.substringAfter('@', "").lowercase()
        return when {
            d == "gmail.com" || d == "googlemail.com" -> Provider.GMAIL
            d in setOf("outlook.com", "hotmail.com", "live.com", "msn.com", "outlook.no", "hotmail.no", "live.no") -> Provider.OUTLOOK
            d in setOf("icloud.com", "me.com", "mac.com") -> Provider.ICLOUD
            else -> null
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Legg til e-postkonto") },
                navigationIcon = {
                    if (vm.accounts.isNotEmpty()) IconButton(onClick = { vm.back() }) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Tilbake") }
                },
            )
        },
    ) { pad ->
        Column(
            Modifier.padding(pad).fillMaxSize().imePadding().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            if (vm.accounts.isEmpty()) {
                Text("Velkommen til MailPulse", style = Typo.headlineSmall, fontWeight = FontWeight.Bold, color = MaterialTheme.colorScheme.primary)
                Text("Appen kobler seg rett til e-posten din. Ingenting går via andre servere, og passordet lagres kryptert på telefonen.",
                    style = Typo.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Text("Hvor har du e-posten?", fontWeight = FontWeight.SemiBold)
            Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Provider.entries.forEach { p ->
                    FilterChip(selected = provider == p, onClick = { provider = p; applyProvider(p, email) }, label = { Text(p.label) })
                }
            }
            OutlinedTextField(name, { name = it }, label = { Text("Ditt navn (vises for mottakerne)") }, singleLine = true, modifier = Modifier.fillMaxWidth())
            OutlinedTextField(
                email,
                {
                    email = it.trim()
                    guessProvider(email)?.let { g -> if (g != provider) { provider = g; applyProvider(g, email) } }
                    if (provider == Provider.OTHER) applyProvider(provider, email)
                },
                label = { Text("E-postadresse") },
                singleLine = true,
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Email),
                modifier = Modifier.fillMaxWidth(),
            )
            OutlinedTextField(
                password, { password = it },
                label = { Text(if (provider == Provider.GMAIL || provider == Provider.ICLOUD) "App-passord" else "Passord") },
                singleLine = true,
                visualTransformation = if (showPassword) VisualTransformation.None else PasswordVisualTransformation(),
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
                trailingIcon = {
                    IconButton(onClick = { showPassword = !showPassword }) {
                        Icon(if (showPassword) Icons.Outlined.VisibilityOff else Icons.Outlined.Visibility, "Vis passord")
                    }
                },
                modifier = Modifier.fillMaxWidth(),
            )
            when (provider) {
                Provider.GMAIL -> Hint("Gmail krever et app-passord (16 bokstaver), ikke det vanlige passordet. Totrinnsbekreftelse må være på.",
                    "Lag app-passord") { openUrl(context, "https://myaccount.google.com/apppasswords") }
                Provider.ICLOUD -> Hint("iCloud krever et app-spesifikt passord.", "Lag passord") { openUrl(context, "https://account.apple.com") }
                Provider.OUTLOOK -> Hint("Microsoft har slått av vanlig passord for mange Outlook-kontoer. Virker det ikke, er det derfor.", null, null)
                else -> {}
            }
            TextButton(onClick = { advanced = !advanced }) { Text(if (advanced) "Skjul serverinnstillinger" else "Vis serverinnstillinger") }
            if (advanced) {
                OutlinedTextField(username, { username = it.trim() }, label = { Text("Brukernavn (tomt = e-postadressen)") }, singleLine = true, modifier = Modifier.fillMaxWidth())
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(imapHost, { imapHost = it.trim() }, label = { Text("Innkommende (IMAP)") }, singleLine = true, modifier = Modifier.weight(1f))
                    OutlinedTextField(imapPort, { imapPort = it.filter(Char::isDigit) }, label = { Text("Port") }, singleLine = true,
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number), modifier = Modifier.width(90.dp))
                }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(smtpHost, { smtpHost = it.trim() }, label = { Text("Utgående (SMTP)") }, singleLine = true, modifier = Modifier.weight(1f))
                    OutlinedTextField(smtpPort, { smtpPort = it.filter(Char::isDigit) }, label = { Text("Port") }, singleLine = true,
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number), modifier = Modifier.width(90.dp))
                }
                Text("Port 993 og 465 er kryptert fra start. Port 587 krever kryptering (STARTTLS) før passordet sendes.",
                    style = Typo.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            problem?.let { Text(it, color = MaterialTheme.colorScheme.error) }
            Button(
                onClick = {
                    problem = null
                    if (!email.contains('@') || password.isBlank() || imapHost.isBlank() || smtpHost.isBlank()) {
                        problem = "Fyll inn e-postadresse, passord og servere."
                        return@Button
                    }
                    busy = true
                    val account = Account(
                        email = email.lowercase(),
                        name = name.trim(),
                        username = username.ifBlank { email.lowercase() },
                        imapHost = imapHost, imapPort = imapPort.toIntOrNull() ?: 993,
                        smtpHost = smtpHost, smtpPort = smtpPort.toIntOrNull() ?: 587,
                    )
                    vm.addAccount(account, password.replace(" ", "").takeIf { provider == Provider.GMAIL } ?: password) { err ->
                        busy = false
                        problem = err
                    }
                },
                enabled = !busy,
                modifier = Modifier.fillMaxWidth().height(50.dp),
            ) {
                if (busy) {
                    CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp, color = MaterialTheme.colorScheme.onPrimary)
                    Spacer(Modifier.width(10.dp))
                    Text("Kobler til …")
                } else Text("Koble til")
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Outlined.Lock, null, Modifier.size(16.dp), tint = MP.good)
                Spacer(Modifier.width(6.dp))
                Text("Bare krypterte tilkoblinger. Serverens sertifikat sjekkes alltid.", style = Typo.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Spacer(Modifier.height(24.dp))
        }
    }
}

@Composable
private fun Hint(text: String, action: String?, onAction: (() -> Unit)?) {
    Column {
        Text(text, style = Typo.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        if (action != null && onAction != null) TextButton(onClick = onAction) { Text(action) }
    }
}
