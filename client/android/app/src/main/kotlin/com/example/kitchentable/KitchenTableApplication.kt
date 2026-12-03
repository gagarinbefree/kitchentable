package com.example.kitchentable

import android.app.Application
import com.google.firebase.FirebaseApp
import com.google.firebase.appcheck.FirebaseAppCheck
import com.google.firebase.appcheck.recaptcha.RecaptchaAppCheckProviderFactory

class KitchenTableApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        val siteKey = getString(R.string.app_check_site_key)
        if (siteKey.isNotBlank() && FirebaseApp.initializeApp(this) != null) {
            FirebaseAppCheck.getInstance().installAppCheckProviderFactory(
                RecaptchaAppCheckProviderFactory.getInstance(siteKey)
            )
        }
    }
}
