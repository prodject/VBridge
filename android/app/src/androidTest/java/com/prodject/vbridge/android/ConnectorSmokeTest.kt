package com.prodject.vbridge.android

import androidx.test.ext.junit.rules.ActivityScenarioRule
import androidx.activity.compose.setContent
import androidx.compose.material3.MaterialTheme
import android.net.Uri
import android.view.View
import android.view.ViewGroup
import android.view.inspector.WindowInspector
import android.webkit.CookieManager
import android.webkit.WebResourceRequest
import android.webkit.WebView
import androidx.test.filters.SdkSuppress
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.prodject.vbridge.core.mobile.Mobile
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class ConnectorSmokeTest {
    @get:Rule val activity = ActivityScenarioRule(MainActivity::class.java)

    @Test fun clientListAndImportSheetAreUsable() {
        val device = UiDevice.getInstance(InstrumentationRegistry.getInstrumentation())
        assertTrue(device.wait(Until.hasObject(By.text(appText(R.string.clients_tab))), 10_000))
        device.findObject(By.text(appText(R.string.clients_tab))).click()
        assertTrue(device.wait(Until.hasObject(By.desc(appText(R.string.client_add))), 5_000))
        device.findObject(By.desc(appText(R.string.client_add))).click()
        assertTrue(device.wait(Until.hasObject(By.text(appText(R.string.client_add))), 5_000))
        assertTrue(device.hasObject(By.text(appText(R.string.qr_code))))
        assertTrue(device.hasObject(By.text(appText(R.string.import_file))))
    }

    @Test @SdkSuppress(minSdkVersion = 29)
    fun vkCaptchaFramesAndCrossSiteCookiesAreAllowed() {
        activity.scenario.onActivity { screen ->
            screen.setContent { MaterialTheme { VkLogin(onDismiss = {}, onComplete = {}) } }
        }
        val device = UiDevice.getInstance(InstrumentationRegistry.getInstrumentation())
        assertTrue(device.wait(Until.hasObject(By.text(appText(R.string.vk_login_title))), 5_000))
        fun findWebView(view: View): WebView? {
            if (view is WebView) return view
            if (view is ViewGroup) for (i in 0 until view.childCount) findWebView(view.getChildAt(i))?.let { return it }
            return null
        }
        activity.scenario.onActivity {
            val web = WindowInspector.getGlobalWindowViews().firstNotNullOfOrNull { findWebView(it) }
                ?: throw AssertionError("Login WebView was not created")
            assertTrue(web.settings.javaScriptEnabled)
            assertTrue(web.settings.domStorageEnabled)
            assertFalse(web.settings.mediaPlaybackRequiresUserGesture)
            assertTrue(web.settings.loadsImagesAutomatically)
            assertFalse(web.settings.blockNetworkImage)
            assertTrue(web.settings.javaScriptCanOpenWindowsAutomatically)
            assertTrue(CookieManager.getInstance().acceptThirdPartyCookies(web))
            assertFalse(web.settings.allowFileAccess)
            fun request(url: String, main: Boolean) = object : WebResourceRequest {
                override fun getUrl(): Uri = Uri.parse(url)
                override fun isForMainFrame() = main
                override fun isRedirect() = false
                override fun hasGesture() = false
                override fun getMethod() = "GET"
                override fun getRequestHeaders() = emptyMap<String, String>()
            }
            assertFalse(web.webViewClient.shouldOverrideUrlLoading(web, request("about:blank", false)))
            assertFalse(web.webViewClient.shouldOverrideUrlLoading(web, request("https://captcha.vk.com/", false)))
            assertFalse(web.webViewClient.shouldOverrideUrlLoading(web, request("https://id.vk.ru/auth", true)))
            assertTrue(web.webViewClient.shouldOverrideUrlLoading(web, request("file:///data/local/private", true)))
        }
    }

    @Test fun realNativeParserAndEncryptedStoreRoundTrip() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val store = ClientStore.get(context)
        val json = Mobile.importProfile("""{"name":"Тестовый клиент","host":"vpn.example.com","port":46000,"password":"private-test-password","hashes":["abcdefghijklmnop"],"workers":20}""")
        val previousSelection = store.selectedId()
        val id = store.save(json)
        try {
            assertEquals("Тестовый клиент", store.profiles().first { it.id == id }.name)
            val persisted = context.getSharedPreferences("connector-private", 0).getString("vault", "")!!
            assertFalse(persisted.contains("private-test-password"))
            assertFalse(persisted.contains("vpn.example.com"))
            assertEquals(id, store.selectedId())
        } finally { store.delete(id); if (store.profiles().any { it.id == previousSelection }) store.select(previousSelection) }
    }
}
