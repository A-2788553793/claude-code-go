package dev.claudecodego

import android.app.Activity
import android.os.Bundle

/** Debug-only foreground host: instrumentation never needs Flutter onboarding or login. */
class RuntimeTestActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        NativeHub.initialize(applicationContext)
    }
}
