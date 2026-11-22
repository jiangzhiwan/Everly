package com.everlyai.everly

import android.app.AlertDialog
import android.widget.Button
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import com.everlyai.everly.cloud.AccountSnapshot
import com.everlyai.everly.cloud.AuthSession
import com.everlyai.everly.cloud.CloudFailure
import com.everlyai.everly.design.messageId
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.launch

internal class StorePage private constructor(
    private val home: HomeScreen,
    private val scope: CoroutineScope,
) {
    private val context = home.context
    private val design = home.design
    private val column = home.paddedColumn()
    private val subscriptions = home.surface()
    private val credits = home.surface()
    private val feedback = design.label("", 14f, tint = design.muted).apply {
        accessibilityLiveRegion = android.view.View.ACCESSIBILITY_LIVE_REGION_POLITE
    }
    private val renew = design.button(R.string.cancel_renewal) {
        confirm(context.getString(R.string.cancel_renewal)) { session, event ->
            home.app.accounts.cancelRenewal(session, event)
        }
    }
    private val products = mutableListOf<Pair<Product, Button>>()
    private var busy = false
    private var snapshot: AccountSnapshot? = null
    val view = home.scroll(column)

    init {
        populate(subscriptions, R.string.simulated_subscriptions, subscriptionProducts)
        populate(credits, R.string.simulated_credits, creditProducts)
        design.add(column, subscriptions)
        design.add(column, credits, top = 12)
        design.add(column, renew, top = 8)
        design.add(column, feedback, top = 8)
        design.add(column, design.label(context.getText(R.string.simulation_notice), 13f, tint = design.muted), top = 8)
        scope.launch { home.app.session.account.collect { snapshot = it.state; render() } }
    }

    private fun populate(container: LinearLayout, title: Int, catalog: List<Product>) {
        design.add(container, design.label(context.getText(title), bold = true))
        val rail = LinearLayout(context)
        catalog.forEach { product ->
            val card = home.surface()
            val titleText = if (product.credits == null) product.code.replaceFirstChar(Char::uppercase) else
                context.getString(R.string.credit_pack_format, product.credits)
            val interval = when (product.interval) {
                "monthly" -> context.getText(R.string.monthly)
                "annual" -> context.getText(R.string.annual)
                else -> ""
            }
            val button = design.button(R.string.cloud_store, prominent = true) {
                confirm(titleText) { session, event ->
                    home.app.accounts.checkout(session, product.code, product.interval, event)
                }
            }.apply { text = context.getString(R.string.store_price, product.price) }
            design.add(card, design.label(titleText, bold = true))
            if (interval.isNotEmpty()) design.add(card, design.label(interval, 14f, tint = design.muted), top = 6)
            design.add(card, button, top = 10)
            products += product to button
            rail.addView(card, LinearLayout.LayoutParams(design.dp(150), -2).apply { marginEnd = design.dp(10) })
        }
        design.add(container, HorizontalScrollView(context).apply {
            isHorizontalScrollBarEnabled = false
            addView(rail)
        }, top = 8)
    }

    private fun render() {
        val current = snapshot?.subscription
        val active = current?.status in setOf("active", "trialing")
        renew.visibility = if (active && current?.cancelAtPeriodEnd != true) android.view.View.VISIBLE else android.view.View.GONE
        renew.isEnabled = !busy
        products.forEach { (product, button) ->
            button.isEnabled = !busy && !(active && product.interval != null && snapshot?.tier == product.code)
        }
    }

    private fun confirm(title: String, request: suspend (AuthSession, UUID) -> AccountSnapshot) {
        if (busy) return
        AlertDialog.Builder(context).setTitle(title).setMessage(R.string.simulation_notice)
            .setNegativeButton(R.string.cancel, null)
            .setPositiveButton(R.string.confirm) { _, _ ->
                if (busy) return@setPositiveButton
                busy = true
                render()
                feedback.setText(R.string.loading)
                val event = UUID.randomUUID()
                scope.launch {
                    try {
                        val session = home.app.session.activeSession()
                        val updated = request(session, event)
                        home.app.session.accountChanged(session.userId, updated)
                        feedback.setText(R.string.store_success)
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (failure: CloudFailure) {
                        feedback.setText(failure.issue.messageId())
                    } finally {
                        busy = false
                        render()
                    }
                }
            }.show()
    }

    private data class Product(val code: String, val price: Int, val interval: String? = null, val credits: Int? = null)

    companion object {
        private val subscriptionProducts = listOf(
            Product("base", 69, "monthly"), Product("pro", 129, "monthly"), Product("ultra", 239, "monthly"),
            Product("base", 587, "annual"), Product("pro", 1097, "annual"), Product("ultra", 2032, "annual"),
        )
        private val creditProducts = listOf(
            Product("credits-60", 6, credits = 60), Product("credits-300", 30, credits = 300),
            Product("credits-680", 68, credits = 680), Product("credits-1280", 128, credits = 1280),
        )

        fun open(home: HomeScreen) {
            home.showDetail(home.context.getString(R.string.cloud_store), { StorePage(home, it).view },
                back = { home.showAccount(); true })
        }
    }
}
