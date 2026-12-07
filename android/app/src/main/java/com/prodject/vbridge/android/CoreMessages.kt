package com.prodject.vbridge.android

import android.content.Context
import android.content.res.Configuration
import android.os.LocaleList
import java.util.Locale

/** Translate known Go API errors at the UI boundary. Preserve unknown errors and
 * technical logs verbatim; transport and authorization code stay language-neutral. */
internal class CoreMessages(context: Context) {
    private val russian = context.createConfigurationContext(Configuration(context.resources.configuration).apply {
        setLocales(LocaleList(Locale.forLanguageTag("ru")))
    })
    private val messages = intArrayOf(
        R.string.core_srtp_link_required,
        R.string.core_turn_override_unsupported,
        R.string.core_srtp_link_unsupported,
        R.string.core_vk_session_invalid,
        R.string.core_previous_connection_stopping,
        R.string.core_vk_call_missing,
        R.string.core_server_resolution_failed,
        R.string.core_vk_call_rejected,
        R.string.core_tunnel_not_ready,
        R.string.core_tun_read_failed,
        R.string.core_tun_write_failed,
        R.string.core_vk_unreachable,
        R.string.core_vk_response_invalid,
        R.string.core_vk_token_rejected,
        R.string.core_vk_link_missing,
        R.string.core_socket_protection_failed,
        R.string.core_config_too_large,
        R.string.core_import_failed,
        R.string.core_protocol_unsupported,
        R.string.core_server_check,
        R.string.core_server_invalid,
        R.string.core_password_invalid,
        R.string.core_vk_link_required,
        R.string.core_vk_link_invalid,
        R.string.core_workers_srtp,
        R.string.core_workers_csqtt,
        R.string.core_turn_quota,
        R.string.core_wg_config_invalid,
        R.string.core_wg_standard_only,
        R.string.core_srtp_handshake_timeout,
        R.string.core_srtp_connection_failed,
        R.string.core_srtp_start_timeout,
        R.string.core_srtp_stopped,
        R.string.core_srtp_not_ready,
        R.string.core_wg_apply_failed,
        R.string.core_dion_refresh_save_failed,
        R.string.core_dion_finish_sign_in,
        R.string.core_dion_unreachable,
        R.string.core_dion_check_failed,
        R.string.core_dion_account_required,
        R.string.core_vk_captcha
    ).associateBy { russian.getString(it) }

    fun translate(message: String): String {
        messages[message]?.let { return appText(it) }
        // The VK API includes a numeric rejection code in two of its errors.
        for ((source, id) in messages) {
            val parts = source.split("%1\$d")
            if (parts.size == 2 && message.startsWith(parts[0]) && message.endsWith(parts[1])) {
                val end = message.length - parts[1].length
                if (end < parts[0].length) continue
                val code = message.substring(parts[0].length, end).toIntOrNull() ?: continue
                return appText(id, code)
            }
        }
        return message
    }
}

internal fun coreMessage(message: String): String = AppLanguage.coreMessage(message)
