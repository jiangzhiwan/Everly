package com.everlyai.everly

import android.app.AlertDialog
import android.widget.CheckBox
import com.everlyai.everly.chat.ModelEndpoint
import com.everlyai.everly.data.CharacterDraft
import com.everlyai.everly.data.ModelCapability
import com.everlyai.everly.data.ModelConfiguration
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

internal fun characterEditor(home: HomeScreen, draft: CharacterDraft = CharacterDraft("")) {
    val context = home.context
    val design = home.design
    home.showDetail(context.getString(R.string.new_character), build = { scope ->
        val column = home.paddedColumn()
        val name = home.input(R.string.character_name, draft.name)
        val status = home.input(R.string.status, draft.status)
        val persona = home.input(R.string.persona, draft.persona, multiline = true)
        val scenario = home.input(R.string.scenario, draft.scenario, multiline = true)
        val first = home.input(R.string.first_message, draft.firstMessage, multiline = true)
        val example = home.input(R.string.example_dialogue, draft.exampleDialogue, multiline = true)
        val prompt = home.input(R.string.system_prompt, draft.systemPrompt, multiline = true)
        listOf(name, status, persona, scenario, first, example, prompt).forEach { design.add(column, it, top = 10) }
        val save = design.button(R.string.save, prominent = true) {}
        fun validate() {
            save.isEnabled = name.text.toString().trim().length in 1..100
        }
        name.addTextChangedListener(onChange { validate() })
        validate()
        save.setOnClickListener {
            val values = CharacterDraft(name.text.toString(), status.text.toString(), persona.text.toString(),
                scenario.text.toString(), first.text.toString(), example.text.toString(), prompt.text.toString(), draft.originalCard)
            AlertDialog.Builder(context).setMessage(R.string.character_lock_confirmation)
                .setNegativeButton(R.string.cancel, null).setPositiveButton(R.string.save) { _, _ ->
                    save.isEnabled = false
                    scope.launch {
                        try {
                            home.repository.addCharacter(values)
                            home.leaveDetail()
                        } catch (cancelled: CancellationException) {
                            throw cancelled
                        } catch (_: Exception) {
                            home.toast(R.string.operation_failed)
                            validate()
                        }
                    }
                }.show()
        }
        design.add(column, save, top = 16)
        home.scroll(column)
    })
}

internal fun modelServices(home: HomeScreen) {
    home.showDetail(home.context.getString(R.string.model_services), build = {
        val column = home.paddedColumn()
        ModelCapability.entries.forEach { capability ->
            home.design.add(column, home.design.button(capability.title()) { modelEditor(home, capability) }, top = 8)
        }
        home.scroll(column)
    })
}

private fun modelEditor(home: HomeScreen, capability: ModelCapability) {
    val context = home.context
    val design = home.design
    home.showDetail(context.getString(capability.title()), build = { scope ->
        val column = home.paddedColumn()
        val url = home.input(R.string.model_base_url)
        val model = home.input(R.string.model_name)
        val key = home.input(R.string.model_key, secret = true)
        val enabled = CheckBox(context).apply {
            setText(R.string.model_enabled)
            setTextColor(design.ink)
        }
        val save = design.button(R.string.save, prominent = true) {}
        val fields = listOf(enabled, url, model, key, save)
        fields.forEach { field -> design.add(column, field, top = 10); field.isEnabled = false }
        scope.launch {
            try {
                val previous = home.repository.configuration(capability)
                url.setText(previous?.baseUrl.orEmpty())
                model.setText(previous?.model.orEmpty())
                key.setText(previous?.key.orEmpty())
                enabled.isChecked = previous?.enabled ?: false
                fields.forEach { it.isEnabled = true }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                home.toast(R.string.operation_failed)
            }
        }
        save.setOnClickListener {
            val base = url.text.toString().trim()
            val modelName = model.text.toString().trim()
            val parsed = ModelEndpoint.parse(base)
            if (enabled.isChecked && (parsed == null || modelName.isEmpty())) {
                home.toast(R.string.invalid_model_settings)
                return@setOnClickListener
            }
            val values = ModelConfiguration(capability, parsed?.toString() ?: base, modelName, key.text.toString().trim(), enabled.isChecked)
            save.isEnabled = false
            scope.launch {
                try {
                    home.repository.saveConfiguration(values)
                    modelServices(home)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    home.toast(R.string.operation_failed)
                    save.isEnabled = true
                }
            }
        }
        home.scroll(column)
    }, back = { modelServices(home); true })
}

private fun ModelCapability.title() = when (this) {
    ModelCapability.CHAT -> R.string.chat_model
    ModelCapability.VISION -> R.string.vision_model
    ModelCapability.IMAGE_GENERATION -> R.string.image_model
    ModelCapability.SPEECH_RECOGNITION -> R.string.recognition_model
    ModelCapability.SPEECH_SYNTHESIS -> R.string.synthesis_model
}
