package com.everlyai.everly

import android.content.res.ColorStateList
import android.view.Gravity
import android.view.View
import android.widget.LinearLayout
import android.widget.RadioButton
import android.widget.RadioGroup
import com.everlyai.everly.data.Character
import com.everlyai.everly.data.Conversation
import com.everlyai.everly.data.ConversationChanged
import com.everlyai.everly.data.GroupReplyMode
import com.everlyai.everly.data.GroupSettings
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

internal class GroupSettingsScreen(
    private val home: HomeScreen,
    private val scope: CoroutineScope,
    private val conversation: Conversation,
    characters: List<Character>,
    private val onSaved: (Conversation) -> Unit,
) {
    private val context = home.context
    private val design = home.design
    private val charactersById = characters.associateBy(Character::id)
    private val available = characters.filterNot(Character::archived)
    private val memberIds = conversation.characterIds.toMutableList()
    private var mode = conversation.replyMode
    private var selectedResponderId = conversation.selectedResponderId
    var saving = false
        private set

    private val title = home.input(R.string.conversation_title, conversation.title)
    private val modes = RadioGroup(context)
    private val responders = design.column()
    private val members = design.column()
    private val saveButton = design.button(R.string.save, prominent = true, action = ::save)
    private val error = design.label("", 14f, tint = design.destructive).apply {
        visibility = View.GONE
        accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
    }

    val view: View = home.scroll(home.paddedColumn().apply {
        isFocusableInTouchMode = true
        design.add(this, title)
        design.add(this, design.label(context.getText(R.string.group_reply_mode), bold = true), top = 18)
        val choices = GroupReplyMode.entries.associateBy { View.generateViewId() }
        choices.forEach { (id, option) ->
            modes.addView(radio(context.getText(option.label())).apply { this.id = id })
        }
        modes.check(choices.entries.first { it.value == mode }.key)
        modes.setOnCheckedChangeListener { _, checked ->
            mode = choices[checked] ?: return@setOnCheckedChangeListener
            renderResponders()
            updateSave()
        }
        design.add(this, modes)
        design.add(this, responders)
        design.add(this, design.label(context.getText(R.string.group_member_order), bold = true), top = 18)
        design.add(this, members, top = 6)
        design.add(this, error, top = 6)
        design.add(this, saveButton, top = 12)
        requestFocus()
    })

    init {
        title.addTextChangedListener(onChange { updateSave() })
        renderMembers()
    }

    private fun renderMembers() {
        members.removeAllViews()
        memberIds.forEachIndexed { index, id ->
            val character = charactersById[id]
            val name = character?.draft?.name ?: context.getString(R.string.group_member_unavailable)
            val label = if (character?.archived == true) context.getString(R.string.group_member_archived, name) else name
            val row = LinearLayout(context).apply { gravity = Gravity.CENTER_VERTICAL }
            row.addView(design.label(label), LinearLayout.LayoutParams(0, -2, 1f))
            fun action(resource: Int, icon: String, allowed: Boolean, edit: () -> Unit) {
                val button = design.button(resource, action = edit).apply {
                    text = icon
                    contentDescription = context.getString(resource, name)
                    isEnabled = !saving && allowed
                }
                row.addView(button, LinearLayout.LayoutParams(design.dp(48), -2))
            }
            action(R.string.group_move_up, "↑", index > 0) { move(index, index - 1) }
            action(R.string.group_move_down, "↓", index < memberIds.lastIndex) { move(index, index + 1) }
            action(R.string.group_remove_member, "−", memberIds.size > 2) {
                memberIds.removeAt(index)
                if (selectedResponderId == id) selectedResponderId = null
                renderMembers()
            }
            design.add(members, row)
        }
        val unselected = available.filter { it.id !in memberIds }
        if (unselected.isNotEmpty()) {
            design.add(members, design.label(context.getText(R.string.group_add_members), bold = true), top = 12)
            unselected.forEach { character ->
                design.add(members, design.button(R.string.group_add_members) {
                    memberIds.add(character.id)
                    renderMembers()
                }.apply {
                    text = character.draft.name
                    contentDescription = context.getString(R.string.group_add_member, character.draft.name)
                    gravity = Gravity.CENTER_VERTICAL or Gravity.START
                    isEnabled = !saving
                })
            }
        }
        renderResponders()
        updateSave()
    }

    private fun move(from: Int, to: Int) {
        memberIds.add(to, memberIds.removeAt(from))
        renderMembers()
    }

    private fun renderResponders() {
        responders.removeAllViews()
        if (mode != GroupReplyMode.SELECTED) return
        design.add(responders, design.label(context.getText(R.string.group_reply_character), bold = true), top = 6)
        val choices = RadioGroup(context)
        val ids = memberIds.mapNotNull(charactersById::get).filterNot(Character::archived)
            .associateBy { View.generateViewId() }
        ids.forEach { (id, character) ->
            choices.addView(radio(character.draft.name).apply { this.id = id })
            if (character.id == selectedResponderId) choices.check(id)
        }
        choices.setOnCheckedChangeListener { _, checked ->
            selectedResponderId = ids[checked]?.id
            updateSave()
        }
        design.add(responders, choices)
    }

    private fun radio(label: CharSequence) = RadioButton(context).apply {
        text = label
        setTextColor(design.ink)
        buttonTintList = ColorStateList.valueOf(design.muted)
        minHeight = design.dp(48)
        isEnabled = !saving
    }

    private fun updateSave() {
        saveButton.isEnabled = !saving && title.text.isNotBlank() && memberIds.size >= 2 &&
            memberIds.all { charactersById[it]?.archived == false } &&
            (mode != GroupReplyMode.SELECTED || selectedResponderId in memberIds)
    }

    private fun save() {
        if (!saveButton.isEnabled) return
        val settings = GroupSettings(title.text.toString(), memberIds.toList(), mode, selectedResponderId)
        setSaving(true)
        error.visibility = View.GONE
        scope.launch {
            val updated = try {
                home.repository.saveGroupSettings(conversation, settings)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: ConversationChanged) {
                showError(R.string.group_changed)
                return@launch
            } catch (_: Exception) {
                showError(R.string.operation_failed)
                return@launch
            }
            onSaved(updated)
        }
    }

    private fun setSaving(value: Boolean) {
        saving = value
        title.isEnabled = !value
        for (index in 0 until modes.childCount) modes.getChildAt(index).isEnabled = !value
        renderMembers()
    }

    private fun showError(message: Int) {
        setSaving(false)
        error.setText(message)
        error.visibility = View.VISIBLE
    }
}

private fun GroupReplyMode.label() = when (this) {
    GroupReplyMode.AUTOMATIC -> R.string.group_reply_automatic
    GroupReplyMode.SELECTED -> R.string.group_reply_selected
    GroupReplyMode.EVERYONE -> R.string.group_reply_everyone
}
