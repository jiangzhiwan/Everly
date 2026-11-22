package com.everlyai.everly

import android.app.AlertDialog
import android.app.DatePickerDialog
import android.text.InputFilter
import android.view.View
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.ArrayAdapter
import android.widget.ProgressBar
import android.widget.Spinner
import com.everlyai.everly.data.FocusedHistory
import com.everlyai.everly.data.SearchCursor
import com.everlyai.everly.data.SearchField
import com.everlyai.everly.data.SearchHit
import com.everlyai.everly.data.SearchKind
import com.everlyai.everly.data.SearchPage
import com.everlyai.everly.data.SearchQuery
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

internal class VisibleContentSearchScreen(
    private val home: HomeScreen,
    private val scope: CoroutineScope,
    private val openHistory: (FocusedHistory) -> Unit,
    private val openKeepsakes: () -> Unit,
) {
    private val context = home.context
    private val design = home.design
    private val kinds = listOf(null, SearchKind.MESSAGE, SearchKind.IMAGE, SearchKind.DOCUMENT, SearchKind.SAVED_MOMENT)
    private val imageViews = ChatImageViews(home, scope)
    private val fields = SearchField.entries
    private val text = home.input(R.string.search_term).apply {
        filters = arrayOf(InputFilter.LengthFilter(SearchQuery.MAX_LENGTH))
        imeOptions = EditorInfo.IME_ACTION_SEARCH
        setOnEditorActionListener { _, action, _ ->
            if (action != EditorInfo.IME_ACTION_SEARCH) return@setOnEditorActionListener false
            submit()
            true
        }
    }
    private val category = spinner(R.string.search_category, listOf(R.string.search_all, R.string.search_text_messages,
        R.string.chat_photo, R.string.chat_add_document, R.string.keepsakes))
    private val field = spinner(R.string.search_field, listOf(R.string.search_all, R.string.search_person, R.string.search_event))
    private var day: LocalDate? = null
    private val dayButton = design.button(R.string.search_select_day, action = ::chooseDay)
    private val clearDay = design.button(R.string.search_clear_day) { setDay(null) }.apply { visibility = View.GONE }
    private val results = design.column()
    private var request: Job? = null
    private var sourceLookup: Job? = null

    val view = home.scroll(home.paddedColumn().apply {
        isFocusableInTouchMode = true
        val criteria = home.surface()
        design.add(criteria, text)
        design.add(criteria, design.label(context.getText(R.string.search_category), 14f, bold = true), top = 12)
        design.add(criteria, category)
        design.add(criteria, design.label(context.getText(R.string.search_field), 14f, bold = true), top = 12)
        design.add(criteria, field)
        design.add(criteria, dayButton, top = 8)
        design.add(criteria, clearDay)
        design.add(criteria, design.button(R.string.search, prominent = true, action = ::submit), top = 8)
        design.add(this, criteria)
        design.add(this, results, top = 12)
        requestFocus()
    })

    private fun spinner(label: Int, choices: List<Int>) = Spinner(context).apply {
        contentDescription = context.getText(label)
        minimumHeight = design.dp(48)
        adapter = ArrayAdapter(context, android.R.layout.simple_spinner_item, choices.map(context::getText)).apply {
            setDropDownViewResource(android.R.layout.simple_spinner_dropdown_item)
        }
    }

    private fun chooseDay() {
        val current = day ?: LocalDate.now()
        DatePickerDialog(context, { _, year, month, date -> setDay(LocalDate.of(year, month + 1, date)) },
            current.year, current.monthValue - 1, current.dayOfMonth).show()
    }

    private fun setDay(selected: LocalDate?) {
        day = selected
        dayButton.text = selected?.format(DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM))
            ?: context.getText(R.string.search_select_day)
        clearDay.visibility = if (selected == null) View.GONE else View.VISIBLE
    }

    private fun submit() {
        context.getSystemService(InputMethodManager::class.java)?.hideSoftInputFromWindow(text.windowToken, 0)
        text.clearFocus()
        val query = SearchQuery(text.text.toString(), kinds[category.selectedItemPosition], fields[field.selectedItemPosition], day)
        load(query, SearchCursor())
    }

    private fun load(query: SearchQuery, cursor: SearchCursor) {
        request?.cancel()
        sourceLookup?.cancel()
        results.removeAllViews()
        design.add(results, ProgressBar(context).apply { contentDescription = context.getText(R.string.loading) },
            width = design.dp(44), height = design.dp(44))
        request = scope.launch {
            try {
                val page = home.repository.searchVisibleContent(query, cursor, home.chatSenderName())
                render(query, cursor, page)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                results.removeAllViews()
                design.add(results, design.label(context.getText(R.string.operation_failed), tint = design.destructive))
                design.add(results, design.button(R.string.retry) { load(query, cursor) })
            }
        }
    }

    private fun render(query: SearchQuery, cursor: SearchCursor, page: SearchPage) {
        results.removeAllViews()
        page.hits.forEach { hit ->
            val row = home.surface().apply {
                isFocusable = true
                setOnClickListener { inspect(hit) }
            }
            val title = hit.title.ifEmpty { context.getString(R.string.keepsakes) }
            design.add(row, design.label(title, 14f, bold = true))
            design.add(row, design.label(hit.text.ifBlank { context.getString(R.string.chat_photo) }).apply {
                maxLines = 2
                ellipsize = android.text.TextUtils.TruncateAt.END
            }, top = 4)
            design.add(row, design.label(home.formattedDate(hit.createdAt), 13f, tint = design.muted), top = 4)
            design.add(results, row, top = 8)
        }
        if (page.hits.isEmpty()) {
            val message = if (page.next.hasMore) R.string.search_no_matches_batch else R.string.no_search_results
            design.add(results, design.label(context.getText(message), tint = design.muted))
        }
        if (page.next.hasMore) design.add(results, design.button(R.string.search_older) { load(query, page.next) }, top = 8)
        if (cursor != SearchCursor()) design.add(results, design.button(R.string.search_first) { load(query, SearchCursor()) }, top = 8)
    }

    private fun inspect(hit: SearchHit) = validate(hit) {
        val details = home.paddedColumn()
        if (hit.author.isNotBlank()) design.add(details, design.label(hit.author, bold = true))
        design.add(details, design.label(home.formattedDate(hit.createdAt), 14f, tint = design.muted), top = 4)
        if (hit.text.isNotBlank()) design.add(details, design.label(hit.text).apply { setTextIsSelectable(true) }, top = 12)
        hit.image?.let { image ->
            design.add(details, imageViews.messageImages(listOf(image), scope) { validate(hit) { imageViews.open(image) } }, top = 12)
        }
        val action = if (hit.kind == SearchKind.SAVED_MOMENT) R.string.keepsakes else R.string.search_open_message
        AlertDialog.Builder(context).setTitle(hit.title.ifEmpty { context.getString(R.string.keepsakes) })
            .setView(home.scroll(details)).setNegativeButton(R.string.cancel, null)
            .setPositiveButton(action) { _, _ -> locate(hit) }.show()
    }

    private fun locate(hit: SearchHit) = validate(hit) {
        if (hit.kind == SearchKind.SAVED_MOMENT) {
            openKeepsakes()
        } else {
            val history = home.repository.focusedHistory(checkNotNull(hit.conversationId), hit.id, hit.bodyRevision)
            if (history == null) home.toast(R.string.search_result_changed) else openHistory(history)
        }
    }

    private fun validate(hit: SearchHit, action: suspend () -> Unit) {
        if (sourceLookup?.isActive == true) return
        sourceLookup = scope.launch {
            try {
                if (home.repository.isSearchHitCurrent(hit, home.chatSenderName())) action()
                else home.toast(R.string.search_result_changed)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                home.toast(R.string.operation_failed)
            }
        }
    }
}
