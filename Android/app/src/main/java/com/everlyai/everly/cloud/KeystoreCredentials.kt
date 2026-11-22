package com.everlyai.everly.cloud

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.io.IOException
import java.security.KeyStore
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import org.json.JSONObject

internal class KeystoreCredentials(context: Context) : CredentialStore {
    private val preferences = context.getSharedPreferences("encrypted_cloud_session", Context.MODE_PRIVATE)

    override fun read(): AuthSession? {
        val stored = preferences.getString(RECORD, null) ?: return null
        val envelope = JSONObject(stored)
        val decoder = Base64.getDecoder()
        val key = keyStore().getKey(KEY_ALIAS, null) as? SecretKey ?: throw IOException("Session key is unavailable")
        val cipher = Cipher.getInstance(TRANSFORMATION).apply {
            init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, decoder.decode(envelope.getString("iv"))))
            updateAAD(RECORD.toByteArray())
        }
        val plaintext = cipher.doFinal(decoder.decode(envelope.getString("data")))
        return AuthSession.decode(JSONObject(plaintext.toString(Charsets.UTF_8)), System.currentTimeMillis() / 1000)
    }

    override fun write(session: AuthSession) {
        val key = keyStore().getKey(KEY_ALIAS, null) as? SecretKey ?: generateKey()
        val cipher = Cipher.getInstance(TRANSFORMATION).apply {
            init(Cipher.ENCRYPT_MODE, key)
            updateAAD(RECORD.toByteArray())
        }
        val encrypted = cipher.doFinal(session.encode().toString().toByteArray(Charsets.UTF_8))
        val encoder = Base64.getEncoder()
        val envelope = json("iv" to encoder.encodeToString(cipher.iv), "data" to encoder.encodeToString(encrypted))
        if (!preferences.edit().putString(RECORD, envelope.toString()).commit()) {
            throw IOException("Could not store the cloud session")
        }
    }

    override fun clear() {
        if (!preferences.edit().remove(RECORD).commit()) {
            keyStore().deleteEntry(KEY_ALIAS)
            throw IOException("Could not remove the encrypted session record")
        }
    }

    private fun keyStore() = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }

    private fun generateKey(): SecretKey =
        KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
            init(
                KeyGenParameterSpec.Builder(KEY_ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setKeySize(256)
                    .build()
            )
        }.generateKey()

    private companion object {
        const val KEY_ALIAS = "everly.cloud.session"
        const val RECORD = "session_v1"
        const val TRANSFORMATION = "AES/GCM/NoPadding"
    }
}
