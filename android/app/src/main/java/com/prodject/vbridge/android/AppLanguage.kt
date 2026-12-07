package com.prodject.vbridge.android

import android.app.Application
import android.content.Context
import android.content.res.Configuration
import android.os.LocaleList
import androidx.annotation.StringRes
import java.util.Locale

class VBridgeApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        AppLanguage.initialize(this)
    }
}

/** Localize app UI and service messages without restarting the VPN service.
 * Keep the original application configuration so System follows the device,
 * even after switching back from an explicit app language. */
internal object AppLanguage {
    private lateinit var application: Context
    private var cachedConfiguration: Configuration? = null
    private var cachedLanguage: String? = null
    private var cachedContext: Context? = null
    private val coreMessages by lazy { CoreMessages(application) }

    fun initialize(context: Context) { application = context.applicationContext }

    fun coreMessage(message: String): String = coreMessages.translate(message)

    fun selection(context: Context): String = context
        .getSharedPreferences("connector-private", Context.MODE_PRIVATE)
        .getString("language", "system")?.takeIf { it in setOf("ru", "en") } ?: "system"

    fun set(context: Context, language: String) {
        require(language in setOf("system", "ru", "en"))
        context.getSharedPreferences("connector-private", Context.MODE_PRIVATE)
            .edit().putString("language", language).apply()
    }

    fun wrap(context: Context): Context {
        val language = selection(context)
        if (language == "system") return context
        val configuration = Configuration(context.resources.configuration)
        configuration.setLocales(LocaleList(Locale.forLanguageTag(language)))
        return context.createConfigurationContext(configuration)
    }

    // Not composable: also used by notification, WebView and coroutine callbacks.
    // Refresh on language or device configuration changes, never retain an Activity.
    @Synchronized fun text(@StringRes id: Int, vararg arguments: Any): String {
        val configuration = application.resources.configuration
        val language = selection(application)
        if (cachedConfiguration != configuration || cachedLanguage != language) {
            cachedConfiguration = Configuration(configuration)
            cachedLanguage = language
            cachedContext = wrap(application)
        }
        val context = checkNotNull(cachedContext)
        return if (arguments.isEmpty()) context.getString(id) else context.getString(id, *arguments)
    }
}

internal fun appText(@StringRes id: Int, vararg arguments: Any): String = AppLanguage.text(id, *arguments)
