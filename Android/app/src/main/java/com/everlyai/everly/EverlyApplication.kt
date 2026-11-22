package com.everlyai.everly

import android.app.Application
import android.os.SystemClock
import com.everlyai.everly.account.LoginController
import com.everlyai.everly.chat.ChatCompletion
import com.everlyai.everly.cloud.CloudHttp
import com.everlyai.everly.cloud.KeystoreCredentials
import com.everlyai.everly.cloud.OkHttpCloudTransport
import com.everlyai.everly.cloud.SessionController
import com.everlyai.everly.cloud.SupabaseAccount
import com.everlyai.everly.cloud.SupabaseAuth
import com.everlyai.everly.data.LocalRepository
import com.everlyai.everly.data.ChatImageStore
import com.everlyai.everly.data.ChatDocumentStore
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import okhttp3.OkHttpClient

class EverlyApplication : Application() {
    internal val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    internal lateinit var session: SessionController
        private set
    internal lateinit var login: LoginController
        private set
    internal lateinit var accounts: SupabaseAccount
        private set
    internal lateinit var local: LocalRepository
        private set
    internal val debugLocal by lazy {
        check(BuildConfig.DEBUG)
        LocalRepository(this, "everly-debug-guest.db")
    }
    internal lateinit var chat: ChatCompletion
        private set
    internal lateinit var chatImages: ChatImageStore
        private set
    internal lateinit var chatDocuments: ChatDocumentStore
        private set

    override fun onCreate() {
        super.onCreate()
        val client = OkHttpClient.Builder()
            .connectTimeout(10, TimeUnit.SECONDS)
            .readTimeout(15, TimeUnit.SECONDS)
            .callTimeout(20, TimeUnit.SECONDS)
            .followRedirects(false)
            .followSslRedirects(false)
            .retryOnConnectionFailure(false)
            .build()
        val http = CloudHttp(OkHttpCloudTransport(client))
        val auth = SupabaseAuth(http)
        local = LocalRepository(this)
        chatImages = ChatImageStore(contentResolver, cacheDir)
        chatDocuments = ChatDocumentStore(contentResolver, cacheDir)
        chat = ChatCompletion(client.newBuilder()
            .readTimeout(90, TimeUnit.SECONDS)
            .callTimeout(5, TimeUnit.MINUTES)
            .build(), http)
        accounts = SupabaseAccount(http)
        session = SessionController(auth, KeystoreCredentials(this), accounts, scope)
        login = LoginController(auth, session::authenticate, scope, SystemClock::elapsedRealtime)
        session.restore()
    }
}
