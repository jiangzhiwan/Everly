package com.everlyai.everly

import android.app.AlertDialog
import android.view.View
import android.widget.ProgressBar
import com.everlyai.everly.cloud.AccountData
import com.everlyai.everly.cloud.CloudFailure
import com.everlyai.everly.cloud.CloudProfile
import com.everlyai.everly.cloud.normalizeEmail
import com.everlyai.everly.design.messageId
import java.time.OffsetDateTime
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

internal class AccountPage(private val home: HomeScreen, private val scope: CoroutineScope) {
    private val context = home.context
    private val design = home.design
    private val data = design.column()
    private val body = home.paddedColumn()
    private var deleting = false
    val view = home.scroll(body)

    init {
        design.add(body, data)
        design.add(body, design.button(R.string.refresh, action = home.app.session::refreshAccount), top = 12)
        design.add(body, design.button(R.string.credit_statement) { creditStatement(home) }, top = 8)
        design.add(body, design.button(R.string.cloud_store) { StorePage.open(home) }, top = 8)
        design.add(body, design.button(R.string.sign_out, action = home.app.session::signOut), top = 8)
        design.add(body, design.button(R.string.delete_account, action = ::deleteAccount), top = 8)
    }

    fun render(account: AccountData) {
        data.removeAllViews()
        home.addRow(data, account.profile?.nickname?.takeIf(String::isNotBlank) ?: home.email,
            if (account.profile?.nickname.isNullOrBlank()) "" else home.email)
        account.state?.let { snapshot ->
            home.addRow(data, context.getString(R.string.credits_format, snapshot.availableCredits),
                context.getString(R.string.subscription_format, snapshot.tier.replaceFirstChar(Char::uppercase)))
        }
        if (account.syncing) {
            design.add(data, ProgressBar(context).apply { contentDescription = context.getText(R.string.loading) },
                top = 12, width = design.dp(28), height = design.dp(28))
        } else if (account.issue != null) {
            design.add(data, design.label(context.getText(account.issue.messageId()), tint = design.destructive), top = 10)
        } else if (account.state == null) {
            design.add(data, design.label(context.getText(R.string.no_account_snapshot), tint = design.muted), top = 10)
        }
    }

    private fun deleteAccount() {
        if (deleting) return
        val confirmation = home.input(R.string.email)
        val input = home.paddedColumn()
        design.add(input, confirmation)
        val dialog = AlertDialog.Builder(context).setTitle(R.string.delete_account)
            .setMessage(R.string.delete_account_description).setView(input)
            .setNegativeButton(R.string.cancel, null).setPositiveButton(R.string.delete_account, null).create()
        dialog.setOnShowListener {
            val delete = dialog.getButton(AlertDialog.BUTTON_POSITIVE)
            delete.isEnabled = false
            confirmation.addTextChangedListener(onChange { delete.isEnabled = normalizeEmail(it) == normalizeEmail(home.email) })
            delete.setOnClickListener {
                val email = confirmation.text.toString()
                dialog.dismiss()
                deleting = true
                scope.launch {
                    try {
                        val session = home.app.session.activeSession()
                        home.app.accounts.deleteAccount(session, email)
                        home.app.session.accountDeleted(session.userId)
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (failure: CloudFailure) {
                        home.toast(failure.issue.messageId())
                    } finally {
                        deleting = false
                    }
                }
            }
        }
        dialog.show()
    }
}

internal fun profileEditor(home: HomeScreen, existing: CloudProfile?) {
    val context = home.context
    val design = home.design
    home.showDetail(context.getString(R.string.edit_profile), build = { scope ->
        val column = home.paddedColumn()
        val nickname = home.input(R.string.profile_nickname, existing?.nickname.orEmpty())
        val address = home.input(R.string.preferred_address, existing?.preferredAddress.orEmpty())
        val interests = home.input(R.string.interests, existing?.interests.orEmpty(), multiline = true)
        listOf(nickname, address, interests).forEach { design.add(column, it, top = 10) }
        val save = design.button(R.string.save, prominent = true) {}
        save.setOnClickListener {
            val name = nickname.text.toString().trim()
            if (name.isEmpty()) return@setOnClickListener
            val preferred = address.text.toString().trim().ifEmpty { null }
            val notes = interests.text.toString().trim().ifEmpty { null }
            save.isEnabled = false
            scope.launch {
                try {
                    val session = home.app.session.activeSession()
                    val base = existing ?: CloudProfile(session.userId, name)
                    val saved = home.app.accounts.saveProfile(session, base.copy(
                        nickname = name, preferredAddress = preferred, interests = notes,
                    ))
                    home.app.session.profileSaved(saved)
                    home.showProfile()
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (failure: CloudFailure) {
                    home.toast(failure.issue.messageId())
                } finally {
                    save.isEnabled = true
                }
            }
        }
        design.add(column, save, top = 14)
        home.scroll(column)
    })
}

private fun creditStatement(home: HomeScreen) {
    val context = home.context
    val design = home.design
    home.showDetail(context.getString(R.string.credit_statement), build = { scope ->
        val column = home.paddedColumn()
        val entries = design.column()
        var cursor: String? = null
        var started = false
        val more = design.button(R.string.loading) {}
        fun load() {
            more.isEnabled = false
            more.setText(R.string.loading)
            scope.launch {
                try {
                    val rows = home.app.accounts.statement(home.app.session.activeSession(), "all", 30, cursor)
                    if (rows.isEmpty() && !started) {
                        home.addRow(entries, context.getString(R.string.no_credit_entries), "")
                    }
                    started = true
                    rows.forEach { row ->
                        val category = context.getString(when (row.category) {
                            "signup_bonus" -> R.string.signup_bonus
                            "subscription_grant" -> R.string.subscription_grant
                            "purchase" -> R.string.purchase
                            "expiration" -> R.string.expiration
                            "refund" -> R.string.refund
                            "grant" -> R.string.grant
                            "ai_usage" -> R.string.ai_usage
                            else -> R.string.adjustment
                        })
                        val date = try {
                            home.formattedDate(OffsetDateTime.parse(row.occurredAt).toInstant().toEpochMilli())
                        } catch (_: java.time.format.DateTimeParseException) {
                            row.occurredAt
                        }
                        home.addRow(entries, category, "$date · ${if (row.amount > 0) "+" else ""}${row.amount}")
                    }
                    val next = rows.lastOrNull()?.occurredAt
                    more.visibility = if (rows.size == 30 && next != cursor) View.VISIBLE else View.GONE
                    cursor = next
                    more.setText(R.string.load_more)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (failure: CloudFailure) {
                    more.setText(R.string.retry)
                    home.toast(failure.issue.messageId())
                } finally {
                    more.isEnabled = true
                }
            }
        }
        more.setOnClickListener { load() }
        design.add(column, entries)
        design.add(column, more, top = 12)
        load()
        home.scroll(column)
    }, back = { home.showAccount(); true })
}
