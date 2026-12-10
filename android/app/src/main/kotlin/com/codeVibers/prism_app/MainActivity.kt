package com.codeVibers.prism_app

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        if (BuildConfig.GITHUB_UPDATES_ENABLED) {
            UpdateInstaller(this).register(flutterEngine.dartExecutor.binaryMessenger)
        }
    }
}
