package no.steinar.mailpulse

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.compose.runtime.Composable
import androidx.compose.runtime.key

class MainActivity : ComponentActivity() {
    private val vm: MailViewModel by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        if (savedInstanceState == null) handle(intent)
        setContent { MailPulseTheme { App(vm) } }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handle(intent)
    }

    /** Åpner skrivevinduet når noen trykker på en e-postlenke (mailto:) i en annen app. */
    private fun handle(i: Intent?) {
        val data = i?.data ?: return
        if (data.scheme != "mailto" || vm.active == null) return
        val ssp = data.schemeSpecificPart ?: ""
        val to = ssp.substringBefore('?')
        val query = ssp.substringAfter('?', "")
        val params = query.split('&').mapNotNull {
            val k = it.substringBefore('=', "")
            if (k.isEmpty()) null else k.lowercase() to Uri.decode(it.substringAfter('='))
        }.toMap()
        vm.compose(to = to, subject = params["subject"] ?: "", text = params["body"] ?: "")
    }
}

@Composable
fun App(vm: MailViewModel) {
    BackHandler(enabled = vm.stack.size > 1) { vm.back() }
    key(vm.stack.size) {
        when (val s = vm.screen) {
            Screen.Mailbox -> MailboxScreen(vm)
            Screen.Setup -> SetupScreen(vm)
            Screen.Settings -> SettingsScreen(vm)
            is Screen.Help -> HelpScreen(vm, s.page)
            is Screen.Read -> ReadScreen(vm, s)
            is Screen.Compose -> ComposeScreen(vm, s.draft)
        }
    }
}
