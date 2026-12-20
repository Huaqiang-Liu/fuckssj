package com.example.fuckssj

import android.content.Intent
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {
    private lateinit var safChannel: SafBackupChannel

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        safChannel = SafBackupChannel(this)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "fuckssj/saf_backup"
        ).setMethodCallHandler(safChannel)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (::safChannel.isInitialized) {
            safChannel.handleActivityResult(requestCode, resultCode, data)
        }
    }
}
