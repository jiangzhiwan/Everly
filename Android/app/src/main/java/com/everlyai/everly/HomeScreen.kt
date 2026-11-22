package com.everlyai.everly

import android.app.AlertDialog
import android.content.Context
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.ScrollView
import android.widget.Toast
import com.everlyai.everly.cloud.AccountData
import com.everlyai.everly.cloud.CloudFailure
import com.everlyai.everly.data.Character
import com.everlyai.everly.data.CharacterDraft
import com.everlyai.everly.data.Conversation
import com.everlyai.everly.data.ConversationKind
import com.everlyai.everly.data.FocusedHistory
import com.everlyai.everly.data.LocalSnapshot
import com.everlyai.everly.data.LocalRepository
import com.everlyai.everly.data.Moment
import com.everlyai.everly.data.MomentVisibility
import com.everlyai.everly.data.RelationshipStage
import com.everlyai.everly.data.RelationshipStatus
import com.everlyai.everly.design.EverlyDesign
import com.everlyai.everly.design.messageId
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

internal class HomeScreen(
    internal val design: EverlyDesign,
    internal val email: String,
    internal val app: EverlyApplication,
    internal val repository: LocalRepository,
    parentScope: CoroutineScope,
    private val onNavigationChanged: () -> Unit,
    private val pickCharacterCard: () -> Unit,
    internal val pickChatPhotos: (ChatPhotoSource, (ChatPhotoSelection) -> Unit) -> Unit,
    internal val pickChatDocuments: ((List<android.net.Uri>) -> Unit) -> Unit,
    internal val saveChatDocument: (String, String, (android.net.Uri?) -> Unit) -> Unit,
    private val exitDebugGuest: (() -> Unit)? = null,
) {
    internal val context: Context = design.context
    internal val scope = CoroutineScope(parentScope.coroutineContext + SupervisorJob(parentScope.coroutineContext[Job]))
    internal val isDebugGuest = exitDebugGuest != null
    private val root = FrameLayout(context)
    private val page = design.column()
    private val header = LinearLayout(context)
    private val content = FrameLayout(context)
    private var drawer: View? = null
    private var section = Section.MESSAGES
    private var detail: Detail? = null
    private var detailBack: (() -> Boolean)? = null
    private var overlayScope: CoroutineScope? = null
    private var renderedAccount = AccountData()
    private var loading = true
    private var loadFailed = false
    private var refreshJob: Job? = null
    private var query = ""
    private var rows: LinearLayout? = null
    private var snapshot = LocalSnapshot()

    val view: View get() = root

    init {
        header.gravity = Gravity.CENTER_VERTICAL
        header.setPadding(design.dp(8), 0, design.dp(8), 0)
        header.minimumHeight = design.dp(54)
        page.addView(header, LinearLayout.LayoutParams(-1, -2))
        page.addView(content, LinearLayout.LayoutParams(-1, 0, 1f))
        root.addView(page, FrameLayout.LayoutParams(-1, -1))
        showSection()
        reload()
    }

    fun renderAccount(account: AccountData) {
        renderedAccount = account
        if (detail == Detail.Account) {
            accountPage(account)
        } else if (section == Section.PROFILE && detail == null) {
            renderRows()
        }
    }

    fun destroy() = scope.cancel()

    fun canNavigateBack(): Boolean = drawer != null || detail != null || section != Section.MESSAGES

    fun back(): Boolean {
        if (drawer != null) { closeDrawer(); return true }
        if (detailBack?.invoke() == true) return true
        if (detail != null) { showSection(); reload(); return true }
        if (section != Section.MESSAGES) { navigate(Section.MESSAGES); return true }
        return false
    }

    internal fun showDetail(title: String, build: (CoroutineScope) -> View, back: (() -> Boolean)? = null) {
        detail = Detail.Other
        overlayScope?.cancel()
        val newScope = CoroutineScope(scope.coroutineContext + SupervisorJob(scope.coroutineContext[Job]))
        overlayScope = newScope
        detailBack = back
        closeDrawer()
        setHeader(title, true)
        content.removeAllViews()
        content.addView(build(newScope), FrameLayout.LayoutParams(-1, -1))
        onNavigationChanged()
    }

    internal fun showAccount() {
        detail = Detail.Account
        accountPage(renderedAccount)
        app.session.refreshAccount()
    }

    internal fun showProfile() = navigate(Section.PROFILE)

    internal fun leaveDetail() {
        showSection()
        reload()
    }

    internal fun operate(action: suspend () -> Unit) {
        scope.launch {
            try {
                action()
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: CloudFailure) {
                toast(failure.issue.messageId())
            } catch (_: Exception) {
                toast(R.string.operation_failed)
            }
        }
    }

    internal fun toast(message: Int) = Toast.makeText(context, message, Toast.LENGTH_SHORT).show()

    internal fun chatSenderName(): String = renderedAccount.profile?.nickname?.takeIf(String::isNotBlank)
        ?: context.getString(R.string.profile)

    internal fun formattedDate(time: Long): String = Instant.ofEpochMilli(time).atZone(ZoneId.systemDefault())
        .format(DateTimeFormatter.ofLocalizedDateTime(FormatStyle.SHORT))

    internal fun surface(): LinearLayout = design.column().apply {
        background = design.rounded(design.surface, design.alpha(design.rose, 52))
        setPadding(design.dp(14), design.dp(12), design.dp(14), design.dp(12))
    }

    internal fun scroll(column: LinearLayout) = ScrollView(context).apply {
        isFillViewport = true
        addView(column, FrameLayout.LayoutParams(-1, -2))
    }

    internal fun paddedColumn() = design.column().apply {
        setPadding(design.dp(16), design.dp(8), design.dp(16), design.dp(24))
    }

    internal fun input(hint: Int, value: String = "", multiline: Boolean = false, secret: Boolean = false) =
        EditText(context).apply {
            setHint(hint)
            inputType = InputType.TYPE_CLASS_TEXT or when {
                secret -> InputType.TYPE_TEXT_VARIATION_PASSWORD
                multiline -> InputType.TYPE_TEXT_FLAG_MULTI_LINE or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
                else -> InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
            }
            setTextColor(design.ink)
            setHintTextColor(design.muted)
            if (multiline) {
                minLines = 2
                maxLines = 6
            } else {
                setSingleLine(true)
            }
            setText(value)
            setPadding(design.dp(10), design.dp(10), design.dp(10), design.dp(10))
            minimumHeight = design.dp(48)
            background = design.rounded(design.cream, design.alpha(design.rose, 80))
        }

    private fun showSection() {
        detail = null
        detailBack = null
        overlayScope?.cancel()
        overlayScope = null
        val action = when (section) {
            Section.MESSAGES -> R.string.new_conversation to ::newConversation
            Section.CHARACTERS -> R.string.new_character to ::characterActions
            Section.MOMENTS -> R.string.new_moment to ::newMoment
            else -> null
        }
        setHeader(context.getString(section.title), false, action)
        val body = paddedColumn()
        if (section in searchableSections) {
            val search = input(R.string.search, query)
            search.addTextChangedListener(onChange { query = it; renderRows() })
            design.add(body, search)
        }
        rows = design.column().also { design.add(body, it, top = 12) }
        content.removeAllViews()
        content.addView(scroll(body), FrameLayout.LayoutParams(-1, -1))
        renderRows()
        onNavigationChanged()
    }

    private fun setHeader(title: String, back: Boolean, action: Pair<Int, () -> Unit>? = null) {
        header.removeAllViews()
        val left = design.button(if (back) R.string.back else R.string.menu) {
            if (back) this.back() else openDrawer()
        }.apply { text = if (back) "‹" else "☰"; textSize = 24f; contentDescription = context.getText(if (back) R.string.back else R.string.menu) }
        header.addView(left, LinearLayout.LayoutParams(design.dp(48), -2))
        header.addView(design.label(title, 21f, bold = true), LinearLayout.LayoutParams(0, -2, 1f))
        if (!back && section == Section.MESSAGES) {
            val search = design.button(R.string.search_chat_content, action = ::openContentSearch).apply {
                setCompoundDrawablesWithIntrinsicBounds(android.R.drawable.ic_menu_search, 0, 0, 0)
                compoundDrawableTintList = android.content.res.ColorStateList.valueOf(design.ink)
                text = ""
                contentDescription = context.getText(R.string.search_chat_content)
            }
            header.addView(search, LinearLayout.LayoutParams(design.dp(48), -2))
        }
        if (action != null) {
            val right = design.button(action.first, action = action.second).apply {
                text = "+"
                textSize = 24f
                contentDescription = context.getText(action.first)
            }
            header.addView(right, LinearLayout.LayoutParams(design.dp(48), -2))
        }
    }

    private fun openDrawer() {
        if (drawer != null) return
        val overlay = FrameLayout(context).apply {
            setBackgroundColor(0x66000000)
            setOnClickListener { closeDrawer() }
        }
        val sidebar = paddedColumn().apply {
            background = design.rounded(design.surfaceStrong, radius = 28)
            isClickable = true
        }
        design.brand(36, sidebar)
        design.add(sidebar, design.button(R.string.profile) { navigate(Section.PROFILE) }, top = 12)
        Section.entries.filter { it != Section.PROFILE }.forEach { item ->
            val button = design.button(item.title, prominent = item == section) { navigate(item) }.apply {
                gravity = Gravity.CENTER_VERTICAL or Gravity.START
                isSelected = item == section
            }
            design.add(sidebar, button, top = 4)
        }
        snapshot.conversations.take(12).forEach { conversation ->
            val history = design.button(R.string.messages) { openConversation(conversation) }.apply {
                gravity = Gravity.CENTER_VERTICAL or Gravity.START
                text = conversation.title
            }
            design.add(sidebar, history)
        }
        val width = (root.width * 0.76f).toInt().coerceAtMost(design.dp(330))
        overlay.addView(scroll(sidebar), FrameLayout.LayoutParams(width, -1, Gravity.START))
        root.addView(overlay, FrameLayout.LayoutParams(-1, -1))
        drawer = overlay
        onNavigationChanged()
    }

    private fun closeDrawer() {
        drawer?.let(root::removeView)
        drawer = null
        onNavigationChanged()
    }

    private fun navigate(section: Section) {
        closeDrawer()
        if (section != this.section) query = ""
        this.section = section
        showSection()
        reload()
    }

    internal fun reload() {
        refreshJob?.cancel()
        refreshJob = scope.launch {
            try {
                snapshot = repository.snapshot()
                loadFailed = false
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                loadFailed = true
            }
            loading = false
            if (detail == null) renderRows()
        }
    }

    private fun renderRows() {
        val list = rows ?: return
        list.removeAllViews()
        if (section == Section.PROFILE || section == Section.SETTINGS) {
            renderSettings(list)
            return
        }
        if (loading) {
            design.add(list, ProgressBar(context).apply { contentDescription = context.getText(R.string.loading) })
            return
        }
        if (loadFailed) {
            design.add(list, design.label(context.getText(R.string.operation_failed), tint = design.destructive))
            design.add(list, design.button(R.string.retry, action = ::reload))
            return
        }
        val hasRows = when (section) {
            Section.MESSAGES -> snapshot.conversations.filter { matches(it.title, it.preview) }.onEach {
                addRow(list, it.title, it.preview, click = { openConversation(it) }, hold = { conversationActions(it) })
            }.isNotEmpty()
            Section.CHARACTERS, Section.RELATIONSHIPS -> snapshot.characters.filter {
                (section == Section.CHARACTERS || !it.archived) && matches(it.draft.name, it.draft.status, it.draft.persona)
            }.onEach {
                val subtitle = if (section == Section.CHARACTERS) it.draft.status else
                    context.getString(it.stage.title()) + " · " + context.getString(it.relationship.title())
                addRow(list, it.draft.name, subtitle, click = { openCharacter(it) })
            }.isNotEmpty()
            Section.MOMENTS -> snapshot.moments.filter { matches(it.body) }.onEach { addMoment(list, it) }.isNotEmpty()
            Section.KEEPSAKES -> {
                val messages = snapshot.keptMessages.filter { matches(it.text, it.sender) }
                val moments = snapshot.moments.filter { it.kept && matches(it.body) }
                messages.forEach { message ->
                    addRow(list, message.sender, message.text, click = {
                        operate {
                            val history = repository.focusedHistory(message.conversationId, message.id, message.bodyRevision, requireKept = true)
                            if (rows === list && section == Section.KEEPSAKES && detail == null) {
                                if (history == null) {
                                    toast(R.string.search_result_changed)
                                    reload()
                                } else openFocusedHistory(history)
                            }
                        }
                    })
                }
                moments.forEach { addMoment(list, it) }
                messages.isNotEmpty() || moments.isNotEmpty()
            }
            else -> false
        }
        if (!hasRows) {
            val title = if (query.isBlank()) section.empty else R.string.no_search_results
            addRow(list, context.getString(title), if (query.isBlank()) context.getString(section.emptyDetail) else "")
        }
    }

    internal fun addRow(list: LinearLayout, title: String, text: String, click: (() -> Unit)? = null, hold: (() -> Unit)? = null) {
        val row = surface()
        design.add(row, design.label(title, 16f, bold = true))
        if (text.isNotBlank()) design.add(row, design.label(text, 14f, tint = design.muted), top = 4)
        if (click != null) {
            row.isFocusable = true
            row.setOnClickListener { click() }
        }
        hold?.let { row.setOnLongClickListener { it(); true } }
        design.add(list, row, top = 8)
    }

    private fun matches(vararg fields: String) = query.isBlank() || fields.any { it.contains(query.trim(), ignoreCase = true) }

    private fun renderSettings(list: LinearLayout) {
        if (section == Section.PROFILE) {
            if (exitDebugGuest != null) {
                addRow(list, context.getString(R.string.debug_guest_title), context.getString(R.string.debug_guest_description))
                design.add(list, design.button(R.string.debug_guest_exit, action = exitDebugGuest), top = 10)
            } else {
                val name = renderedAccount.profile?.nickname?.takeIf { it.isNotBlank() } ?: email
                addRow(list, name, if (name == email) "" else email)
                design.add(list, design.button(R.string.account, action = ::showAccount), top = 10)
                design.add(list, design.button(R.string.edit_profile) { profileEditor(this, renderedAccount.profile) }, top = 8)
            }
        }
        design.add(list, design.button(R.string.model_services) { modelServices(this) }, top = 8)
        design.add(list, design.button(R.string.about) { about() }, top = 8)
    }

    private fun about() {
        detail = Detail.Other
        showDetail(context.getString(R.string.about), build = {
            val info = context.packageManager.getPackageInfo(context.packageName, 0)
            @Suppress("DEPRECATION")
            val code = if (android.os.Build.VERSION.SDK_INT >= 28) info.longVersionCode else info.versionCode.toLong()
            val column = paddedColumn()
            design.brand(54, column)
            design.add(column, design.label(context.getString(R.string.app_name), 20f, bold = true), top = 12)
            design.add(column, design.label(context.getString(R.string.version_format, info.versionName, code)), top = 8)
            scroll(column)
        })
    }

    private fun openCharacter(character: Character) {
        detail = Detail.Other
        showDetail(character.draft.name, build = {
            val column = paddedColumn()
            addRow(column, character.draft.name, character.draft.status)
            if (character.draft.persona.isNotBlank()) addRow(column, context.getString(R.string.persona), character.draft.persona)
            if (character.draft.scenario.isNotBlank()) addRow(column, context.getString(R.string.scenario), character.draft.scenario)
            if (!character.archived && character.relationship == RelationshipStatus.ACTIVE) {
                design.add(column, design.button(R.string.start_chat, prominent = true) {
                    createConversation("", listOf(character.id))
                }, top = 12)
            }
            design.add(column, design.button(if (character.archived) R.string.unarchive else R.string.archive) {
                operate { repository.archiveCharacter(character.id, !character.archived); leaveDetail() }
            }, top = 8)
            if (character.relationship != RelationshipStatus.ENDED) {
                val active = character.relationship == RelationshipStatus.ACTIVE
                design.add(column, design.button(if (active) R.string.relationship_pause else R.string.relationship_resume) {
                    operate {
                        repository.relationship(character.id, if (active) RelationshipStatus.PAUSED else RelationshipStatus.ACTIVE)
                        leaveDetail()
                    }
                }, top = 8)
                design.add(column, design.button(R.string.relationship_end) {
                    AlertDialog.Builder(context).setMessage(R.string.relationship_end)
                        .setNegativeButton(R.string.cancel, null).setPositiveButton(R.string.relationship_end) { _, _ ->
                            operate { repository.relationship(character.id, RelationshipStatus.ENDED); leaveDetail() }
                        }.show()
                }, top = 8)
            }
            scroll(column)
        })
    }

    private fun characterActions() {
        AlertDialog.Builder(context).setItems(arrayOf(
            context.getText(R.string.new_character), context.getText(R.string.import_character),
        )) { _, index ->
            if (index == 0) characterEditor(this) else pickCharacterCard()
        }.show()
    }

    private fun newConversation() {
        val available = snapshot.characters.filter { !it.archived && it.relationship == RelationshipStatus.ACTIVE }
        if (available.isEmpty()) {
            navigate(Section.CHARACTERS)
            return
        }
        val selected = BooleanArray(available.size)
        val title = input(R.string.conversation_title)
        val list = paddedColumn()
        design.add(list, title)
        available.forEachIndexed { index, character ->
            val check = android.widget.CheckBox(context).apply {
                text = character.draft.name
                setTextColor(design.ink)
                setOnCheckedChangeListener { _, checked -> selected[index] = checked }
            }
            design.add(list, check)
        }
        val dialog = AlertDialog.Builder(context).setTitle(R.string.new_conversation).setView(scroll(list))
            .setNegativeButton(R.string.cancel, null).setPositiveButton(R.string.start_chat, null).create()
        dialog.setOnShowListener {
            dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
                val ids = available.filterIndexed { index, _ -> selected[index] }.map { it.id }
                if (ids.size in 1..8) {
                    dialog.dismiss()
                    createConversation(title.text.toString(), ids)
                }
            }
        }
        dialog.show()
    }

    private fun createConversation(title: String, ids: List<String>) = operate {
        val id = repository.addConversation(title, ids)
        snapshot = repository.snapshot()
        snapshot.conversations.firstOrNull { it.id == id }?.let(::openConversation)
    }

    private fun openConversation(conversation: Conversation, draft: ChatDraft = ChatDraft()) {
        detail = Detail.Other
        section = Section.MESSAGES
        showDetail(conversation.title, build = { screenScope ->
            ChatScreen(this, screenScope, conversation, draft, ::editGroup).view
        })
    }

    private fun openContentSearch() {
        showDetail(context.getString(R.string.search_chat_content), build = { screenScope ->
            VisibleContentSearchScreen(this, screenScope, ::openFocusedHistory) { navigate(Section.KEEPSAKES) }.view
        })
    }

    private fun openFocusedHistory(history: FocusedHistory) {
        showDetail(history.conversation.title, build = { screenScope ->
            ChatScreen(this, screenScope, history.conversation, ChatDraft(), ::editGroup, history) {
                openConversation(history.conversation)
            }.view
        })
    }

    private fun editGroup(conversation: Conversation, draft: ChatDraft? = null) {
        lateinit var editor: GroupSettingsScreen
        var editorDraft = draft
        showDetail(context.getString(R.string.edit_group), build = { screenScope ->
            screenScope.coroutineContext[Job]?.invokeOnCompletion {
                editorDraft?.discard()
            }
            editor = GroupSettingsScreen(this, screenScope, conversation, snapshot.characters) { updated ->
                val transferred = editorDraft ?: ChatDraft()
                editorDraft = null
                openConversation(updated, transferred)
                reload()
            }
            editor.view
        }, back = {
            if (!editor.saving) {
                val transferred = editorDraft
                editorDraft = null
                if (transferred == null) leaveDetail() else openConversation(conversation, transferred)
            }
            true
        })
    }

    private fun conversationActions(conversation: Conversation) {
        val pin = if (conversation.pinned) R.string.unpin else R.string.pin
        val actions = buildList {
            if (conversation.kind == ConversationKind.GROUP) add(R.string.edit_group)
            add(pin)
            add(R.string.delete)
        }
        AlertDialog.Builder(context).setTitle(conversation.title)
            .setItems(actions.map(context::getText).toTypedArray()) { _, chosen ->
                when (actions[chosen]) {
                    R.string.edit_group -> editGroup(conversation)
                    pin -> operate { repository.pinConversation(conversation.id, !conversation.pinned); reload() }
                    R.string.delete -> AlertDialog.Builder(context).setMessage(R.string.delete_conversation)
                        .setNegativeButton(R.string.cancel, null).setPositiveButton(R.string.delete) { _, _ ->
                            operate { repository.deleteConversation(conversation.id); reload() }
                        }.show()
                }
            }.show()
    }

    private fun newMoment() {
        detail = Detail.Other
        showDetail(context.getString(R.string.new_moment), build = {
            val body = paddedColumn()
            val editor = input(R.string.moment_body, multiline = true)
            val selector = android.widget.Spinner(context)
            val visibility = MomentVisibility.entries
            selector.adapter = android.widget.ArrayAdapter(
                context, android.R.layout.simple_spinner_dropdown_item, visibility.map { context.getString(it.title()) },
            )
            design.add(body, editor)
            design.add(body, selector, top = 12)
            val button = design.button(R.string.new_moment, prominent = true) {
                val text = editor.text.toString()
                if (text.isNotBlank() && text.length <= 4000) {
                    operate { repository.addMoment(text, visibility[selector.selectedItemPosition]); leaveDetail() }
                }
            }
            design.add(body, button, top = 12)
            scroll(body)
        })
    }

    private fun addMoment(list: LinearLayout, moment: Moment) {
        val body = surface()
        design.add(body, design.label(formattedDate(moment.createdAt) + " · " + context.getString(moment.visibility.title()), 13f, tint = design.muted))
        design.add(body, design.label(moment.body), top = 8)
        val actions = LinearLayout(context)
        val likes = design.button(if (moment.liked) R.string.unlike else R.string.like) {
            operate { repository.likeMoment(moment.id, !moment.liked); reload() }
        }
        val keeps = design.button(if (moment.kept) R.string.unkeep else R.string.keep) {
            operate { repository.keepMoment(moment.id, !moment.kept); reload() }
        }
        val remove = design.button(R.string.delete) {
            AlertDialog.Builder(context).setMessage(R.string.delete_moment).setNegativeButton(R.string.cancel, null)
                .setPositiveButton(R.string.delete) { _, _ ->
                    operate { repository.deleteMoment(moment.id); reload() }
                }.show()
        }
        listOf(likes, keeps, remove).forEach { actions.addView(it, LinearLayout.LayoutParams(0, -2, 1f)) }
        design.add(body, actions, top = 8)
        design.add(list, body, top = 8)
    }

    private fun accountPage(account: AccountData) {
        val existing = content.getChildAt(0)?.tag as? AccountPage
        if (existing != null) {
            existing.render(account)
            return
        }
        showDetail(context.getString(R.string.account), build = { screenScope ->
            val screen = AccountPage(this, screenScope)
            screen.render(account)
            screen.view.also { it.tag = screen }
        })
        detail = Detail.Account
    }

    private enum class Section(val title: Int, val empty: Int = title, val emptyDetail: Int = title) {
        MESSAGES(R.string.messages, R.string.no_chats, R.string.no_chats_detail),
        MOMENTS(R.string.moments, R.string.no_moments, R.string.no_moments_detail),
        CHARACTERS(R.string.characters, R.string.no_characters, R.string.no_characters_detail),
        RELATIONSHIPS(R.string.relationships, R.string.no_relationships, R.string.no_relationships_detail),
        KEEPSAKES(R.string.keepsakes, R.string.no_keepsakes, R.string.no_keepsakes_detail),
        PROFILE(R.string.profile), SETTINGS(R.string.settings),
    }

    private enum class Detail { Account, Other }

    private companion object {
        val searchableSections = setOf(Section.MESSAGES, Section.CHARACTERS, Section.RELATIONSHIPS, Section.MOMENTS, Section.KEEPSAKES)
    }
}

internal fun onChange(callback: (String) -> Unit) = object : android.text.TextWatcher {
    override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
    override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) { callback(s.toString()) }
    override fun afterTextChanged(s: android.text.Editable?) = Unit
}

private fun MomentVisibility.title() = when (this) {
    MomentVisibility.EVERYONE -> R.string.visibility_everyone
    MomentVisibility.CLOSE_RELATIONSHIPS -> R.string.visibility_close
    MomentVisibility.PRIVATE_ONLY -> R.string.visibility_private
}

private fun RelationshipStage.title() = when (this) {
    RelationshipStage.ACQUAINTED -> R.string.acquainted
    RelationshipStage.FRIEND -> R.string.friend
    RelationshipStage.CLOSE -> R.string.close
    RelationshipStage.BEST_FRIEND -> R.string.best_friend
}

private fun RelationshipStatus.title() = when (this) {
    RelationshipStatus.ACTIVE -> R.string.relationship_active
    RelationshipStatus.PAUSED -> R.string.relationship_paused
    RelationshipStatus.ENDED -> R.string.relationship_ended
}
