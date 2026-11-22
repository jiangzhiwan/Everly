package com.everlyai.everly

import android.app.AlertDialog
import android.view.View
import com.everlyai.everly.data.ChatExcerptDraft
import com.everlyai.everly.data.ChatMessage
import com.everlyai.everly.data.ExcerptChanged
import com.everlyai.everly.data.ExcerptDestination
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

internal fun showExcerptDialog(home: HomeScreen, scope: CoroutineScope, message: ChatMessage) {
    scope.launch {
        val draft = try {
            home.repository.prepareExcerpt(message.conversationId, message.id)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: ExcerptChanged) {
            home.toast(R.string.excerpt_changed)
            return@launch
        } catch (_: Exception) {
            home.toast(R.string.operation_failed)
            return@launch
        }
        if (draft.destinations.isEmpty()) {
            AlertDialog.Builder(home.context).setTitle(R.string.forward_excerpt).setMessage(R.string.excerpt_no_groups)
                .setPositiveButton(android.R.string.ok, null).show()
        } else {
            ChatExcerptDialog(home, scope, draft).show()
        }
    }
}

private class ChatExcerptDialog(
    private val home: HomeScreen,
    private val scope: CoroutineScope,
    private val draft: ChatExcerptDraft,
) {
    private val context = home.context
    private val design = home.design
    private var destination: ExcerptDestination? = null
    private var publishing = false
    private val sourceText = context.getString(R.string.excerpt_attribution, draft.source.sender)
    private val recipients = design.label("", 14f, tint = design.muted).apply { visibility = View.GONE }
    private val editor = home.input(R.string.excerpt_text, draft.preview(), multiline = true)
    private val choose = design.button(R.string.excerpt_choose_group, action = ::chooseDestination)
    private val error = design.label("", 14f, tint = design.destructive).apply {
        visibility = View.GONE
        accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
    }
    private val dialog = AlertDialog.Builder(context).setTitle(R.string.forward_excerpt)
        .setView(home.scroll(home.paddedColumn().apply {
            isFocusableInTouchMode = true
            design.add(this, choose)
            design.add(this, recipients, top = 4)
            design.add(this, design.label(context.getText(R.string.excerpt_retained), 14f, tint = design.muted), top = 8)
            design.add(this, design.label(sourceText, 14f, bold = true), top = 18)
            design.add(this, editor, top = 4)
            design.add(this, design.label(context.getString(R.string.excerpt_limit, ChatExcerptDraft.MAX_CHARACTERS),
                14f, tint = design.muted), top = 8)
            design.add(this, error, top = 6)
            requestFocus()
        }))
        .setNegativeButton(R.string.cancel, null).setPositiveButton(R.string.excerpt_publish, null).create()

    fun show() {
        dialog.setOnShowListener {
            dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener { publish() }
            editor.addTextChangedListener(onChange { updateSend() })
            updateSend()
        }
        dialog.show()
    }

    private fun chooseDestination() {
        val labels = draft.destinations.map { it.title }.toTypedArray()
        AlertDialog.Builder(context).setTitle(R.string.excerpt_choose_group)
            .setSingleChoiceItems(labels, draft.destinations.indexOf(destination)) { options, index ->
                val selected = draft.destinations[index]
                destination = selected
                choose.text = selected.title
                recipients.text = selected.members.joinToString(context.getString(R.string.group_member_separator)) { it.name }
                recipients.visibility = View.VISIBLE
                updateSend()
                options.dismiss()
            }.setNegativeButton(R.string.cancel, null).show()
    }

    private fun publish() {
        val selected = destination ?: return
        val text = draft.excerpt(editor.text.toString()) ?: return
        if (publishing) return
        setPublishing(true)
        error.visibility = View.GONE
        scope.launch {
            try {
                home.repository.publishExcerpt(draft, selected, text, home.chatSenderName(), sourceText)
                dialog.dismiss()
                home.reload()
                home.toast(R.string.excerpt_published)
            } catch (cancelled: CancellationException) {
                dialog.dismiss()
                throw cancelled
            } catch (_: ExcerptChanged) {
                showError(R.string.excerpt_changed)
            } catch (_: Exception) {
                showError(R.string.operation_failed)
            }
        }
    }

    private fun showError(message: Int) {
        setPublishing(false)
        error.setText(message)
        error.visibility = View.VISIBLE
    }

    private fun setPublishing(value: Boolean) {
        publishing = value
        dialog.setCancelable(!value)
        dialog.setCanceledOnTouchOutside(!value)
        dialog.getButton(AlertDialog.BUTTON_NEGATIVE).isEnabled = !value
        choose.isEnabled = !value
        editor.isEnabled = !value
        updateSend()
    }

    private fun updateSend() {
        dialog.getButton(AlertDialog.BUTTON_POSITIVE).isEnabled =
            !publishing && destination != null && draft.excerpt(editor.text.toString()) != null
    }
}
