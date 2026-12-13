@file:OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class)

package no.steinar.mailpulse

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Menu
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.outlined.AttachFile
import androidx.compose.material.icons.outlined.PersonAdd
import androidx.compose.material.icons.outlined.Refresh
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material.icons.outlined.SystemUpdate
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExtendedFloatingActionButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalDrawerSheet
import androidx.compose.material3.ModalNavigationDrawer
import androidx.compose.material3.NavigationDrawerItem
import androidx.compose.material3.NavigationDrawerItemDefaults
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.DrawerValue
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.material3.rememberDrawerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch

@Composable
fun MailboxScreen(vm: MailViewModel) {
    val drawer = rememberDrawerState(DrawerValue.Closed)
    val scope = rememberCoroutineScope()
    val snacks = rememberSnacks(vm)
    val context = LocalContext.current

    ModalNavigationDrawer(
        drawerState = drawer,
        drawerContent = {
            ModalDrawerSheet(drawerContainerColor = MaterialTheme.colorScheme.surfaceContainerLow) {
                Sidebar(vm) { scope.launch { drawer.close() } }
            }
        },
    ) {
        Scaffold(
            topBar = {
                if (vm.searchActive) SearchTopBar(vm)
                else TopAppBar(
                    title = {
                        Column {
                            Text(vm.folderTitle, fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            vm.active?.let {
                                Text(it.email, style = Typo.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
                            }
                        }
                    },
                    navigationIcon = {
                        IconButton(onClick = { scope.launch { drawer.open() } }) { Icon(Icons.Filled.Menu, "Mapper og kontoer") }
                    },
                    actions = {
                        IconButton(onClick = { vm.searchActive = true }) { Icon(Icons.Filled.Search, "Søk") }
                        IconButton(onClick = { vm.refresh(full = true) }) { Icon(Icons.Outlined.Refresh, "Hent e-post") }
                    },
                )
            },
            floatingActionButton = {
                ExtendedFloatingActionButton(
                    onClick = { vm.compose() },
                    text = { Text("Ny e-post") },
                    icon = { Icon(Icons.Filled.Edit, null) },
                    containerColor = MaterialTheme.colorScheme.primary,
                    contentColor = MaterialTheme.colorScheme.onPrimary,
                )
            },
            snackbarHost = { SnackbarHost(snacks) },
        ) { pad ->
            val list = vm.searchResults ?: vm.messages
            PullToRefreshBox(
                isRefreshing = vm.loading && list.isNotEmpty(),
                onRefresh = { vm.refresh(full = true) },
                modifier = Modifier.padding(pad).fillMaxSize(),
            ) {
                LazyColumn(Modifier.fillMaxSize()) {
                    vm.updateAvailable?.let {
                        item {
                            Card(
                                Modifier.fillMaxWidth().padding(12.dp),
                                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.primaryContainer),
                            ) {
                                Row(Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                                    Icon(Icons.Outlined.SystemUpdate, null, tint = MaterialTheme.colorScheme.primary)
                                    Spacer(Modifier.width(12.dp))
                                    Text("En ny versjon av MailPulse er klar.", Modifier.weight(1f))
                                    TextButton(onClick = { openUrl(context, MailViewModel.APK_URL) }) { Text("Last ned") }
                                }
                            }
                        }
                    }
                    if (list.isEmpty()) {
                        item {
                            Box(Modifier.fillMaxWidth().padding(top = 80.dp), contentAlignment = Alignment.Center) {
                                if (vm.loading) CircularProgressIndicator()
                                else Column(horizontalAlignment = Alignment.CenterHorizontally) {
                                    Text(
                                        if (vm.searchResults != null) "Ingen treff" else "Ingen e-post her",
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                    if (vm.searchResults == null) {
                                        TextButton(onClick = { vm.refresh(full = true) }) { Text("Hent på nytt") }
                                    }
                                }
                            }
                        }
                    }
                    items(list, key = { it.uid }) { m ->
                        MessageRow(vm, m)
                        HorizontalDivider(Modifier.padding(start = 70.dp), color = MaterialTheme.colorScheme.outlineVariant)
                    }
                    if (vm.hasMore && vm.searchResults == null && list.isNotEmpty()) {
                        item {
                            LaunchedEffect(list.size) { vm.loadMore() }
                            Box(Modifier.fillMaxWidth().padding(16.dp), contentAlignment = Alignment.Center) {
                                CircularProgressIndicator(Modifier.size(24.dp), strokeWidth = 2.dp)
                            }
                        }
                    }
                    item { Spacer(Modifier.height(96.dp)) }
                }
            }
        }
    }
}

@Composable
private fun SearchTopBar(vm: MailViewModel) {
    var query by remember { mutableStateOf("") }
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { focus.requestFocus() }
    TopAppBar(
        navigationIcon = {
            IconButton(onClick = { vm.closeSearch() }) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Lukk søk") }
        },
        title = {
            TextField(
                value = query,
                onValueChange = { query = it },
                placeholder = { Text("Søk i ${vm.folderTitle.lowercase()}") },
                singleLine = true,
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                keyboardActions = KeyboardActions(onSearch = { vm.search(query) }),
                colors = TextFieldDefaults.colors(
                    focusedContainerColor = Color.Transparent,
                    unfocusedContainerColor = Color.Transparent,
                    focusedIndicatorColor = Color.Transparent,
                    unfocusedIndicatorColor = Color.Transparent,
                ),
                modifier = Modifier.fillMaxWidth().focusRequester(focus),
            )
        },
        actions = {
            IconButton(onClick = { vm.search(query) }) { Icon(Icons.Filled.Search, "Søk") }
        },
    )
}

@Composable
private fun MessageRow(vm: MailViewModel, m: MessageSummary) {
    var menu by remember { mutableStateOf(false) }
    val unread = !m.seen
    val isJunk = vm.currentFolder?.kind == FolderKind.JUNK
    Box {
        Row(
            Modifier
                .fillMaxWidth()
                .combinedClickable(onClick = { vm.open(m) }, onLongClick = { menu = true })
                .padding(horizontal = 16.dp, vertical = 12.dp),
        ) {
            Avatar(m.displayFrom)
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    if (unread) {
                        Box(Modifier.size(8.dp).background(MaterialTheme.colorScheme.primary, CircleShape))
                        Spacer(Modifier.width(6.dp))
                    }
                    Text(
                        m.displayFrom,
                        Modifier.weight(1f),
                        fontWeight = if (unread) FontWeight.Bold else FontWeight.Medium,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    if (m.hasAttachments) {
                        Icon(Icons.Outlined.AttachFile, "Vedlegg", Modifier.size(15.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
                        Spacer(Modifier.width(4.dp))
                    }
                    if (m.flagged) {
                        Icon(Icons.Filled.Star, "Stjerne", Modifier.size(15.dp), tint = Color(0xFFD97706))
                        Spacer(Modifier.width(4.dp))
                    }
                    Text(
                        MP.shortDate(m.date),
                        style = Typo.labelMedium,
                        color = if (unread) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                Spacer(Modifier.height(2.dp))
                Text(
                    m.subject,
                    style = Typo.bodyMedium,
                    fontWeight = if (unread) FontWeight.SemiBold else FontWeight.Normal,
                    color = if (unread) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
            DropdownMenuItem(text = { Text(if (unread) "Merk som lest" else "Merk som ulest") }, onClick = { menu = false; vm.setSeen(m, unread) })
            DropdownMenuItem(text = { Text(if (m.flagged) "Fjern stjerne" else "Gi stjerne") }, onClick = { menu = false; vm.setFlagged(m, !m.flagged) })
            DropdownMenuItem(text = { Text("Arkiver") }, onClick = { menu = false; vm.archive(m) })
            if (isJunk) DropdownMenuItem(text = { Text("Ikke spam") }, onClick = { menu = false; vm.notSpam(m) })
            else DropdownMenuItem(text = { Text("Merk som spam") }, onClick = { menu = false; vm.markSpam(m) })
            DropdownMenuItem(text = { Text("Slett") }, onClick = { menu = false; vm.delete(m) })
        }
    }
}

@Composable
private fun Sidebar(vm: MailViewModel, close: () -> Unit) {
    Column(Modifier.verticalScroll(rememberScrollState()).padding(vertical = 16.dp)) {
        Text(
            "MailPulse",
            style = Typo.titleLarge,
            fontWeight = FontWeight.Bold,
            color = MaterialTheme.colorScheme.primary,
            modifier = Modifier.padding(horizontal = 24.dp, vertical = 8.dp),
        )
        for (a in vm.accounts) {
            val isActive = a.email == vm.active?.email
            Row(
                Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 12.dp, vertical = 4.dp)
                    .background(
                        if (isActive) MaterialTheme.colorScheme.surfaceVariant else Color.Transparent,
                        RoundedCornerShape(12.dp),
                    )
                    .clickable { if (!isActive) { vm.switchAccount(a.email); close() } }
                    .padding(horizontal = 12.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Avatar(a.name.ifBlank { a.email }, 32.dp)
                Spacer(Modifier.width(12.dp))
                Column(Modifier.weight(1f)) {
                    Text(a.name.ifBlank { a.email }, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (a.name.isNotBlank()) Text(a.email, style = Typo.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
            if (isActive) {
                if (vm.folders.isEmpty() && vm.loading) {
                    Box(Modifier.fillMaxWidth().padding(16.dp), contentAlignment = Alignment.Center) {
                        CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                    }
                }
                for (f in vm.folders) {
                    NavigationDrawerItem(
                        label = { Text(f.name, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                        icon = { Icon(folderIcon(f.kind), null, tint = MP.folderColor(f.kind)) },
                        badge = { if (f.unread > 0) Text(f.unread.toString(), fontWeight = FontWeight.SemiBold) },
                        selected = f.path == vm.folder,
                        onClick = { vm.selectFolder(f.path); close() },
                        colors = NavigationDrawerItemDefaults.colors(selectedContainerColor = MaterialTheme.colorScheme.secondaryContainer),
                        modifier = Modifier.padding(start = (12 + f.depth * 16).dp, end = 12.dp).height(46.dp),
                    )
                }
            }
        }
        HorizontalDivider(Modifier.padding(vertical = 12.dp, horizontal = 24.dp))
        NavigationDrawerItem(
            label = { Text("Legg til konto") },
            icon = { Icon(Icons.Outlined.PersonAdd, null) },
            selected = false,
            onClick = { close(); vm.push(Screen.Setup) },
            modifier = Modifier.padding(horizontal = 12.dp),
        )
        NavigationDrawerItem(
            label = { Text("Innstillinger") },
            icon = { Icon(Icons.Outlined.Settings, null) },
            selected = false,
            onClick = { close(); vm.push(Screen.Settings) },
            modifier = Modifier.padding(horizontal = 12.dp),
        )
        Spacer(Modifier.height(12.dp))
        Row(Modifier.padding(horizontal = 24.dp), horizontalArrangement = Arrangement.Start) {
            Text("Utviklet av Grøtbekklia AS", style = Typo.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
fun SimpleButton(text: String, onClick: () -> Unit, modifier: Modifier = Modifier, enabled: Boolean = true) {
    Button(onClick = onClick, enabled = enabled, modifier = modifier) { Text(text) }
}
